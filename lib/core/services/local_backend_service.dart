import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../../features/notifications/providers/notification_providers.dart';
import '../constants/app_constants.dart';
import 'firestore_cache_service.dart';
import 'onesignal_service.dart';

/// In-app replacement for the former Cloud Functions (`functions/index.js`).
///
/// Everything that used to run on Firebase's paid Blaze plan now runs inside
/// the app itself:
///
/// | Cloud Function                 | Replacement                                   |
/// |--------------------------------|-----------------------------------------------|
/// | notifyTaskComment              | [notifyTaskComment] (called after comment add) |
/// | notifyAnnouncementComment      | [notifyAnnouncementComment]                   |
/// | notifyReportReply              | [notifyReportReply]                           |
/// | sendPushOnNotification(+Update)| [NotificationWatcher] → local notifications   |
/// | notifyCleaningWeek             | [runCleaningWeekNotify] (on app start)        |
/// | resetWeeklyPoints              | [runWeeklyReset] (on app start, admins only)  |
/// | cleanupDeletedUser             | [cleanupUserData] (before `user.delete()`)    |
class LocalBackend {
  LocalBackend._();

  static FirebaseFirestore get _db => FirebaseFirestore.instance;

  // ───────────────────────── Comment / reply fan-out ─────────────────────────

  /// Task comment → grouped notifications to assignee + creator + replied-to
  /// user + every assignee in the same bulk group (never the commenter).
  static Future<void> notifyTaskComment({
    required String taskId,
    required String senderUid,
    required String senderName,
    required String text,
    String? replyToUid,
  }) async {
    try {
      final taskSnap = await FirestoreCacheService.getDocCacheFirst(
        _db.collection('tasks').doc(taskId),
      );
      final task = taskSnap.data() ?? {};
      final title = (task['title'] as String?) ?? 'Görev';

      final snippet = text.length > 80 ? '${text.substring(0, 80)}...' : text;
      final body = snippet.isNotEmpty
          ? '$senderName, "$title" görevine yorum yaptı: "$snippet"'
          : '$senderName, "$title" görevine yorum yaptı.';

      final targets = <String>{};
      void add(Object? v) {
        if (v is String && v.isNotEmpty) targets.add(v);
      }

      add(task['assignedTo']);
      add(task['assignedBy']);
      add(replyToUid);

      final bulkGroupId = task['bulkGroupId'];
      if (bulkGroupId is String && bulkGroupId.isNotEmpty) {
        try {
          final bulk = await _db
              .collection('tasks')
              .where('bulkGroupId', isEqualTo: bulkGroupId)
              .get();
          for (final d in bulk.docs) {
            add(d.data()['assignedTo']);
          }
        } catch (e) {
          debugPrint('bulk group read skipped: $e');
        }
      }

      targets.remove(senderUid);
      if (targets.isNotEmpty) {
        await NotificationService(_db).sendThreadedBatch(
          recipientIds: targets,
          title: 'Görev yorumu: $title',
          body: body,
          type: 'task_comment',
          relatedId: taskId,
          senderUid: senderUid,
          senderName: senderName,
        );
      }

      // Mentions (@ihatakımı, @yk, @eh, etc.)
      await processMentions(
        text: text,
        senderUid: senderUid,
        senderName: senderName,
        contextTitle: title,
        type: 'task_comment',
        relatedId: taskId,
      );
    } catch (e) {
      debugPrint('notifyTaskComment failed: $e');
    }
  }

  /// Announcement comment → grouped notification to the announcement author.
  static Future<void> notifyAnnouncementComment({
    required String announcementId,
    required String senderUid,
    required String senderName,
    required String text,
  }) async {
    try {
      final snap = await FirestoreCacheService.getDocCacheFirst(
        _db.collection('announcements').doc(announcementId),
      );
      final ann = snap.data() ?? {};
      final creatorId = ann['createdBy'] as String?;
      if (creatorId != null && creatorId.isNotEmpty && creatorId != senderUid) {
        await NotificationService(_db).sendThreaded(
          recipientId: creatorId,
          title: 'Duyuruya yorum: ${ann['title'] ?? 'Duyuru'}',
          body: text.isNotEmpty ? text : 'Duyuruna bir yorum eklendi.',
          type: 'announcement_comment',
          relatedId: announcementId,
          senderUid: senderUid,
          senderName: senderName,
        );
      }

      // Mentions (@ihatakımı, @yk, @eh, etc.)
      await processMentions(
        text: text,
        senderUid: senderUid,
        senderName: senderName,
        contextTitle: (ann['title'] as String?) ?? 'Duyuru',
        type: 'announcement_comment',
        relatedId: announcementId,
      );
    } catch (e) {
      debugPrint('notifyAnnouncementComment failed: $e');
    }
  }

  /// Report reply → grouped notification to the submitter, or to
  /// admins/unit-leads when the submitter is the one replying.
  static Future<void> notifyReportReply({
    required String reportId,
    required String senderUid,
    required String senderName,
    required String text,
  }) async {
    try {
      final snap = await FirestoreCacheService.getDocCacheFirst(
        _db.collection('reports').doc(reportId),
      );
      final report = snap.data() ?? {};
      final title =
          (report['title'] ?? report['message'] ?? 'Bildirim').toString();
      final body = text.isNotEmpty ? text : 'Bildirime bir yanıt eklendi.';
      final submittedBy = report['submittedBy'] as String?;
      final service = NotificationService(_db);

      if (senderUid != submittedBy) {
        if (submittedBy != null && submittedBy.isNotEmpty) {
          await service.sendThreaded(
            recipientId: submittedBy,
            title: 'Bildiriminize yanıt: $title',
            body: body,
            type: 'report_reply',
            relatedId: reportId,
            senderUid: senderUid,
            senderName: senderName,
          );
        }
      } else {
        await service.notifyAdminsThreaded(
          title: 'Yeni bildirim yanıtı: $title',
          body: body,
          type: 'report_reply',
          relatedId: reportId,
          senderUid: senderUid,
          senderName: senderName,
        );
      }

      // Mentions (@ihatakımı, @yk, @eh, etc.)
      await processMentions(
        text: text,
        senderUid: senderUid,
        senderName: senderName,
        contextTitle: title,
        type: 'report_reply',
        relatedId: reportId,
      );
    } catch (e) {
      debugPrint('notifyReportReply failed: $e');
    }
  }

  /// Extracts @mentions (e.g. `@ihatakımı`, `@iha`, `@yk`, `@eh`, `@roket`)
  /// and sends notifications to all members of matching teams, boards, or roles.
  static Future<void> processMentions({
    required String text,
    required String senderUid,
    required String senderName,
    required String contextTitle,
    required String type,
    required String relatedId,
  }) async {
    if (text.isEmpty) return;

    final mentionRegex = RegExp(r'@([a-zA-Z0-9_ğüşıöçĞÜŞİÖÇ]+)');
    final matches = mentionRegex.allMatches(text);
    if (matches.isEmpty) return;

    String norm(String s) {
      return s
          .toLowerCase()
          .replaceAll('ı', 'i')
          .replaceAll('ğ', 'g')
          .replaceAll('ü', 'u')
          .replaceAll('ş', 's')
          .replaceAll('ö', 'o')
          .replaceAll('ç', 'c')
          .replaceAll(RegExp(r'[^a-z0-9]'), '');
    }

    final rawTags = matches
        .map((m) => norm(m.group(1) ?? ''))
        .where((t) => t.isNotEmpty)
        .toSet();
    if (rawTags.isEmpty) return;

    final targetUids = <String>{};

    // 1. Board / Yönetim Kurulu tags (@yk, @yonetim, @yonetimkurulu)
    final wantsBoard = rawTags.any((t) =>
        t == 'yk' ||
        t == 'yonetim' ||
        t == 'yonetimkurulu' ||
        t == 'yonetimk' ||
        t == 'kurul');

    // 2. Admin tags (@admin, @yonetici)
    final wantsAdmin = rawTags.any((t) =>
        t == 'admin' || t == 'yonetici' || t == 'yoneticiler');

    // 3. Everyone (@herkes, @all)
    final wantsAll = rawTags.any((t) => t == 'herkes' || t == 'all');

    // Reuse a single users read when board/all are requested so we never
    // download the entire users collection twice, while using authoritative
    // collection reads so partial single-doc caches never drop mentions.
    QuerySnapshot<Map<String, dynamic>>? usersSnap;
    if (wantsBoard || wantsAll) {
      try {
        usersSnap = await _db.collection('users').get();
      } catch (e) {
        debugPrint('Mentions: failed to query users: $e');
      }
    }

    if (wantsBoard && usersSnap != null) {
      for (final doc in usersSnap.docs) {
        final data = doc.data();
        final role = (data['role'] as String? ?? '').toLowerCase();
        final isBoard = data['isBoardMember'] == true ||
            data['boardTitle'] != null ||
            role.contains('board') ||
            role == 'admin';
        if (isBoard) {
          targetUids.add(doc.id);
        }
      }
    }

    if (wantsAdmin) {
      if (usersSnap != null) {
        for (final doc in usersSnap.docs) {
          if (doc.data()['role'] == 'admin') {
            targetUids.add(doc.id);
          }
        }
      } else {
        try {
          final adminSnap = await _db
              .collection('users')
              .where('role', isEqualTo: 'admin')
              .get();
          for (final doc in adminSnap.docs) {
            targetUids.add(doc.id);
          }
        } catch (e) {
          debugPrint('Mentions: failed to query admins: $e');
        }
      }
    }

    if (wantsAll && usersSnap != null) {
      for (final doc in usersSnap.docs) {
        targetUids.add(doc.id);
      }
    }

    // 4. Teams (dynamic matching for all teams in Firestore)
    // E.g. @iha, @ihatakımı, @eh, @elektronikharp, @roket, @mekanik, etc.
    try {
      final teamsSnap = await _db.collection('teams').get();
      for (final tDoc in teamsSnap.docs) {
        final data = tDoc.data();
        final teamName = data['name'] as String? ?? '';
        final normTeam = norm(teamName);
        if (normTeam.isEmpty) continue;

        final words = teamName
            .split(RegExp(r'\s+'))
            .where((w) => w.isNotEmpty)
            .toList();
        final acronym = norm(words.map((w) => w[0]).join());

        bool matchesTeam = false;
        for (final tag in rawTags) {
          if (tag == normTeam ||
              tag == '${normTeam}takimi' ||
              tag == '${normTeam}takim') {
            matchesTeam = true;
            break;
          }
          if (acronym.isNotEmpty &&
              (tag == acronym ||
                  tag == '${acronym}takimi' ||
                  tag == '${acronym}takim')) {
            matchesTeam = true;
            break;
          }
          if ((normTeam.startsWith(tag) || tag.startsWith(normTeam)) &&
              tag.length >= 3) {
            matchesTeam = true;
            break;
          }
        }

        if (matchesTeam) {
          final members =
              (data['memberIds'] as List?)?.map((e) => e.toString()) ?? [];
          targetUids.addAll(members);
          final lead = data['leadUid'] as String?;
          if (lead != null && lead.isNotEmpty) targetUids.add(lead);
        }
      }
    } catch (e) {
      debugPrint('Mentions: failed to query teams: $e');
    }

    targetUids.remove(senderUid);
    if (targetUids.isEmpty) return;

    final snippet = text.length > 70 ? '${text.substring(0, 70)}...' : text;
    final notifTitle = '$senderName sizi/takımınızı etiketledi';
    final notifBody = snippet.isNotEmpty
        ? '$senderName, "$contextTitle" içinde sizden bahsetti: "$snippet"'
        : '$senderName, "$contextTitle" içinde sizden bahsetti.';

    await NotificationService(_db).sendThreadedBatch(
      recipientIds: targetUids,
      title: notifTitle,
      body: notifBody,
      type: type,
      relatedId: relatedId,
      senderUid: senderUid,
      senderName: senderName,
    );
  }

  // ───────────────────────────── Weekly jobs ─────────────────────────────

  /// Monday (YYYY-MM-DD) of the week containing [date] (device local time).
  static String weekKeyOf(DateTime date) {
    final d = DateTime(date.year, date.month, date.day);
    final monday = d.subtract(Duration(days: d.weekday - DateTime.monday));
    return _fmt(monday);
  }

  static String _fmt(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  /// Runs every idempotent "scheduled" job. Safe to call on every app start:
  /// each job records that it ran, so it executes at most once per week no
  /// matter how many devices open the app.
  static Future<void> runScheduledJobs() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    try {
      final doc = await FirestoreCacheService.getDocCacheFirst(
        _db.collection('users').doc(user.uid),
      );
      final role = doc.data()?['role'] as String?;
      if (role == 'admin') {
        await runCleaningWeekNotify();
        await runWeeklyReset(user.uid, skipRoleCheck: true);
        await cleanupGhostTeamAndUnitMembers();
        await syncUsersTeamNames();
        await ensureAppVersionConfig();
      }
    } catch (e) {
      debugPrint('runScheduledJobs check failed: $e');
    }
  }

  /// Cleans up deleted/ghost user UIDs from `teams.memberIds` and
  /// `units.memberUids` in Firestore so stored arrays stay accurate.
  ///
  /// Throttled locally to at most once every 24 hours per admin device so
  /// reopening the app does not re-download `users`, `teams`, and `units`.
  static Future<void> cleanupGhostTeamAndUnitMembers() async {
    const taskKey = 'cleanup_ghost_members';
    if (!await FirestoreCacheService.shouldRunPeriodicTask(
      taskKey,
      minInterval: const Duration(hours: 24),
    )) {
      return;
    }
    try {
      // Authoritative server reads are required here: a partial local cache
      // (e.g. containing only the admin's own user doc) would falsely treat
      // other real members as ghosts and remove them from teams/units.
      final usersSnap = await _db
          .collection('users')
          .get(const GetOptions(source: Source.server));
      if (usersSnap.metadata.isFromCache) return;
      final validUids = usersSnap.docs.map((d) => d.id).toSet();
      if (validUids.isEmpty) return;

      final teamsSnap = await _db
          .collection('teams')
          .get(const GetOptions(source: Source.server));
      for (final doc in teamsSnap.docs) {
        final raw = (doc.data()['memberIds'] as List?)
                ?.map((e) => e.toString())
                .toList() ??
            const <String>[];
        final cleaned = raw.where(validUids.contains).toSet().toList();
        if (cleaned.length != raw.length) {
          await doc.reference.update({'memberIds': cleaned});
        }
      }

      final unitsSnap = await _db
          .collection('units')
          .get(const GetOptions(source: Source.server));
      for (final doc in unitsSnap.docs) {
        final raw = (doc.data()['memberUids'] as List?)
                ?.map((e) => e.toString())
                .toList() ??
            const <String>[];
        final cleaned = raw.where(validUids.contains).toSet().toList();
        if (cleaned.length != raw.length) {
          await doc.reference.update({'memberUids': cleaned});
        }
      }
      await FirestoreCacheService.markPeriodicTaskRan(taskKey);
    } catch (e) {
      debugPrint('cleanupGhostTeamAndUnitMembers skipped: $e');
    }
  }

  /// Syncs human-readable `teamNames` onto every `users/{uid}` document in
  /// Firestore based on active team memberships (`teams.memberIds` and
  /// `users.teamIds`) so admins viewing Firebase Console see team names
  /// directly alongside `teamIds`.
  static Future<void> syncUsersTeamNames() async {
    const taskKey = 'sync_users_team_names_v1';
    if (!await FirestoreCacheService.shouldRunPeriodicTask(
      taskKey,
      minInterval: const Duration(hours: 12),
    )) {
      return;
    }
    try {
      final teamsSnap = await _db
          .collection('teams')
          .get(const GetOptions(source: Source.server));
      if (teamsSnap.metadata.isFromCache) return;

      final teamNameById = <String, String>{};
      final teamIdsByUser = <String, Set<String>>{};
      for (final doc in teamsSnap.docs) {
        final data = doc.data();
        final name = (data['name'] as String?)?.trim() ?? '';
        if (name.isEmpty) continue;
        teamNameById[doc.id] = name;
        final memberIds = (data['memberIds'] as List?)
                ?.map((e) => e.toString())
                .toList() ??
            const <String>[];
        for (final uid in memberIds) {
          teamIdsByUser.putIfAbsent(uid, () => <String>{}).add(doc.id);
        }
      }

      final usersSnap = await _db
          .collection('users')
          .get(const GetOptions(source: Source.server));
      if (usersSnap.metadata.isFromCache) return;

      WriteBatch batch = _db.batch();
      int ops = 0;

      for (final doc in usersSnap.docs) {
        final data = doc.data();
        final userTeamIds = <String>{
          ...?((data['teamIds'] as List?)?.map((e) => e.toString())),
          ...?(teamIdsByUser[doc.id]),
        };
        final expectedNames = userTeamIds
            .map((id) => teamNameById[id])
            .whereType<String>()
            .toSet()
            .toList()
          ..sort();

        final existingNames = (data['teamNames'] as List?)
                ?.map((e) => e.toString())
                .toList() ??
            const <String>[];

        final same = existingNames.length == expectedNames.length &&
            List.generate(
              expectedNames.length,
              (i) => existingNames[i] == expectedNames[i],
            ).every((eq) => eq);

        if (!same || !data.containsKey('teamNames')) {
          batch.update(doc.reference, {'teamNames': expectedNames});
          ops++;
          if (ops >= 400) {
            await batch.commit();
            batch = _db.batch();
            ops = 0;
          }
        }
      }

      if (ops > 0) {
        await batch.commit();
      }
      await FirestoreCacheService.markPeriodicTaskRan(taskKey);
    } catch (e) {
      debugPrint('syncUsersTeamNames skipped: $e');
    }
  }

  /// Ensures `app_config/version` exists in Firestore so admins can bump
  /// `minVersion` / `minBuildNumber` from Firebase Console whenever a new
  /// Play Store release goes live to force all older installs to update.
  static Future<void> ensureAppVersionConfig() async {
    const taskKey = 'ensure_app_version_config_v1';
    if (!await FirestoreCacheService.shouldRunPeriodicTask(
      taskKey,
      minInterval: const Duration(hours: 24),
    )) {
      return;
    }
    try {
      final ref = _db.collection('app_config').doc('version');
      final doc = await ref.get(const GetOptions(source: Source.server));
      if (!doc.exists) {
        await ref.set({
          'minVersion': AppConstants.appVersion,
          'minBuildNumber': AppConstants.appBuildNumber,
          'forceUpdate': true,
          'storeUrl': AppConstants.playStoreUrl,
          'message':
              'Yeni güvenlik ve performans güncellemeleri yayınlandı. Uygulamayı kullanmaya devam etmek için lütfen son sürüme güncelleyin.',
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
      await FirestoreCacheService.markPeriodicTaskRan(taskKey);
    } catch (e) {
      debugPrint('ensureAppVersionConfig skipped: $e');
    }
  }

  /// Replacement for `notifyCleaningWeek` (was: Monday 09:00). The first
  /// signed-in device that opens the app on/after Monday 09:00 sends the
  /// week's cleaning notifications.
  static Future<void> runCleaningWeekNotify() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final now = DateTime.now();
    if (now.weekday == DateTime.monday && now.hour < 9) return;

    final weekKey = weekKeyOf(now);
    const jobKey = 'cleaning_notify';
    if (await FirestoreCacheService.isPeriodCompleted(jobKey, weekKey)) {
      return;
    }

    final ref = _db.collection('cleaning_schedule').doc(weekKey);
    try {
      final snap = await ref.get();
      if (!snap.exists) return;
      final data = snap.data() ?? {};
      if (data['notifiedAt'] != null || data['completed'] == true) {
        await FirestoreCacheService.markPeriodCompleted(jobKey, weekKey);
        return;
      }

      final uids = (await _resolveResponsibleUids(data)).toSet()
        ..removeWhere((e) => e.isEmpty);

      var didNotify = false;
      await _db.runTransaction((txn) async {
        final fresh = await txn.get(ref);
        if (!fresh.exists) return;
        final f = fresh.data() ?? {};
        if (f['notifiedAt'] != null || f['completed'] == true) return;

        final ts = FieldValue.serverTimestamp();
        for (final r in uids) {
          txn.set(_db.collection('notifications').doc(), {
            'recipientId': r,
            'senderUid': uid,
            'senderName': 'SARGE',
            'title': 'Temizlik sırası sizde',
            'body': 'Bu hafta temizlik/malzeme alma sırası sizde.',
            'type': 'cleaning',
            'relatedId': weekKey,
            'isRead': false,
            'createdAt': ts,
          });
        }
        txn.update(ref, {'notifiedAt': ts});
        didNotify = true;
      });

      await FirestoreCacheService.markPeriodCompleted(jobKey, weekKey);

      if (didNotify && uids.isNotEmpty) {
        unawaited(OneSignalService.sendPush(
          recipientUids: uids.toList(),
          title: 'Temizlik sırası sizde',
          body: 'Bu hafta temizlik/malzeme alma sırası sizde.',
          type: 'cleaning',
          relatedId: weekKey,
        ));
      }
    } catch (e) {
      debugPrint('runCleaningWeekNotify failed: $e');
    }
  }

  static Future<List<String>> _resolveResponsibleUids(
      Map<String, dynamic> d) async {
    final overrideType = d['overrideAssignmentType'];
    final isOverridden = overrideType is String && overrideType.isNotEmpty;
    final type = isOverridden ? overrideType : d['assignmentType'];
    final overrideIds = d['overrideTargetIds'];
    final List targetIds =
        isOverridden && overrideIds is List && overrideIds.isNotEmpty
            ? overrideIds
            : (d['targetIds'] as List? ?? const []);
    if (targetIds.isEmpty) return [];

    if (type == 'team') {
      final doc = await FirestoreCacheService.getDocCacheFirst(
        _db.collection('teams').doc('${targetIds.first}'),
      );
      return ((doc.data()?['memberIds'] as List?) ?? const [])
          .whereType<String>()
          .toList();
    }
    if (type == 'unit') {
      final doc = await FirestoreCacheService.getDocCacheFirst(
        _db.collection('units').doc('${targetIds.first}'),
      );
      return ((doc.data()?['memberUids'] as List?) ?? const [])
          .whereType<String>()
          .toList();
    }
    return targetIds.whereType<String>().toList();
  }

  /// Replacement for `resetWeeklyPoints` (was: Monday 00:00). Firestore rules
  /// only let admins rewrite other users' points, so this runs the first time
  /// an ADMIN opens the app in a new week.
  static Future<void> runWeeklyReset(
    String uid, {
    bool skipRoleCheck = false,
  }) async {
    try {
      final currentMonday = DateTime.parse(weekKeyOf(DateTime.now()));
      final prevMonday = currentMonday.subtract(const Duration(days: 7));
      final endingWeekKey = _fmt(prevMonday);

      const jobKey = 'weekly_reset';
      if (await FirestoreCacheService.isPeriodCompleted(jobKey, endingWeekKey)) {
        return;
      }

      if (!skipRoleCheck) {
        final me = await FirestoreCacheService.getDocCacheFirst(
          _db.collection('users').doc(uid),
        );
        if (me.data()?['role'] != 'admin') return;
      }

      final metaRef = _db.collection('weekly_meta').doc('config');
      final meta = await metaRef.get();
      final last = meta.data()?['lastResetWeekKey'] as String?;
      // Already reset for this (or a later) week.
      if (last != null && last.compareTo(endingWeekKey) >= 0) {
        await FirestoreCacheService.markPeriodCompleted(jobKey, endingWeekKey);
        return;
      }

      // Claim the job first so a second admin device doesn't run it again.
      await metaRef.set({
        'lastResetWeekKey': endingWeekKey,
        'lastResetAt': FieldValue.serverTimestamp(),
      });

      final usersSnap = await _db
          .collection('users')
          .where('weeklyPoints', isGreaterThan: 0)
          .get();

      final entries = usersSnap.docs.map((doc) {
        final d = doc.data();
        return {
          'uid': doc.id,
          'displayName': d['displayName'] ?? 'İsimsiz Üye',
          'points': (d['weeklyPoints'] as num?)?.toInt() ?? 0,
          'photoUrl': d['photoUrl'],
        };
      }).toList()
        ..sort((a, b) => (b['points'] as int).compareTo(a['points'] as int));

      if (entries.isNotEmpty) {
        await _db
            .collection('weekly_leaderboard_archive')
            .doc(endingWeekKey)
            .set({
          'weekKey': endingWeekKey,
          'weekStart': Timestamp.fromDate(prevMonday),
          'entries': entries,
          'archivedAt': FieldValue.serverTimestamp(),
        });
      }

      // Firestore batches are limited to 500 writes.
      final docs = usersSnap.docs;
      for (var i = 0; i < docs.length; i += 450) {
        final batch = _db.batch();
        for (final doc in docs.skip(i).take(450)) {
          batch.update(doc.reference, {'weeklyPoints': 0});
        }
        await batch.commit();
      }
      await FirestoreCacheService.markPeriodCompleted(jobKey, endingWeekKey);
      debugPrint('Weekly points archived/reset for $endingWeekKey');
    } catch (e) {
      debugPrint('runWeeklyReset failed: $e');
    }
  }

  // ─────────────────────────── Account cleanup ───────────────────────────

  /// Replacement for `cleanupDeletedUser`. Must run BEFORE `user.delete()`
  /// while the user is still authenticated (rules check `request.auth.uid`).
  static Future<void> cleanupUserData(String uid) async {
    Future<void> safe(String label, Future<void> Function() fn) async {
      try {
        await fn();
      } catch (e) {
        debugPrint('cleanup [$label] skipped: $e');
      }
    }

    await safe('teams', () async {
      final snap = await _db
          .collection('teams')
          .where('memberIds', arrayContains: uid)
          .get();
      for (final doc in snap.docs) {
        await doc.reference.update({
          'memberIds': FieldValue.arrayRemove([uid]),
          if (doc.data()['leadUid'] == uid) 'leadUid': null,
        });
      }
      final lead =
          await _db.collection('teams').where('leadUid', isEqualTo: uid).get();
      for (final doc in lead.docs) {
        await doc.reference.update({
          'leadUid': null,
          'memberIds': FieldValue.arrayRemove([uid]),
        });
      }
    });

    await safe('units', () async {
      final snap = await _db
          .collection('units')
          .where('memberUids', arrayContains: uid)
          .get();
      for (final doc in snap.docs) {
        await doc.reference.update({
          'memberUids': FieldValue.arrayRemove([uid]),
          if (doc.data()['unitLeadUid'] == uid) 'unitLeadUid': null,
        });
      }
      final lead = await _db
          .collection('units')
          .where('unitLeadUid', isEqualTo: uid)
          .get();
      for (final doc in lead.docs) {
        await doc.reference.update({
          'unitLeadUid': null,
          'memberUids': FieldValue.arrayRemove([uid]),
        });
      }
    });

    await safe('fcm_token',
        () => _db.collection('fcm_tokens').doc(uid).delete());
    await safe('presence', () => _db.collection('presence').doc(uid).delete());

    // User document last (other steps may depend on it in rules).
    await safe('user_doc', () => _db.collection('users').doc(uid).delete());
  }
}

/// Runs weekly/scheduled maintenance jobs once per sign-in.
///
/// NOTE: Real-time push notifications are delivered directly to all devices via
/// OneSignal (even when the app is completely closed), so we do NOT listen to
/// Firestore notification snapshots here to avoid delayed/batched local popups
/// when the app wakes up.
class NotificationWatcher {
  NotificationWatcher([this._plugin]);

  // Kept for backwards-compatible constructor signature.
  // ignore: unused_field
  final FlutterLocalNotificationsPlugin? _plugin;
  StreamSubscription? _authSub;

  void start() {
    _authSub ??= FirebaseAuth.instance.authStateChanges().listen((user) {
      if (user == null) return;
      LocalBackend.runScheduledJobs();
    });
  }
}
