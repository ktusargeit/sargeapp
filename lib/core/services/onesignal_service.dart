import 'dart:convert';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:onesignal_flutter/onesignal_flutter.dart';

class OneSignalService {
  OneSignalService._();

  static const String appId = 'd7844790-4cdb-4ee3-9572-ac3a0c78ffd0';
  static const String restApiKey =
      'os_v2_app_26cepecm3nhohflsvq5ay6h72ams6f765f5eefur7kxqiecxtoovaupeobm4ppvuqoei66awet4ztkunbqykubhr37lldcvix2gzvwq';

  static void Function(String? type, String? relatedId)? onNotificationTap;

  /// Initializes OneSignal and registers auth-state listener to bind user UIDs.
  static Future<void> init({
    void Function(String? type, String? relatedId)? onNotificationOpened,
  }) async {
    if (kIsWeb) return;

    onNotificationTap = onNotificationOpened;

    try {
      OneSignal.Debug.setLogLevel(OSLogLevel.none);
      OneSignal.initialize(appId);
      await OneSignal.Notifications.requestPermission(true);

      OneSignal.Notifications.addClickListener((event) {
        final data = event.notification.additionalData;
        if (data != null && onNotificationTap != null) {
          final type = data['type'] as String?;
          final relatedId = data['relatedId'] as String?;
          onNotificationTap!(type, relatedId);
        }
      });

      // Bind OneSignal user ID to Firebase Auth UID
      FirebaseAuth.instance.authStateChanges().listen((user) {
        if (user != null) {
          OneSignal.login(user.uid);
          debugPrint('[OneSignal] Logged in as: ${user.uid}');
        } else {
          OneSignal.logout();
          debugPrint('[OneSignal] Logged out');
        }
      });
    } catch (e, st) {
      debugPrint('[OneSignal] Init error: $e\n$st');
    }
  }

  /// Sends a push notification to specific users by their Firebase UIDs.
  static Future<void> sendPush({
    required List<String> recipientUids,
    required String title,
    required String body,
    String? type,
    String? relatedId,
  }) async {
    final validUids = recipientUids.where((u) => u.isNotEmpty).toList();
    if (validUids.isEmpty) return;

    try {
      final url = Uri.parse('https://api.onesignal.com/notifications');
      final res = await http.post(
        url,
        headers: {
          'Content-Type': 'application/json; charset=utf-8',
          'Authorization': 'Key $restApiKey',
        },
        body: jsonEncode({
          'app_id': appId,
          'target_channel': 'push',
          'include_aliases': {
            'external_id': validUids,
          },
          'headings': {'en': title, 'tr': title},
          'contents': {'en': body, 'tr': body},
          'data': {
            if (type != null) 'type': type,
            if (relatedId != null) 'relatedId': relatedId,
          },
        }),
      );
      debugPrint('[OneSignal] sendPush status: ${res.statusCode}');
    } catch (e) {
      debugPrint('[OneSignal] sendPush error: $e');
    }
  }

  /// Sends a broadcast push notification to ALL subscribed users (e.g. for general announcements).
  static Future<void> sendBroadcastPush({
    required String title,
    required String body,
    String? type,
    String? relatedId,
  }) async {
    try {
      final url = Uri.parse('https://api.onesignal.com/notifications');
      final res = await http.post(
        url,
        headers: {
          'Content-Type': 'application/json; charset=utf-8',
          'Authorization': 'Key $restApiKey',
        },
        body: jsonEncode({
          'app_id': appId,
          'target_channel': 'push',
          'included_segments': ['Total Subscriptions'],
          'headings': {'en': title, 'tr': title},
          'contents': {'en': body, 'tr': body},
          'data': {
            if (type != null) 'type': type,
            if (relatedId != null) 'relatedId': relatedId,
          },
        }),
      );
      debugPrint('[OneSignal] sendBroadcastPush status: ${res.statusCode}');
    } catch (e) {
      debugPrint('[OneSignal] sendBroadcastPush error: $e');
    }
  }
}
