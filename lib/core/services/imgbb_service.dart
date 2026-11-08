import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:flutter_dotenv/flutter_dotenv.dart';

class ImgbbService {
  static Future<String?> uploadImage(Uint8List imageBytes, {String? fileName}) async {
    try {
      final apiKey = dotenv.env['IMGBB_API_KEY'];
      if (apiKey == null || apiKey.isEmpty) {
        throw Exception('ImgBB API key is missing.');
      }

      final uri = Uri.parse('https://api.imgbb.com/1/upload?key=$apiKey');
      
      final request = http.MultipartRequest('POST', uri);
      
      final multipartFile = http.MultipartFile.fromBytes(
        'image',
        imageBytes,
        filename: fileName ?? 'image.jpg',
      );

      request.files.add(multipartFile);

      final response = await request.send();
      final responseBody = await response.stream.bytesToString();
      
      if (response.statusCode == 200) {
        final decoded = jsonDecode(responseBody);
        final data = decoded['data'];
        final originalUrl = data?['image']?['url'] as String?;
        final displayUrl = data?['display_url'] as String?;
        final fallbackUrl = data?['url'] as String?;
        return originalUrl ?? displayUrl ?? fallbackUrl;
      } else {
        debugPrint('ImgBB upload failed: ${response.statusCode} - $responseBody');
        return null;
      }
    } catch (e) {
      debugPrint('ImgBB upload error: $e');
      return null;
    }
  }
}
