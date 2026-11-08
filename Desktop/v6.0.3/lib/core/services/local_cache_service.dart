import 'package:shared_preferences/shared_preferences.dart';

/// Manages local storage permission prompt state and offline caching preferences.
class LocalCacheService {
  static const String _kStoragePermissionAskedKey = 'storage_permission_prompt_asked';
  static const String _kStorageCacheEnabledKey = 'storage_cache_enabled';

  /// Whether the user has already responded to the storage caching prompt.
  static Future<bool> hasAskedStoragePermission() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_kStoragePermissionAskedKey) ?? false;
  }

  /// Sets whether local disk caching is approved by the user.
  static Future<void> setStoragePermission(bool approved) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kStoragePermissionAskedKey, true);
    await prefs.setBool(_kStorageCacheEnabledKey, approved);
  }

  /// Whether local disk caching is currently enabled.
  static Future<bool> isStorageCacheEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_kStorageCacheEnabledKey) ?? true;
  }
}
