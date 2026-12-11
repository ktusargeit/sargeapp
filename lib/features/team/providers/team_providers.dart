import 'dart:io';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:sarge_depo_app/core/services/imgbb_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/providers/auth_providers.dart';
import '../../../core/models/app_user.dart';
import '../../../core/models/user_profile_models.dart';
import '../../../core/utils/image_utils.dart';
import '../../admin/services/user_title_service.dart';
import '../models/team_models.dart';

/// Stream of all users for the weekly leaderboard.
///
/// Ordered by `weeklyPoints` descending. The order is enforced server-side via
/// `orderBy` and then re-asserted client-side so the rendered ranking can never
/// drift from the actual point value.
final leaderboardProvider = StreamProvider<List<LeaderboardEntry>>((ref) {
  final firestore = ref.watch(firestoreProvider);
  return firestore
      .collection('users')
      .orderBy('weeklyPoints', descending: true)
      .snapshots()
      .map((snap) {
    final entries = snap.docs.map((d) => LeaderboardEntry.fromDoc(d)).toList();
    entries.sort((a, b) => b.weeklyPoints.compareTo(a.weeklyPoints));
    return entries;
  });
});

/// Monday-anchored `YYYY-MM-DD` week key, mirroring the cleaning module's
/// `weekKey` concept (Monday = 0). Used as the id for `weekly_leaderboard_archive`.
String leaderboardWeekKey(DateTime date) {
  final day = DateTime(date.year, date.month, date.day);
  final monday = day.subtract(Duration(days: day.weekday - 1));
  String two(int n) => n.toString().padLeft(2, '0');
  return '${monday.year.toString().padLeft(4, '0')}-${two(monday.month)}-${two(monday.day)}';
}

/// Stream of existing archived week keys, newest first.
final weeklyArchiveWeeksProvider = StreamProvider<List<String>>((ref) {
  final firestore = ref.watch(firestoreProvider);
  return firestore
      .collection('weekly_leaderboard_archive')
      .orderBy('weekStart', descending: true)
      .snapshots()
      .map((snap) => snap.docs.map((d) => d.id).toList());
});

/// Stream of a single archived week's leaderboard, sorted by the archived
/// weekly points descending.
final weeklyArchiveLeaderboardProvider =
    StreamProvider.family<List<LeaderboardEntry>, String>((ref, weekKey) {
  if (weekKey.isEmpty) return Stream.value(const <LeaderboardEntry>[]);
  final firestore = ref.watch(firestoreProvider);
  return firestore
      .collection('weekly_leaderboard_archive')
      .doc(weekKey)
      .snapshots()
      .map((doc) {
    if (!doc.exists) return const <LeaderboardEntry>[];
    final entries = (doc.data()?['entries'] as List?)
            ?.map((e) => LeaderboardEntry.fromArchiveMap(
                Map<String, dynamic>.from(e as Map)))
            .toList() ??
        const <LeaderboardEntry>[];
    final list = List<LeaderboardEntry>.from(entries);
    list.sort((a, b) => b.weeklyPoints.compareTo(a.weeklyPoints));
    return list;
  });
});

/// Weekly reset metadata (`lastResetAt`, `lastResetWeekKey`) written by the
/// `resetWeeklyPoints` scheduled Cloud Function.
final weeklyMetaProvider = StreamProvider<Map<String, dynamic>>((ref) {
  final firestore = ref.watch(firestoreProvider);
  return firestore
      .collection('weekly_meta')
      .doc('config')
      .snapshots()
      .map((doc) => doc.exists ? doc.data()! : const <String, dynamic>{});
});

/// Stream of users currently checked-in to the workshop.
final workshopPresenceProvider = StreamProvider<List<LeaderboardEntry>>((ref) {
  final firestore = ref.watch(firestoreProvider);
  return firestore
      .collection('users')
      .where('inWorkshop', isEqualTo: true)
      .snapshots()
      .map(
          (snap) => snap.docs.map((d) => LeaderboardEntry.fromDoc(d)).toList());
});

/// Stream of all app bug reports & suggestions (excludes workshop faults), newest first.
final bugReportsProvider = StreamProvider<List<BugReport>>((ref) {
  final firestore = ref.watch(firestoreProvider);
  return firestore
      .collection('reports')
      .orderBy('createdAt', descending: true)
      .snapshots()
      .map((snap) => snap.docs
          .map((d) => BugReport.fromDoc(d))
          .where((r) => !r.isWorkshopFault)
          .toList());
});

/// Stream of all physical workshop fault / hazard reports, sorted with active
/// dangerous faults at the top, followed by active normal faults, then resolved.
final workshopFaultsProvider = StreamProvider<List<BugReport>>((ref) {
  final firestore = ref.watch(firestoreProvider);
  return firestore
      .collection('reports')
      .orderBy('createdAt', descending: true)
      .snapshots()
      .map((snap) {
    final faults = snap.docs
        .map((d) => BugReport.fromDoc(d))
        .where((r) => r.isWorkshopFault)
        .toList();
    faults.sort((a, b) {
      if (a.isResolved != b.isResolved) {
        return a.isResolved ? 1 : -1;
      }
      if (!a.isResolved && a.isDangerFault != b.isDangerFault) {
        return a.isDangerFault ? -1 : 1;
      }
      final aTime = a.createdAt ?? DateTime(2000);
      final bTime = b.createdAt ?? DateTime(2000);
      return bTime.compareTo(aTime);
    });
    return faults;
  });
});

/// Stream of all club teams (Elektronik Harp, Roket, Mekanik, etc.).
///
/// Validates `memberIds` against active user profiles (`allUsersProvider`) so
/// deleted/ghost user IDs never inflate team member counts.
final clubTeamsProvider = StreamProvider<List<ClubTeam>>((ref) {
  final firestore = ref.watch(firestoreProvider);
  final validUids = ref
      .watch(allUsersProvider)
      .valueOrNull
      ?.map((u) => u.uid)
      .toSet();
  return firestore.collection('teams').orderBy('name').snapshots().map(
        (snap) => snap.docs.map((d) {
          final team = ClubTeam.fromDoc(d);
          return validUids != null
              ? team.withValidatedMembers(validUids)
              : team;
        }).toList(),
      );
});

/// Stream of Yönetim Kurulu (board) members — users who hold a board role
/// or title. Used by Takımım screen and Hakkımızda screen.
final boardMembersProvider = StreamProvider<List<AppUser>>((ref) {
  final firestore = ref.watch(firestoreProvider);
  return firestore.collection('users').snapshots().map((snap) {
    final members = snap.docs
        .map((d) => AppUser.fromDoc(d))
        .where((u) => u.isBoardMember)
        .toList();

    // Başkan > Başkan Yardımcısı > Üye, sonra isme göre.
    int rank(AppUser u) {
      if (u.role == 'board_president' ||
          u.activeTitles.any((t) => t.titleType == TitleType.boardPresident)) {
        return 0;
      }
      if (u.role == 'board_vice_president' ||
          u.activeTitles.any((t) => t.titleType == TitleType.boardVicePresident)) {
        return 1;
      }
      return 2;
    }

    members.sort((a, b) {
      final r = rank(a).compareTo(rank(b));
      if (r != 0) return r;
      return a.displayName.compareTo(b.displayName);
    });
    return members;
  });
});

class TeamRepository {
  final FirebaseFirestore _firestore;

  TeamRepository(this._firestore);

  Future<void> addPoints(String uid, int amount, {String? teamId}) async {
    await _firestore.collection('users').doc(uid).update({
      'points': FieldValue.increment(amount),
      'weeklyPoints': FieldValue.increment(amount),
      if (teamId != null && teamId.isNotEmpty)
        'teamPoints.$teamId': FieldValue.increment(amount),
    });
  }

  Future<void> setWorkshopPresence(String uid, bool present) async {
    await _firestore.collection('users').doc(uid).update({
      'inWorkshop': present,
    });
  }

  Future<String> uploadReportImage(String reportId,
      {File? file, Uint8List? bytes}) async {
    final PickedImage img =
        file != null ? PickedImage(dartFile: file) : PickedImage(bytes: bytes);
    final compressed = await img.compressedUploadBytes();
    var uploadBytes = compressed.isNotEmpty ? compressed : bytes;
    if (uploadBytes == null && file != null) {
      uploadBytes = await file.readAsBytes();
    }
    if (uploadBytes == null) {
      throw Exception('No image data provided');
    }
    final url = await ImgbbService.uploadImage(uploadBytes);
    if (url == null) throw Exception('Image upload failed');
    return url;
  }

  Future<String> submitReport({
    required String title,
    required String message,
    required String submittedBy,
    required String submittedByName,
    String? imageUrl,
    String type = 'bug',
    String? location,
  }) async {
    final docRef = await _firestore.collection('reports').add({
      'title': title.trim(),
      'message': message.trim(),
      'submittedBy': submittedBy,
      'submittedByName': submittedByName,
      'createdAt': FieldValue.serverTimestamp(),
      'status': 'open',
      'type': type,
      if (location != null && location.trim().isNotEmpty)
        'location': location.trim(),
      'imageUrl': imageUrl,
    });
    return docRef.id;
  }

  Future<void> resolveReport(String id, bool resolved) async {
    await _firestore
        .collection('reports')
        .doc(id)
        .update(resolved ? {'status': 'done'} : {'status': 'open'});
  }

  Future<void> updateReportStatus(String id, String status) async {
    await _firestore.collection('reports').doc(id).update({'status': status});
  }

  /// Atomically approves a team membership application: adds the applicant to
  /// `teams/{teamId}.memberIds`, adds `teamId` to `users/{applicantUid}.teamIds`,
  /// and marks `teamApplications/{applicationId}` as `approved`.
  Future<void> approveTeamApplication({
    required String applicationId,
    String? teamId,
    String? teamName,
    String? applicantUid,
    String? reviewerUid,
  }) async {
    String? resolvedTeamName = teamName?.trim();
    if ((resolvedTeamName == null || resolvedTeamName.isEmpty) &&
        teamId != null &&
        teamId.isNotEmpty) {
      try {
        final teamDoc =
            await _firestore.collection('teams').doc(teamId).get();
        final name = teamDoc.data()?['name'] as String?;
        if (name != null && name.trim().isNotEmpty) {
          resolvedTeamName = name.trim();
        }
      } catch (_) {}
    }

    final batch = _firestore.batch();
    if (teamId != null &&
        teamId.isNotEmpty &&
        applicantUid != null &&
        applicantUid.isNotEmpty) {
      batch.update(
        _firestore.collection('teams').doc(teamId),
        {
          'memberIds': FieldValue.arrayUnion([applicantUid]),
        },
      );
      batch.update(
        _firestore.collection('users').doc(applicantUid),
        {
          'teamIds': FieldValue.arrayUnion([teamId]),
          if (resolvedTeamName != null && resolvedTeamName.isNotEmpty)
            'teamNames': FieldValue.arrayUnion([resolvedTeamName]),
        },
      );
    }
    batch.update(
      _firestore.collection('teamApplications').doc(applicationId),
      {
        'status': 'approved',
        if (reviewerUid != null && reviewerUid.isNotEmpty)
          'reviewedBy': reviewerUid,
        'reviewedAt': FieldValue.serverTimestamp(),
      },
    );
    await batch.commit();
  }

  /// Marks a team membership application as `rejected`.
  Future<void> rejectTeamApplication({
    required String applicationId,
    String? reviewerUid,
  }) async {
    await _firestore
        .collection('teamApplications')
        .doc(applicationId)
        .update({
      'status': 'rejected',
      if (reviewerUid != null && reviewerUid.isNotEmpty)
        'reviewedBy': reviewerUid,
      'reviewedAt': FieldValue.serverTimestamp(),
    });
  }
}

/// Stream of all units with teamId.
final teamUnitListProvider = StreamProvider<List<Map<String, dynamic>>>((ref) {
  final firestore = ref.watch(firestoreProvider);
  return firestore
      .collection('units')
      .orderBy('name')
      .snapshots()
      .map((snap) => snap.docs.map((d) {
            final data = d.data();
            return {
              'id': d.id,
              'name': data['name'] as String? ?? '',
              'teamId': data['teamId'] as String? ?? '',
              'unitLeadUid': data['unitLeadUid'] as String? ?? '',
            };
          }).toList());
});

/// Units filtered by a specific teamId.
///
/// Equality-only query (no server-side `orderBy`) so it never requires a
/// composite index. Sorting happens client-side below, which is safe for these
/// small per-team unit lists.
final teamUnitsProvider =
    StreamProvider.family<List<Map<String, dynamic>>, String>((ref, teamId) {
  final firestore = ref.watch(firestoreProvider);
  final validUids = ref
      .watch(allUsersProvider)
      .valueOrNull
      ?.map((u) => u.uid)
      .toSet();
  return firestore
      .collection('units')
      .where('teamId', isEqualTo: teamId)
      .snapshots()
      .map((snap) {
    final units = snap.docs.map((d) {
      final data = d.data();
      final rawMembers = (data['memberUids'] as List?)
              ?.map((e) => e.toString())
              .where((e) => e.isNotEmpty)
              .toSet()
              .toList() ??
          const <String>[];
      final memberUids = validUids != null
          ? rawMembers.where(validUids.contains).toList()
          : rawMembers;
      return {
        'id': d.id,
        'name': data['name'] as String? ?? '',
        'teamId': data['teamId'] as String? ?? '',
        'unitLeadUid': data['unitLeadUid'] as String? ?? '',
        'memberUids': memberUids,
      };
    }).toList();
    units.sort((a, b) => (a['name'] as String).compareTo(b['name'] as String));
    return units;
  });
});

/// Stream of team members (only active users whose uid is in team.memberIds).
final teamMembersProvider =
    StreamProvider.family<List<AppUser>, String>((ref, teamId) {
  final firestore = ref.watch(firestoreProvider);
  return firestore
      .collection('teams')
      .doc(teamId)
      .snapshots()
      .asyncMap((teamDoc) async {
    final data = teamDoc.data();
    final memberIds = (data?['memberIds'] as List?)
            ?.map((e) => e.toString())
            .where((e) => e.isNotEmpty)
            .toSet()
            .toList() ??
        [];
    if (memberIds.isEmpty) return <AppUser>[];

    final users = <AppUser>[];
    final addedUids = <String>{};

    final chunks = <List<String>>[];
    for (var i = 0; i < memberIds.length; i += 10) {
      chunks.add(memberIds.sublist(
          i, i + 10 > memberIds.length ? memberIds.length : i + 10));
    }
    for (final chunk in chunks) {
      final snap = await firestore
          .collection('users')
          .where(FieldPath.documentId, whereIn: chunk)
          .get();
      for (final doc in snap.docs) {
        if (!addedUids.contains(doc.id)) {
          users.add(AppUser.fromDoc(doc));
          addedUids.add(doc.id);
        }
      }
    }
    users.sort((a, b) => a.displayName.compareTo(b.displayName));
    return users;
  });
});

/// Typed, team-scoped units ("birimler").
///
/// Equality-only query (no server-side `orderBy`) so it never requires a
/// composite index; sorting happens client-side below.
final teamUnitsListProvider =
    StreamProvider.family<List<TeamUnit>, String>((ref, teamId) {
  final firestore = ref.watch(firestoreProvider);
  final validUids = ref
      .watch(allUsersProvider)
      .valueOrNull
      ?.map((u) => u.uid)
      .toSet();
  return firestore
      .collection('units')
      .where('teamId', isEqualTo: teamId)
      .snapshots()
      .map((snap) {
    final units = snap.docs.map((d) {
      final unit = TeamUnit.fromDoc(d);
      return validUids != null ? unit.withValidatedMembers(validUids) : unit;
    }).toList();
    units.sort((a, b) => a.name.compareTo(b.name));
    return units;
  });
});

/// Live stream of a single unit document.
final unitDocProvider = StreamProvider.family<TeamUnit?, String>((ref, unitId) {
  final firestore = ref.watch(firestoreProvider);
  final validUids = ref
      .watch(allUsersProvider)
      .valueOrNull
      ?.map((u) => u.uid)
      .toSet();
  return firestore
      .collection('units')
      .doc(unitId)
      .snapshots()
      .map((doc) {
    if (!doc.exists) return null;
    final unit = TeamUnit.fromDoc(doc);
    return validUids != null ? unit.withValidatedMembers(validUids) : unit;
  });
});

/// Resolves a unit's members into full [AppUser] profiles.
final unitMembersProvider =
    StreamProvider.family<List<AppUser>, String>((ref, unitId) {
  final firestore = ref.watch(firestoreProvider);
  return firestore
      .collection('units')
      .doc(unitId)
      .snapshots()
      .asyncMap((doc) async {
    final data = doc.data();
    final memberUids =
        (data?['memberUids'] as List?)?.map((e) => e.toString()).toList() ??
            const [];
    if (memberUids.isEmpty) return <AppUser>[];
    final users = <AppUser>[];
    for (var i = 0; i < memberUids.length; i += 10) {
      final chunk = memberUids.sublist(
          i, i + 10 > memberUids.length ? memberUids.length : i + 10);
      final snap = await firestore
          .collection('users')
          .where(FieldPath.documentId, whereIn: chunk)
          .get();
      for (final doc in snap.docs) {
        users.add(AppUser.fromDoc(doc));
      }
    }
    users.sort((a, b) => a.displayName.compareTo(b.displayName));
    return users;
  });
});

/// Service for managing team-scoped units ("birimler") and their leads.
///
/// Integrates with [UserTitleService] so that assigning a user as a unit lead
/// automatically grants an active `unit_lead` title (with the unit name), and
/// removing them retires that title.
class UnitService {
  final FirebaseFirestore _firestore;
  UnitService(this._firestore);

  Future<void> createUnit({
    required String teamId,
    required String name,
    String? description,
  }) async {
    await _firestore.collection('units').add({
      'teamId': teamId,
      'name': name.trim(),
      'description': description == null || description.trim().isEmpty
          ? null
          : description.trim(),
      'memberUids': <String>[],
      'unitLeadUid': null,
      'createdAt': FieldValue.serverTimestamp(),
    });
  }

  Future<void> updateUnit({
    required String unitId,
    required String name,
    String? description,
  }) async {
    await _firestore.collection('units').doc(unitId).update({
      'name': name.trim(),
      'description': (description == null || description.trim().isEmpty)
          ? null
          : description.trim(),
    });
  }

  Future<void> deleteUnit(String unitId) async {
    await _firestore.collection('units').doc(unitId).delete();
  }

  Future<void> addMember(String unitId, String uid) async {
    await _firestore.collection('units').doc(unitId).update({
      'memberUids': FieldValue.arrayUnion([uid]),
    });
  }

  Future<void> removeMember(String unitId, String uid) async {
    await _firestore.collection('units').doc(unitId).update({
      'memberUids': FieldValue.arrayRemove([uid]),
    });
  }

  /// Assigns [uid] as the unit lead, optionally granting a `unit_lead` title.
  ///
  /// If the unit already has a lead, their active matching title is retired
  /// first. Then the new lead (if any) gets an auto-granted `unit_lead` title
  /// via [UserTitleService.addTitle].
  Future<void> setUnitLead({
    required TeamUnit unit,
    String? newLeadUid,
  }) async {
    final titleService = UserTitleService(_firestore);

    // Retire the previous lead's active title for this unit.
    final previousLeadUid = unit.unitLeadUid;
    if (previousLeadUid != null && previousLeadUid.isNotEmpty) {
      try {
        await titleService.retireUnitLeadTitle(
          uid: previousLeadUid,
          unitName: unit.name,
        );
      } catch (_) {
        // Title integration is best-effort; the unit doc update still proceeds.
      }
    }

    await _firestore.collection('units').doc(unit.id).update({
      'unitLeadUid': newLeadUid,
    });

    // Grant the new lead an active `unit_lead` title.
    if (newLeadUid != null && newLeadUid.isNotEmpty) {
      try {
        await titleService.addTitle(
          uid: newLeadUid,
          titleType: 'unit_lead',
          unitName: unit.name,
        );
      } catch (_) {
        // Best-effort; the unit doc already reflects the lead assignment.
      }
    }
  }
}

final unitServiceProvider = Provider<UnitService>((ref) {
  return UnitService(ref.watch(firestoreProvider));
});

/// Team applications stream (for admin to review).
final teamApplicationsProvider =
    StreamProvider<List<Map<String, dynamic>>>((ref) {
  final firestore = ref.watch(firestoreProvider);
  return firestore
      .collection('teamApplications')
      .orderBy('appliedAt', descending: true)
      .snapshots()
      .map((snap) => snap.docs.map((d) {
            final data = d.data();
            data['id'] = d.id;
            return data;
          }).toList());
});

final teamRepositoryProvider = Provider<TeamRepository>((ref) {
  return TeamRepository(ref.watch(firestoreProvider));
});
