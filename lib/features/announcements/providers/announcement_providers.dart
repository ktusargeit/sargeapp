import 'dart:io';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:sarge_depo_app/core/services/imgbb_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/providers/auth_providers.dart';
import '../../../core/utils/image_utils.dart';
import '../../notifications/providers/notification_providers.dart';
import '../models/announcement_models.dart';

/// Stream of all announcements, newest first.
final announcementsProvider = StreamProvider<List<Announcement>>((ref) {
  final firestore = ref.watch(firestoreProvider);
  return firestore
      .collection('announcements')
      .orderBy('createdAt', descending: true)
      .snapshots()
      .map((snap) => snap.docs.map((d) => Announcement.fromDoc(d)).toList());
});

class AnnouncementRepository {
  final FirebaseFirestore _firestore;
  final NotificationService _notifService;

  AnnouncementRepository(this._firestore, this._notifService);

  Future<String> addAnnouncement({
    required String title,
    required String description,
    String? imageUrl,
    DateTime? eventDate,
    required String createdBy,
    String createdByName = '',
    bool notifyAll = false,
    String targetType = 'club',
    List<String> targetTeamIds = const [],
  }) async {
    final docRef = await _firestore.collection('announcements').add({
      'title': title.trim(),
      'description': description.trim(),
      'imageUrl': imageUrl,
      'eventDate': eventDate != null ? Timestamp.fromDate(eventDate) : null,
      'createdAt': Timestamp.fromDate(DateTime.now()),
      'createdBy': createdBy,
      'createdByName': createdByName,
      'notifyAll': notifyAll,
      'targetType': targetType,
      'targetTeamIds': targetTeamIds,
    });

    // Send notifications immediately in a single OneSignal batch/broadcast
    Future(() async {
      try {
        if (targetType == 'club') {
          final usersSnap = await _firestore.collection('users').get();
          await _notifService.sendBatch(
            recipientIds: usersSnap.docs.map((d) => d.id),
            title: 'Yeni Duyuru: $title',
            body: description.isNotEmpty
                ? description
                : 'Yeni bir kulüp duyurusu yayınlandı.',
            type: 'announcement',
            relatedId: docRef.id,
            senderUid: createdBy,
            senderName: createdByName,
            broadcastPush: true,
          );
        } else {
          // Send to selected team members in a single batch
          final notifiedUids = <String>{};
          for (final teamId in targetTeamIds) {
            final teamDoc =
                await _firestore.collection('teams').doc(teamId).get();
            final memberIds = (teamDoc.data()?['memberIds'] as List?)
                    ?.map((e) => e.toString())
                    .toList() ??
                [];
            notifiedUids.addAll(memberIds);
          }
          await _notifService.sendBatch(
            recipientIds: notifiedUids,
            title: 'Yeni Duyuru: $title',
            body: description.isNotEmpty
                ? description
                : 'Takımınıza yeni bir duyuru yayınlandı.',
            type: 'announcement',
            relatedId: docRef.id,
            senderUid: createdBy,
            senderName: createdByName,
          );
        }
      } catch (e) {
        debugPrint('Announcement notify failed: $e');
      }
    });

    return docRef.id;
  }

  Future<void> updateAnnouncement(
    String id, {
    String? title,
    String? description,
    String? imageUrl,
    DateTime? eventDate,
    bool? notifyAll,
  }) async {
    final updates = <String, dynamic>{};
    if (title != null) updates['title'] = title.trim();
    if (description != null) updates['description'] = description.trim();
    if (imageUrl != null) updates['imageUrl'] = imageUrl;
    if (eventDate != null) updates['eventDate'] = Timestamp.fromDate(eventDate);
    if (notifyAll != null) updates['notifyAll'] = notifyAll;
    if (updates.isNotEmpty) {
      await _firestore.collection('announcements').doc(id).update(updates);
    }
  }

  Future<void> deleteAnnouncement(String id) async {
    await _firestore.collection('announcements').doc(id).delete();
    await _notifService.deleteNotificationsForRelatedId(id);
  }

  Future<String> uploadImage(String announcementId,
      {File? file, Uint8List? bytes}) async {
    // Client-side compression before upload (max-1280px JPEG ~75% quality).
    if (bytes != null) {
      final PickedImage img = PickedImage(bytes: bytes);
      bytes = await img.compressedUploadBytes();
    } else if (file != null) {
      final PickedImage img = PickedImage(dartFile: file);
      bytes = await img.compressedUploadBytes();
    }

    // ── DEBUG: User identity ──
    final uid = FirebaseAuth.instance.currentUser?.uid;
    debugPrint('═══ [DEBUG uploadImage] ═══');
    debugPrint('[DEBUG] currentUser.uid: $uid');

    // ── Upload with try/catch ──
    try {
      if (bytes == null || bytes.isEmpty) {
        throw Exception('No image data provided');
      }
      debugPrint(
          '[DEBUG] Uploading compressed bytes (${bytes.length} bytes)');
      
      final url = await ImgbbService.uploadImage(bytes, fileName: '$announcementId.jpg');
      if (url == null) {
        throw Exception('ImgBB image upload failed');
      }
      debugPrint('[DEBUG] Download URL: $url');
      debugPrint('═══ [DEBUG uploadImage] END ═══');
      return url;
    } catch (e, st) {
      debugPrint('[DEBUG] ⛔ UPLOAD FAILED: $e');
      debugPrint('[DEBUG] Stack trace: $st');
      debugPrint('═══ [DEBUG uploadImage] END (ERROR) ═══');
      rethrow;
    }
  }
}

final announcementRepositoryProvider = Provider<AnnouncementRepository>((ref) {
  return AnnouncementRepository(
    ref.watch(firestoreProvider),
    ref.watch(notificationServiceProvider),
  );
});
