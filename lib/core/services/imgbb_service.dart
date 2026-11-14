import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:flutter_dotenv/flutter_dotenv.dart';

class ImgbbService {
  static const String _fallbackApiKey = '4e90379448d42665badd00f56f013143';

  static String _resolveApiKey() {
    try {
      if (dotenv.isInitialized) {
        final key = dotenv.env['IMGBB_API_KEY']?.trim();
        if (key != null && key.isNotEmpty) return key;
      }
    } catch (_) {}
    return _fallbackApiKey;
  }

  static Future<String?> uploadImage(
    Uint8List imageBytes, {
    String? fileName,
  }) async {
    final apiKey = _resolveApiKey();
    final uri = Uri.parse('https://api.imgbb.com/1/upload?key=$apiKey');

    for (var attempt = 1; attempt <= 2; attempt++) {
      try {
        final request = http.MultipartRequest('POST', uri);
        final multipartFile = http.MultipartFile.fromBytes(
          'image',
          imageBytes,
          filename: fileName ?? 'image.jpg',
        );
        request.files.add(multipartFile);

        final response =
            await request.send().timeout(const Duration(seconds: 30));
        final responseBody = await response.stream.bytesToString();

        if (response.statusCode == 200) {
          final decoded = jsonDecode(responseBody);
          final data = decoded['data'];
          final displayUrl = data?['display_url'] as String?;
          final originalUrl = data?['image']?['url'] as String?;
          final mediumUrl = data?['medium']?['url'] as String?;
          final url = displayUrl ?? originalUrl ?? mediumUrl;
          if (url != null && url.isNotEmpty) {
            return url;
          }
        } else {
          debugPrint(
              'ImgBB upload failed (attempt $attempt): ${response.statusCode} - $responseBody');
        }
      } catch (e) {
        debugPrint('ImgBB upload error (attempt $attempt): $e');
      }
    }
    return null;
  }
}
