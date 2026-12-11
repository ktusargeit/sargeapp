import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/app_user.dart';
import '../models/user_profile_models.dart';

/// Lightweight, web-safe local device cache backed by [SharedPreferences].
///
/// Stores the signed-in user's profile and the member directory locally so
/// returning users see instant data on app launch without waiting for a cold
/// network round-trip, while Firestore's persistent stream syncs only deltas
/// in the background.
class LocalCacheService {
  LocalCacheService._();

  static const String _currentUserKeyPrefix = 'sarge_cache_user_v1_';
  static const String _lastUidKey = 'sarge_cache_last_uid_v1';
  static const String _allUsersKey = 'sarge_cache_all_users_v1';
  static const String _allUsersTsKey = 'sarge_cache_all_users_ts_v1';

  static SharedPreferences? _prefs;

  /// Pre-warms [SharedPreferences] during app startup (non-fatal).
  static Future<void> init() async {
    try {
      _prefs ??= await SharedPreferences.getInstance();
    } catch (e) {
      debugPrint('LocalCacheService.init skipped: $e');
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

  // ────────────────────────── Current User Cache ──────────────────────────

  /// Persists [user] to device storage for instant restore on next app launch.
  static Future<void> saveCurrentUser(AppUser user) async {
    final prefs = await _getPrefs();
    if (prefs == null) return;
    try {
      final encoded = jsonEncode(_appUserToJson(user));
      await prefs.setString('$_currentUserKeyPrefix${user.uid}', encoded);
      await prefs.setString(_lastUidKey, user.uid);
    } catch (e) {
      debugPrint('LocalCacheService.saveCurrentUser failed: $e');
    }
  }

  /// Loads the locally cached [AppUser] for [uid], or `null` on cache miss.
  static Future<AppUser?> loadCurrentUser(String uid) async {
    if (uid.isEmpty) return null;
    final prefs = await _getPrefs();
    if (prefs == null) return null;
    try {
      final raw = prefs.getString('$_currentUserKeyPrefix$uid');
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return _appUserFromJson(Map<String, dynamic>.from(decoded));
    } catch (e) {
      debugPrint('LocalCacheService.loadCurrentUser failed: $e');
      return null;
    }
  }

  /// Clears the cached profile for [uid].
  static Future<void> clearCurrentUser(String uid) async {
    final prefs = await _getPrefs();
    if (prefs == null) return;
    try {
      await prefs.remove('$_currentUserKeyPrefix$uid');
    } catch (_) {}
  }

  // ────────────────────────── All Users Cache ──────────────────────────

  /// Persists the ordered member list locally.
  static Future<void> saveUsersList(List<AppUser> users) async {
    final prefs = await _getPrefs();
    if (prefs == null) return;
    try {
      final list = users.map(_appUserToJson).toList(growable: false);
      await prefs.setString(_allUsersKey, jsonEncode(list));
      await prefs.setInt(_allUsersTsKey, DateTime.now().millisecondsSinceEpoch);
    } catch (e) {
      debugPrint('LocalCacheService.saveUsersList failed: $e');
    }
  }

  /// Loads the locally cached member list, or `null` if none is cached.
  static Future<List<AppUser>?> loadUsersList() async {
    final prefs = await _getPrefs();
    if (prefs == null) return null;
    try {
      final raw = prefs.getString(_allUsersKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      return decoded
          .whereType<Map>()
          .map((m) => _appUserFromJson(Map<String, dynamic>.from(m)))
          .toList(growable: false);
    } catch (e) {
      debugPrint('LocalCacheService.loadUsersList failed: $e');
      return null;
    }
  }

  /// Clears only the cached member directory (e.g. when the current user
  /// becomes suspended so stale club directory data is not retained locally).
  static Future<void> clearUsersList() async {
    final prefs = await _getPrefs();
    if (prefs == null) return;
    try {
      await prefs.remove(_allUsersKey);
      await prefs.remove(_allUsersTsKey);
    } catch (_) {}
  }

  /// Clears all user-specific local caches (called on sign-out so a subsequent
  /// account on the same device never sees stale profile data).
  static Future<void> clearAllUserCaches() async {
    final prefs = await _getPrefs();
    if (prefs == null) return;
    try {
      final lastUid = prefs.getString(_lastUidKey);
      if (lastUid != null && lastUid.isNotEmpty) {
        await prefs.remove('$_currentUserKeyPrefix$lastUid');
      }
      await prefs.remove(_lastUidKey);
      await prefs.remove(_allUsersKey);
      await prefs.remove(_allUsersTsKey);
    } catch (e) {
      debugPrint('LocalCacheService.clearAllUserCaches failed: $e');
    }
  }

  // ────────────────────────── Serialization ──────────────────────────

  static Map<String, dynamic> _appUserToJson(AppUser u) {
    return {
      'uid': u.uid,
      'email': u.email,
      'displayName': u.displayName,
      'role': u.role,
      'points': u.points,
      'weeklyPoints': u.weeklyPoints,
      'prevWeeklyPoints': u.prevWeeklyPoints,
      'teamPoints': u.teamPoints,
      'photoUrl': u.photoUrl,
      'coverPhotoUrl': u.coverPhotoUrl,
      'bio': u.bio,
      'department': u.department,
      'className': u.className,
      'teamIds': u.teamIds,
      'teamNames': u.teamNames,
      'pastTeamIds': u.pastTeamIds,
      'pastTeams': _sanitizeListOfMaps(u.pastTeams),
      'links': _sanitizeListOfMaps(u.links),
      'pastExperiences': u.pastExperiences.map((e) => e.toMap()).toList(),
      'awards': _sanitizeListOfMaps(u.awards),
      'titles': u.titles.map((t) => t.toMap()).toList(),
      'inWorkshop': u.inWorkshop,
      'isSuspended': u.isSuspended,
      'suspendedReason': u.suspendedReason,
      'approvalStatus': u.approvalStatus,
    };
  }

  static AppUser _appUserFromJson(Map<String, dynamic> data) {
    return AppUser(
      uid: data['uid'] as String? ?? '',
      email: data['email'] as String? ?? '',
      displayName: data['displayName'] as String? ?? 'İsimsiz Üye',
      role: data['role'] as String? ?? 'member',
      points: (data['points'] as num?)?.toInt() ?? 0,
      weeklyPoints: (data['weeklyPoints'] as num?)?.toInt() ?? 0,
      prevWeeklyPoints: (data['prevWeeklyPoints'] as num?)?.toInt() ?? 0,
      teamPoints: (data['teamPoints'] as Map?)?.map(
            (k, v) => MapEntry(k.toString(), (v as num).toInt()),
          ) ??
          const {},
      photoUrl: data['photoUrl'] as String?,
      coverPhotoUrl: data['coverPhotoUrl'] as String?,
      bio: data['bio'] as String?,
      department: data['department'] as String?,
      className: data['className'] as String?,
      teamIds: (data['teamIds'] as List?)?.map((e) => e.toString()).toList() ??
          const [],
      teamNames:
          (data['teamNames'] as List?)?.map((e) => e.toString()).toList() ??
              const [],
      pastTeamIds:
          (data['pastTeamIds'] as List?)?.map((e) => e.toString()).toList() ??
              const [],
      pastTeams: (data['pastTeams'] as List?)
              ?.whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList() ??
          const [],
      links: (data['links'] as List?)
              ?.whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList() ??
          const [],
      pastExperiences: (data['pastExperiences'] as List?)
              ?.whereType<Map>()
              .map((e) => PastExperience.fromMap(Map<String, dynamic>.from(e)))
              .toList() ??
          const [],
      awards: (data['awards'] as List?)
              ?.whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList() ??
          const [],
      titles: (data['titles'] as List?)
              ?.whereType<Map>()
              .map((e) => UserTitle.fromMap(Map<String, dynamic>.from(e)))
              .toList() ??
          const [],
      inWorkshop: data['inWorkshop'] as bool? ?? false,
      isSuspended: data['isSuspended'] == true,
      suspendedReason: data['suspendedReason'] as String?,
      approvalStatus: AppUser.applyApprovalFallback(data['approvalStatus']),
    );
  }

  /// Ensures maps contain only JSON-encodable primitives (e.g., converts any
  /// unexpected non-primitive values to string so `jsonEncode` never throws).
  static List<Map<String, dynamic>> _sanitizeListOfMaps(
    List<Map<String, dynamic>> list,
  ) {
    return list.map(_sanitizeMap).toList(growable: false);
  }

  static Map<String, dynamic> _sanitizeMap(Map<String, dynamic> map) {
    final out = <String, dynamic>{};
    map.forEach((k, v) {
      out[k] = _sanitizeValue(v);
    });
    return out;
  }

  static dynamic _sanitizeValue(dynamic v) {
    if (v == null || v is bool || v is num || v is String) return v;
    if (v is DateTime) return v.millisecondsSinceEpoch;
    if (v is List) return v.map(_sanitizeValue).toList(growable: false);
    if (v is Map) {
      return v.map((k, val) => MapEntry(k.toString(), _sanitizeValue(val)));
    }
    return v.toString();
  }
}
