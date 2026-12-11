import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../constants/app_constants.dart';
import 'auth_providers.dart';

/// Remote minimum-version configuration stored at Firestore `app_config/version`.
class AppUpdateInfo {
  final String minVersion;
  final int? minBuildNumber;
  final String storeUrl;
  final String message;
  final bool forceUpdate;

  const AppUpdateInfo({
    required this.minVersion,
    this.minBuildNumber,
    this.storeUrl = AppConstants.playStoreUrl,
    this.message =
        'Yeni güvenlik ve performans güncellemeleri yayınlandı. Uygulamayı kullanmaya devam etmek için lütfen son sürüme güncelleyin.',
    this.forceUpdate = true,
  });

  factory AppUpdateInfo.fromMap(Map<String, dynamic> data) {
    final rawStoreUrl = (data['storeUrl'] as String?)?.trim();
    final rawMessage = (data['message'] as String?)?.trim();
    return AppUpdateInfo(
      minVersion: (data['minVersion'] as String?)?.trim() ?? '',
      minBuildNumber: (data['minBuildNumber'] as num?)?.toInt(),
      storeUrl: (rawStoreUrl != null && rawStoreUrl.isNotEmpty)
          ? rawStoreUrl
          : AppConstants.playStoreUrl,
      message: (rawMessage != null && rawMessage.isNotEmpty)
          ? rawMessage
          : 'Yeni güvenlik ve performans güncellemeleri yayınlandı. Uygulamayı kullanmaya devam etmek için lütfen son sürüme güncelleyin.',
      forceUpdate: data['forceUpdate'] != false,
    );
  }
}

/// Compares two semantic version strings (e.g. `6.0.4` vs `6.0.5`).
/// Returns `< 0` when [current] is older than [minimum], `0` when equal,
/// and `> 0` when [current] is newer.
int compareSemver(String current, String minimum) {
  List<int> parse(String v) {
    final clean = v.trim().replaceFirst(RegExp(r'^[vV]'), '').split('+').first;
    return clean
        .split('.')
        .map((part) => int.tryParse(part.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
        .toList();
  }

  final a = parse(current);
  final b = parse(minimum);
  final len = a.length > b.length ? a.length : b.length;
  for (var i = 0; i < len; i++) {
    final av = i < a.length ? a[i] : 0;
    final bv = i < b.length ? b[i] : 0;
    if (av != bv) return av.compareTo(bv);
  }
  return 0;
}

/// Returns `true` when this native app build is older than the required
/// minimum version configured in Firestore `app_config/version`.
///
/// Web always serves the latest deployed bundle, so the Play Store update gate
/// applies only to mobile/native builds (`!kIsWeb`).
bool needsForceUpdate(AppUpdateInfo info) {
  if (kIsWeb || !info.forceUpdate) return false;
  if (info.minVersion.isNotEmpty &&
      compareSemver(AppConstants.appVersion, info.minVersion) < 0) {
    return true;
  }
  if (info.minBuildNumber != null &&
      AppConstants.appBuildNumber < info.minBuildNumber!) {
    return true;
  }
  return false;
}

/// Live stream of Firestore `app_config/version`.
///
/// Degrades gracefully to `null` if the document does not exist or cannot be
/// read, so normal users are never locked out by a missing config document.
final appUpdateInfoProvider = StreamProvider<AppUpdateInfo?>((ref) {
  final firestore = ref.watch(firestoreProvider);
  return firestore
      .collection('app_config')
      .doc('version')
      .snapshots()
      .map((doc) {
    if (!doc.exists) return null;
    final data = doc.data();
    if (data == null) return null;
    return AppUpdateInfo.fromMap(data);
  }).handleError((_) {});
});

final isForceUpdateRequiredProvider = Provider<bool>((ref) {
  final info = ref.watch(appUpdateInfoProvider).valueOrNull;
  if (info == null) return false;
  return needsForceUpdate(info);
});
