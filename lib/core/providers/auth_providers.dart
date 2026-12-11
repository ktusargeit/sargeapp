import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/app_user.dart';
import '../services/local_backend_service.dart';
import '../services/local_cache_service.dart';
import '../../features/notifications/providers/notification_providers.dart';

/// Raw Firebase Auth instance
final firebaseAuthProvider =
    Provider<FirebaseAuth>((ref) => FirebaseAuth.instance);

/// Raw Firestore instance
final firestoreProvider =
    Provider<FirebaseFirestore>((ref) => FirebaseFirestore.instance);

/// Stream of the raw Firebase auth user (null when signed out)
final authStateProvider = StreamProvider<User?>((ref) {
  return ref.watch(firebaseAuthProvider).authStateChanges();
});

/// Stream of the current user's Firestore profile document (role, points, etc.)
///
/// IMPORTANT: `authState.value` (not `.valueOrNull`) would RETHROW when the
/// auth provider is in an error state, which tears down every widget that
/// watches this provider — including the shell's bottom navigation bar. Use
/// `.valueOrNull` so an auth hiccup degrades to a null user instead of a crash.
final currentAppUserProvider = StreamProvider<AppUser?>((ref) async* {
  final authState = ref.watch(authStateProvider);
  final user = authState.valueOrNull;
  if (user == null) {
    yield null;
    return;
  }

  // Emit locally cached profile immediately on launch so returning users do
  // not wait for a network round-trip, then stream live deltas from Firestore.
  // Skip stale cache while an explicit signIn() server-side suspension check
  // is running so a newly suspended user cannot flash into the app.
  if (!AuthController.signInCheckInProgress) {
    final cached = await LocalCacheService.loadCurrentUser(user.uid);
    if (cached != null) {
      yield cached;
    }
  }

  final firestore = ref.watch(firestoreProvider);
  final stream = firestore
      .collection('users')
      .doc(user.uid)
      .snapshots()
      .where((doc) => doc.exists || !AuthController.accountMutationInProgress)
      .handleError((error) async {
    if (error.toString().contains('permission-denied')) {
      try {
        await user.getIdToken(true);
      } catch (_) {}
    }
  });

  await for (final doc in stream) {
    if (!doc.exists) {
      // Never sign out while signUp/signIn/account-mutation is creating or
      // verifying the user's Firestore document (fixes "No user currently
      // signed in." race condition on Android during registration).
      if (AuthController.accountMutationInProgress ||
          AuthController.signInCheckInProgress) {
        continue;
      }
      // Only sign out when the server confirms the user document was deleted;
      // an offline cold cache miss must never force a sign-out.
      if (!doc.metadata.isFromCache) {
        await LocalCacheService.clearCurrentUser(user.uid);
        await ref.read(authControllerProvider).signOut();
        yield null;
      }
      continue;
    }
    final appUser = AppUser.fromDoc(doc);
    if (!AuthController.signInCheckInProgress) {
      if (appUser.isSuspended) {
        // Clear cached club directory while retaining the suspended flag on the
        // current-user cache so an offline relaunch still sees isSuspended=true.
        unawaited(LocalCacheService.clearUsersList());
      }
      unawaited(LocalCacheService.saveCurrentUser(appUser));
    }
    yield appUser;
  }
});

// ─── Registration approval (onay) ──────────────────────────────────────────
//
// GUEST LOGIN HAS BEEN REMOVED (v4.4.0). The app is only reachable with an
// approved, registered account. Anything that needs to know whether the current
// session is a real, approved member reads [currentAppUserProvider] (or the
// helpers below).

/// Whether the signed-in user's registration has been approved by an admin.
///
/// `false` while the profile document is still loading, so callers can treat
/// "not known yet" exactly like "not approved" without crashing. Widgets that
/// want to distinguish the two should read [currentAppUserProvider] directly
/// and `.valueOrNull` first.
final isApprovedProvider = Provider<bool>((ref) {
  final appUser = ref.watch(currentAppUserProvider).valueOrNull;
  return appUser?.isApproved ?? false;
});

/// Whether the signed-in user exists but is still waiting for admin approval.
final isPendingApprovalProvider = Provider<bool>((ref) {
  final appUser = ref.watch(currentAppUserProvider).valueOrNull;
  return appUser?.isPendingApproval ?? false;
});

/// Whether the signed-in user's account is currently suspended.
final isSuspendedProvider = Provider<bool>((ref) {
  final appUser = ref.watch(currentAppUserProvider).valueOrNull;
  return appUser?.isSuspended ?? false;
});

/// All users whose registration is still `pending`.
///
/// Backs BOTH the admin "Kayıt Onayları" tab and the waiting screen's
/// "who else is waiting" list. The Firestore rules allow this read for an
/// unapproved signed-in user (see `firestore.rules` → `isWaitingForApproval`).
final pendingApprovalsProvider = StreamProvider<List<AppUser>>((ref) {
  final firestore = ref.watch(firestoreProvider);
  return firestore
      .collection('users')
      .where('approvalStatus', isEqualTo: approvalPending)
      .snapshots()
      .map((snap) {
    final users = snap.docs.map((d) => AppUser.fromDoc(d)).toList();
    users.sort((a, b) =>
        a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));
    return users;
  });
});

/// Convenience: is the current user an admin?
final isAdminProvider = Provider<bool>((ref) {
  final appUser = ref.watch(currentAppUserProvider).valueOrNull;
  return appUser?.isAdmin ?? false;
});

/// Stream of any user's profile document by uid.
final userProfileProvider = StreamProvider.family<AppUser?, String>((ref, uid) {
  final firestore = ref.watch(firestoreProvider);
  return firestore.collection('users').doc(uid).snapshots().map((doc) {
    if (!doc.exists) return null;
    return AppUser.fromDoc(doc);
  });
});

/// Stream of all registered users, ordered by displayName.
///
/// Emits the locally persisted member directory immediately on startup and
/// then streams incremental Firestore snapshots (persisted locally via
/// Firestore offline cache + [LocalCacheService]).
final allUsersProvider = StreamProvider<List<AppUser>>((ref) async* {
  final cached = await LocalCacheService.loadUsersList();
  if (cached != null && cached.isNotEmpty) {
    yield cached;
  }

  final firestore = ref.watch(firestoreProvider);
  final stream = firestore.collection('users').orderBy('displayName').snapshots();
  await for (final snap in stream) {
    final users = snap.docs.map((d) => AppUser.fromDoc(d)).toList();
    if (users.isNotEmpty) {
      unawaited(LocalCacheService.saveUsersList(users));
    }
    yield users;
  }
});

/// Auth controller for sign in / sign up / sign out / guest actions.
class AuthController {
  static bool accountMutationInProgress = false;
  static bool signInCheckInProgress = false;
  final FirebaseAuth _auth;
  final FirebaseFirestore _firestore;
  final Ref _ref;

  AuthController(this._auth, this._firestore, this._ref);

  Future<void> signIn({required String email, required String password}) async {
    signInCheckInProgress = true;
    try {
      // Clear any stale local cache before authenticating so a newly suspended
      // account can never bypass the guard via an old cached profile.
      await LocalCacheService.clearAllUserCaches();

      final cred = await _auth.signInWithEmailAndPassword(
          email: email.trim(), password: password);

      try {
        await cred.user?.getIdToken(true);
      } catch (_) {}

      final uid = cred.user?.uid;
      if (uid != null) {
        DocumentSnapshot<Map<String, dynamic>> doc;
        try {
          try {
            // Force a live server read so stale Firestore offline cache cannot
            // let a newly suspended user slip through login.
            doc = await _firestore
                .collection('users')
                .doc(uid)
                .get(const GetOptions(source: Source.server));
          } on FirebaseException catch (e) {
            if (e.code == 'unavailable') {
              doc = await _firestore.collection('users').doc(uid).get();
            } else {
              rethrow;
            }
          }
        } catch (_) {
          // Never leave an unverified session signed in if the suspension
          // check itself fails.
          await LocalCacheService.clearAllUserCaches();
          await _auth.signOut();
          _ref.invalidate(currentAppUserProvider);
          _ref.invalidate(pendingApprovalsProvider);
          _ref.invalidate(allUsersProvider);
          rethrow;
        }

        if (!doc.exists) {
          await LocalCacheService.clearAllUserCaches();
          await _auth.signOut();
          _ref.invalidate(currentAppUserProvider);
          _ref.invalidate(pendingApprovalsProvider);
          _ref.invalidate(allUsersProvider);
          throw FirebaseAuthException(
            code: 'account-deleted',
            message: 'Bu hesap silinmiştir veya sistemde kayıtlı değildir.',
          );
        }

        if (doc.data()?['isSuspended'] == true) {
          final reason = doc.data()?['suspendedReason'] as String?;
          await LocalCacheService.clearAllUserCaches();
          await _auth.signOut();
          _ref.invalidate(currentAppUserProvider);
          _ref.invalidate(pendingApprovalsProvider);
          _ref.invalidate(allUsersProvider);
          throw FirebaseAuthException(
            code: 'account-suspended',
            message: AppUser.buildSuspendedMessage(reason),
          );
        }
      }

      signInCheckInProgress = false;
      _ref.invalidate(currentAppUserProvider);
      _ref.invalidate(pendingApprovalsProvider);
      _ref.invalidate(allUsersProvider);
    } finally {
      signInCheckInProgress = false;
    }
  }

  Future<void> signUp({
    required String email,
    required String password,
    required String displayName,
  }) async {
    accountMutationInProgress = true;
    signInCheckInProgress = true;
    try {
      await LocalCacheService.clearAllUserCaches();
      final cred = await _auth.createUserWithEmailAndPassword(
        email: email.trim(),
        password: password,
      );
      final uid = cred.user!.uid;
      await cred.user!.updateDisplayName(displayName.trim());

      final userDoc = _firestore.collection('users').doc(uid);
      final existing = await userDoc.get();
      if (!existing.exists) {
        try {
          await userDoc.set({
            'email': email.trim(),
            'displayName': displayName.trim(),
            'role': 'member',
            // NEW SIGN-UPS WAIT FOR ADMIN APPROVAL. The user lands on
            // [PendingApprovalScreen] until an admin flips this to 'approved'.
            // Legacy documents have no such field at all and are read as
            // 'approved' (see AppUser.fromDoc), so existing members keep access.
            'approvalStatus': approvalPending,
            'points': 0,
            'weeklyPoints': 0,
            'prevWeeklyPoints': 0,
            'teamPoints': <String, int>{},
            'photoUrl': null,
            'bio': null,
            'department': null,
            'className': null,
            'teamIds': <String>[],
            'teamNames': <String>[],
            'pastTeamIds': <String>[],
            'pastTeams': <Map<String, dynamic>>[],
            'links': <Map<String, dynamic>>[],
            'pastExperiences': <Map<String, dynamic>>[],
            'awards': <Map<String, dynamic>>[],
            'inWorkshop': false,
            'createdAt': FieldValue.serverTimestamp(),
          });
          // Notify ONLY admins immediately (OneSignal push + Firestore) when
          // a new member enters the pending approval queue.
          unawaited(
            NotificationService(_firestore)
                .notifyOnlyAdmins(
                  title: 'Yeni Kayıt Onayı Bekliyor',
                  body:
                      '${displayName.trim()} (${email.trim()}) kayıt oldu ve onay bekliyor.',
                  type: 'pending_approval',
                  relatedId: uid,
                  senderUid: uid,
                  senderName: displayName.trim(),
                )
                .catchError((_) {}),
          );
        } catch (e) {
          // Clean up orphaned auth account
          await cred.user?.delete();
          rethrow;
        }
      }

      accountMutationInProgress = false;
      signInCheckInProgress = false;
      _ref.invalidate(currentAppUserProvider);
      _ref.invalidate(pendingApprovalsProvider);
      _ref.invalidate(allUsersProvider);
    } finally {
      accountMutationInProgress = false;
      signInCheckInProgress = false;
    }
  }

  Future<void> signOut() async {
    await LocalCacheService.clearAllUserCaches();
    _ref.invalidate(currentAppUserProvider);
    _ref.invalidate(pendingApprovalsProvider);
    _ref.invalidate(allUsersProvider);
    await _auth.signOut();
  }

  /// Marks a user's registration as [approvalApproved] (admin action).
  ///
  /// Written by admins from the "Kayıt Onayları" tab. `firestore.rules` grants
  /// `isAdmin()` a full update on the users collection, so no rule change is
  /// needed for this specific write.
  Future<void> approveUser(String uid) async {
    await _firestore.collection('users').doc(uid).update({
      'approvalStatus': approvalApproved,
      'approvedAt': FieldValue.serverTimestamp(),
    });
  }

  /// Marks a user's registration as [approvalRejected] (admin action).
  ///
  /// The Auth account and the Firestore document are intentionally LEFT IN
  /// PLACE: a client cannot delete another user's Auth account, and keeping the
  /// document lets the admin undo the decision later. The rejected user is
  /// blocked from the app exactly like a pending one.
  Future<void> rejectUser(String uid) async {
    await _firestore.collection('users').doc(uid).update({
      'approvalStatus': approvalRejected,
      'rejectedAt': FieldValue.serverTimestamp(),
    });
  }

  /// Deletes the user's Firestore profile document (admin action).
  ///
  /// Used for "Reddet / Sil" on a pending registration. Note that the Firebase
  /// Auth account itself can only be removed with the Admin SDK (the
  /// `onUserDeleted` Cloud Function handles that after the user deletes their
  /// own account), so a deleted document simply means the sign-up screen will
  /// be shown again the next time that uid signs in.
  Future<void> deleteUserDocument(String uid) async {
    await _firestore.collection('users').doc(uid).delete();
  }

  Future<void> sendPasswordReset(String email) async {
    await _auth.sendPasswordResetEmail(email: email.trim());
  }

  /// Deletes the current user's account.
  ///
  ///  1. Re-authenticates with the supplied password (required for `deleteUser`,
  ///     otherwise `requires-recent-login` is thrown).
  ///  2. Deletes the Firebase Auth account (signs the user out on success).
  ///
  /// All Firestore/Storage cleanup (user document, team/unit memberships,
  /// profile photos, FCM token) is handled by the `onUserDeleted` Cloud
  /// Function, which runs with the Admin SDK and bypasses client rules.
  ///
  /// Content the user created (tasks, comments, announcements, reports) is
  /// intentionally left intact so other members can still reference it.
  Future<void> deleteAccount({required String password}) async {
    final user = _auth.currentUser;
    if (user == null) {
      throw Exception('Oturum bulunamadı.');
    }

    // Re-authenticate with the password.
    final credential = EmailAuthProvider.credential(
      email: user.email ?? '',
      password: password,
    );
    await user.reauthenticateWithCredential(credential);

    // Formerly the `cleanupDeletedUser` Cloud Function: clean up Firestore /
    // Storage while still authenticated, then delete the Auth account.
    await LocalBackend.cleanupUserData(user.uid);
    await user.delete();
  }
}

final authControllerProvider = Provider<AuthController>((ref) {
  return AuthController(
      ref.watch(firebaseAuthProvider), ref.watch(firestoreProvider), ref);
});
