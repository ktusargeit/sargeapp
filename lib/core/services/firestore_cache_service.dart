import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:shared_preferences/shared_preferences.dart';

/// Centralized Firestore persistence, cache-first read, and incremental delta
/// synchronization helper.
///
/// Guarantees that:
/// 1. Offline disk persistence (SQLite on mobile/desktop, multi-tab IndexedDB
///    on web) is enabled with unlimited cache size before any Firestore query.
/// 2. Repeated `.get()` calls read from the local persistent cache first
///    (`Source.cache`) and only hit the server on a cache miss, avoiding full
///    re-downloads on every launch.
/// 3. Periodic startup maintenance jobs are throttled locally via
///    [SharedPreferences] so returning users do not re-download entire
///    collections on every app open.
class FirestoreCacheService {
  FirestoreCacheService._();

  static const String _syncTsPrefix = 'sarge_delta_sync_ts_';
  static const String _periodicTaskPrefix = 'sarge_periodic_task_ts_';
  static const String _periodDonePrefix = 'sarge_period_done_';

  static SharedPreferences? _prefs;

  /// Pre-warms [SharedPreferences] during app startup (non-fatal).
  static Future<void> init() async {
    try {
      _prefs ??= await SharedPreferences.getInstance();
    } catch (e) {
      debugPrint('FirestoreCacheService.init skipped: $e');
    }
  }

  static Future<SharedPreferences?> _getPrefs() async {
    if (_prefs != null) return _prefs;
    try {
      _prefs = await SharedPreferences.getInstance();
      return _prefs;
    } catch (_) {
      return null;
    }
  }

  /// Configures Firestore persistent local cache for both native & web.
  ///
  /// Must be called immediately after `Firebase.initializeApp()` and before
  /// any Firestore read/write.
  ///
  /// On Flutter Web, [WebPersistentMultipleTabManager] enables multi-tab
  /// IndexedDB persistence so opening a second browser tab does not fall back
  /// to memory-only caching.
  static void configurePersistence(FirebaseFirestore firestore) {
    try {
      firestore.settings = const Settings(
        persistenceEnabled: true,
        cacheSizeBytes: Settings.CACHE_SIZE_UNLIMITED,
        webPersistentTabManager: kIsWeb
            ? WebPersistentMultipleTabManager()
            : null,
      );
      debugPrint(
        'Firestore persistence configured (kIsWeb=$kIsWeb, cache=UNLIMITED)',
      );
    } catch (e, st) {
      debugPrint('Firestore persistence configuration failed (non-fatal): $e\n$st');
    }
  }

  /// Reads a single document from the local Firestore cache first.
  ///
  /// Falls back to [Source.serverAndCache] if the document is not yet cached
  /// (or does not exist in cache when [allowMissingFromCache] is `false`).
  static Future<DocumentSnapshot<Map<String, dynamic>>> getDocCacheFirst(
    DocumentReference<Map<String, dynamic>> ref, {
    bool allowMissingFromCache = false,
  }) async {
    try {
      final cached = await ref.get(const GetOptions(source: Source.cache));
      if (cached.exists || allowMissingFromCache) {
        return cached;
      }
    } catch (_) {
      // Cache miss or persistence unavailable — fall through to server.
    }
    return ref.get(const GetOptions(source: Source.serverAndCache));
  }

  /// Reads a query from the local Firestore cache first.
  ///
  /// Falls back to [Source.serverAndCache] if the local cache has no matching
  /// documents (unless [allowEmptyFromCache] is `true`).
  static Future<QuerySnapshot<Map<String, dynamic>>> getQueryCacheFirst(
    Query<Map<String, dynamic>> query, {
    bool allowEmptyFromCache = false,
  }) async {
    try {
      final cached = await query.get(const GetOptions(source: Source.cache));
      if (cached.docs.isNotEmpty || allowEmptyFromCache) {
        return cached;
      }
    } catch (_) {
      // Cache miss or persistence unavailable — fall through to server.
    }
    return query.get(const GetOptions(source: Source.serverAndCache));
  }

  /// Performs an incremental (delta) sync for a collection using a timestamp
  /// field (defaults to `'updatedAt'`).
  ///
  /// - On first launch (no recorded sync timestamp for [syncKey]), fetches
  ///   from [Source.serverAndCache] and saves the sync timestamp.
  /// - On subsequent launches, fetches ONLY documents modified after the last
  ///   sync timestamp from the server (merging them into Firestore's persistent
  ///   cache) and returns the full up-to-date result from [Source.cache].
  /// - If the delta query fails (e.g., offline or missing index), falls back
  ///   gracefully to [getQueryCacheFirst].
  static Future<QuerySnapshot<Map<String, dynamic>>> syncCollectionDelta({
    required Query<Map<String, dynamic>> baseQuery,
    required String syncKey,
    String timestampField = 'updatedAt',
  }) async {
    final prefs = await _getPrefs();
    final key = '$_syncTsPrefix$syncKey';
    final lastSyncMs = prefs?.getInt(key);
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    if (lastSyncMs != null && lastSyncMs > 0) {
      try {
        final deltaSince = Timestamp.fromMillisecondsSinceEpoch(lastSyncMs);
        await baseQuery
            .where(timestampField, isGreaterThan: deltaSince)
            .get(const GetOptions(source: Source.serverAndCache));
        await prefs?.setInt(key, nowMs);

        final cached = await baseQuery.get(
          const GetOptions(source: Source.cache),
        );
        if (cached.docs.isNotEmpty) {
          return cached;
        }
      } catch (e) {
        debugPrint('syncCollectionDelta($syncKey) delta failed, using cache: $e');
        return getQueryCacheFirst(baseQuery);
      }
    }

    final fresh = await baseQuery.get(
      const GetOptions(source: Source.serverAndCache),
    );
    try {
      await prefs?.setInt(key, nowMs);
    } catch (_) {}
    return fresh;
  }

  /// Returns `true` if the periodic task [taskKey] has not run within
  /// [minInterval] on this device.
  static Future<bool> shouldRunPeriodicTask(
    String taskKey, {
    required Duration minInterval,
  }) async {
    final prefs = await _getPrefs();
    if (prefs == null) return true;
    final lastMs = prefs.getInt('$_periodicTaskPrefix$taskKey');
    if (lastMs == null) return true;
    final elapsed = DateTime.now().millisecondsSinceEpoch - lastMs;
    return elapsed >= minInterval.inMilliseconds;
  }

  /// Marks [taskKey] as having completed now.
  static Future<void> markPeriodicTaskRan(String taskKey) async {
    final prefs = await _getPrefs();
    try {
      await prefs?.setInt(
        '$_periodicTaskPrefix$taskKey',
        DateTime.now().millisecondsSinceEpoch,
      );
    } catch (_) {}
  }

  /// Returns `true` if a period-keyed job (e.g., weekly reset for `'2026-04-06'`)
  /// has already been recorded as completed locally.
  static Future<bool> isPeriodCompleted(String jobKey, String periodKey) async {
    final prefs = await _getPrefs();
    if (prefs == null) return false;
    return prefs.getString('$_periodDonePrefix$jobKey') == periodKey;
  }

  /// Records that a period-keyed job has completed for [periodKey].
  static Future<void> markPeriodCompleted(
    String jobKey,
    String periodKey,
  ) async {
    final prefs = await _getPrefs();
    try {
      await prefs?.setString('$_periodDonePrefix$jobKey', periodKey);
    } catch (_) {}
  }
}
