import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:http/http.dart' as http;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

class WorkshopIntegrationsConfig {
  final String geminiApiKey;
  final String driveWebhookUrl;
  final String driveFolderId;

  const WorkshopIntegrationsConfig({
    this.geminiApiKey = '',
    this.driveWebhookUrl = '',
    this.driveFolderId = WorkshopReportAiPdfService.defaultDriveFolderId,
  });
}

class DriveUploadResult {
  final String status; // 'uploaded' | 'pending_config' | 'error'
  final String? fileId;
  final String? fileUrl;
  final String? error;

  const DriveUploadResult({
    required this.status,
    this.fileId,
    this.fileUrl,
    this.error,
  });
}

class WorkshopReportAiPdfService {
  static const String defaultDriveFolderId =
      '1i0gcyqq2w4kgad0X1VzQekrCFm0VsX18';

  static String _readEnv(String key) {
    try {
      return dotenv.env[key]?.trim() ?? '';
    } catch (_) {
      return '';
    }
  }

  /// Loads AI & Google Drive integration settings from Firestore
  /// `app_config/integrations` (server-first) with fallback to `.env`.
  static Future<WorkshopIntegrationsConfig> loadConfig(
      FirebaseFirestore firestore) async {
    var geminiKey = _readEnv('GEMINI_API_KEY');
    var driveUrl = _readEnv('DRIVE_WEBHOOK_URL');
    var folderId = defaultDriveFolderId;

    try {
      DocumentSnapshot<Map<String, dynamic>> doc;
      try {
        doc = await firestore
            .collection('app_config')
            .doc('integrations')
            .get(const GetOptions(source: Source.server));
      } catch (_) {
        doc = await firestore
            .collection('app_config')
            .doc('integrations')
            .get();
      }
      if (doc.exists) {
        final data = doc.data() ?? {};
        final remoteGemini = (data['geminiApiKey'] as String?)?.trim() ?? '';
        final remoteDrive = (data['driveWebhookUrl'] as String?)?.trim() ?? '';
        final remoteFolder = (data['driveFolderId'] as String?)?.trim() ?? '';
        if (remoteGemini.isNotEmpty) geminiKey = remoteGemini;
        if (remoteDrive.isNotEmpty) driveUrl = remoteDrive;
        if (remoteFolder.isNotEmpty) folderId = remoteFolder;
      }
    } catch (e) {
      debugPrint('WorkshopIntegrationsConfig load error: $e');
    }

    return WorkshopIntegrationsConfig(
      geminiApiKey: geminiKey,
      driveWebhookUrl: driveUrl,
      driveFolderId: folderId,
    );
  }

  /// Fixes Turkish spelling, punctuation, and grammar using Gemini AI.
  /// Supports both `AQ.` and `AIza` keys via `x-goog-api-key` header.
  static Future<({String text, bool aiApplied, String? error})> proofreadWithAi({
    required String rawNotes,
    required String userName,
    required String teamName,
    required String workshop,
    required String geminiApiKey,
  }) async {
    final trimmed = rawNotes.trim();
    if (trimmed.isEmpty) {
      return (text: trimmed, aiApplied: false, error: null);
    }
    if (geminiApiKey.isEmpty) {
      return (
        text: trimmed,
        aiApplied: false,
        error: 'Gemini API anahtarı tanımlı değil.'
      );
    }

    final prompt = '''
Sen SARGE (Savunma ve Araştırma Geliştirme Kulübü) atölye rapor asistanısın.
Aşağıdaki üyenin gün sonunda yazdığı atölye çalışma notunu incele:
- Türkçe yazım, imla, noktalama ve anlatım hatalarını düzelt.
- Teknik terimleri (ör. PCB, CAD, SolidWorks, lehim, şase, İHA, roket, STM32 vb.) ve yapılan işin anlamını kesinlikle bozma, yeni bilgi uydurma.
- Kısa, net, kurumsal ve okunaklı bir rapor metni oluştur.
- Sadece düzeltilmiş rapor metnini döndür; başlık veya ekstra açıklama ekleme.

Üye: $userName
Takım: $teamName
Atölye: $workshop
Ham Not:
$trimmed
''';

    const preferredModels = [
      'gemini-flash-latest',
      'gemini-2.5-flash',
      'gemini-2.5-flash-lite',
      'gemini-2.0-flash',
    ];
    String? lastError;

    Future<({String text, bool aiApplied, String? error})?> tryModel(
        String modelPath) async {
      final cleanPath =
          modelPath.startsWith('models/') ? modelPath : 'models/$modelPath';
      final uri = Uri.parse(
        'https://generativelanguage.googleapis.com/v1beta/$cleanPath:generateContent',
      );
      final res = await http
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              'x-goog-api-key': geminiApiKey,
            },
            body: jsonEncode({
              'contents': [
                {
                  'role': 'user',
                  'parts': [
                    {'text': prompt}
                  ]
                }
              ],
              'generationConfig': {
                'temperature': 0.2,
                'maxOutputTokens': 1024,
              }
            }),
          )
          .timeout(const Duration(seconds: 20));

      if (res.statusCode == 200) {
        final decoded = jsonDecode(res.body) as Map<String, dynamic>;
        final candidates = decoded['candidates'] as List<dynamic>?;
        if (candidates != null && candidates.isNotEmpty) {
          final content =
              (candidates.first as Map<String, dynamic>)['content']
                  as Map<String, dynamic>?;
          final parts = content?['parts'] as List<dynamic>?;
          if (parts != null && parts.isNotEmpty) {
            final aiText =
                ((parts.first as Map<String, dynamic>)['text'] as String?)
                    ?.trim();
            if (aiText != null && aiText.isNotEmpty) {
              return (text: aiText, aiApplied: true, error: null);
            }
          }
        }
        lastError = '$cleanPath boş yanıt döndürdü.';
        return null;
      }

      lastError = '$cleanPath HTTP ${res.statusCode}';
      debugPrint('Gemini AI ($cleanPath) HTTP ${res.statusCode}: ${res.body}');
      if (res.statusCode == 401 || res.statusCode == 403) {
        // Vertex AI Express Mode fallback (supports `AQ.` keys issued via Vertex AI)
    for (final model in const ['gemini-2.5-flash', 'gemini-2.0-flash']) {
      try {
        final uri = Uri.parse(
          'https://aiplatform.googleapis.com/v1/publishers/google/models/$model:generateContent?key=$geminiApiKey',
        );
        final res = await http
            .post(
              uri,
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'contents': [
                  {
                    'role': 'user',
                    'parts': [
                      {'text': prompt}
                    ]
                  }
                ],
                'generationConfig': {
                  'temperature': 0.2,
                  'maxOutputTokens': 1024,
                }
              }),
            )
            .timeout(const Duration(seconds: 20));
        if (res.statusCode == 200) {
          final decoded = jsonDecode(res.body) as Map<String, dynamic>;
          final candidates = decoded['candidates'] as List<dynamic>?;
          if (candidates != null && candidates.isNotEmpty) {
            final content =
                (candidates.first as Map<String, dynamic>)['content']
                    as Map<String, dynamic>?;
            final parts = content?['parts'] as List<dynamic>?;
            if (parts != null && parts.isNotEmpty) {
              final aiText =
                  ((parts.first as Map<String, dynamic>)['text'] as String?)
                      ?.trim();
              if (aiText != null && aiText.isNotEmpty) {
                return (text: aiText, aiApplied: true, error: null);
              }
            }
          }
        } else {
          lastError = 'Vertex $model HTTP ${res.statusCode}';
          debugPrint('Vertex Express ($model) HTTP ${res.statusCode}: ${res.body}');
        }
      } catch (e) {
        lastError = e.toString();
        debugPrint('Vertex Express ($model) error: $e');
      }
    }

    return (text: trimmed, aiApplied: false, error: lastError);
      }
      return null;
    }

    for (final model in preferredModels) {
      try {
        final result = await tryModel(model);
        if (result != null) return result;
      } catch (e) {
        lastError = e.toString();
        debugPrint('Gemini AI ($model) proofread error: $e');
      }
    }

    // Dynamic fallback: query available models for this API key and pick the
    // first active Flash/Gemini model supporting generateContent.
    try {
      final listRes = await http.get(
        Uri.parse('https://generativelanguage.googleapis.com/v1beta/models'),
        headers: {'x-goog-api-key': geminiApiKey},
      ).timeout(const Duration(seconds: 15));

      if (listRes.statusCode == 200) {
        final decoded = jsonDecode(listRes.body) as Map<String, dynamic>;
        final modelsList = decoded['models'] as List<dynamic>? ?? [];
        final candidates = <String>[];
        for (final m in modelsList) {
          if (m is! Map<String, dynamic>) continue;
          final name = m['name'] as String? ?? '';
          final methods = m['supportedGenerationMethods'] as List<dynamic>? ?? [];
          if (name.contains('gemini') && methods.contains('generateContent')) {
            if (name.contains('flash')) {
              candidates.insert(0, name);
            } else {
              candidates.add(name);
            }
          }
        }
        for (final dynamicModel in candidates.take(4)) {
          final result = await tryModel(dynamicModel);
          if (result != null) return result;
        }
      } else {
        lastError = 'Modeller listelenemedi: HTTP ${listRes.statusCode}';
      }
    } catch (e) {
      lastError = e.toString();
      debugPrint('Gemini models list error: $e');
    }

    // Vertex AI Express Mode fallback (supports `AQ.` keys issued via Vertex AI)
    for (final model in const ['gemini-2.5-flash', 'gemini-2.0-flash']) {
      try {
        final uri = Uri.parse(
          'https://aiplatform.googleapis.com/v1/publishers/google/models/$model:generateContent?key=$geminiApiKey',
        );
        final res = await http
            .post(
              uri,
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'contents': [
                  {
                    'role': 'user',
                    'parts': [
                      {'text': prompt}
                    ]
                  }
                ],
                'generationConfig': {
                  'temperature': 0.2,
                  'maxOutputTokens': 1024,
                }
              }),
            )
            .timeout(const Duration(seconds: 20));
        if (res.statusCode == 200) {
          final decoded = jsonDecode(res.body) as Map<String, dynamic>;
          final candidates = decoded['candidates'] as List<dynamic>?;
          if (candidates != null && candidates.isNotEmpty) {
            final content =
                (candidates.first as Map<String, dynamic>)['content']
                    as Map<String, dynamic>?;
            final parts = content?['parts'] as List<dynamic>?;
            if (parts != null && parts.isNotEmpty) {
              final aiText =
                  ((parts.first as Map<String, dynamic>)['text'] as String?)
                      ?.trim();
              if (aiText != null && aiText.isNotEmpty) {
                return (text: aiText, aiApplied: true, error: null);
              }
            }
          }
        } else {
          lastError = 'Vertex $model HTTP ${res.statusCode}';
          debugPrint('Vertex Express ($model) HTTP ${res.statusCode}: ${res.body}');
        }
      } catch (e) {
        lastError = e.toString();
        debugPrint('Vertex Express ($model) error: $e');
      }
    }

    return (text: trimmed, aiApplied: false, error: lastError);
  }

  /// Normalizes a string into a safe ASCII filename segment.
  static String _slugify(String input) {
    const trMap = {
      'ç': 'c',
      'Ç': 'c',
      'ğ': 'g',
      'Ğ': 'g',
      'ı': 'i',
      'İ': 'i',
      'I': 'i',
      'ö': 'o',
      'Ö': 'o',
      'ş': 's',
      'Ş': 's',
      'ü': 'u',
      'Ü': 'u',
    };
    final buf = StringBuffer();
    for (final rune in input.trim().runes) {
      final ch = String.fromCharCode(rune);
      buf.write(trMap[ch] ?? ch.toLowerCase());
    }
    return buf
        .toString()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
  }

  /// Generates filename in the format: `{isim}_{tarih}_{takim}_rapor.pdf`.
  static String buildPdfFileName({
    required String userName,
    required String dateKey,
    required String teamName,
  }) {
    final nameSlug = _slugify(userName);
    final teamSlug = _slugify(teamName);
    final safeName = nameSlug.isEmpty ? 'uye' : nameSlug;
    final safeTeam = teamSlug.isEmpty ? 'genel' : teamSlug;
    return '${safeName}_${dateKey}_${safeTeam}_rapor.pdf';
  }

  /// Builds a clean, simple white-background PDF report with the SARGE logo
  /// in the top-left corner and optional attached photos.
  static Future<Uint8List> buildReportPdf({
    required String userName,
    required String teamName,
    required String workshop,
    required String dateDisplay,
    required String entryTime,
    required String exitTime,
    required String correctedNotes,
    required String fileName,
    List<Uint8List> photoBytes = const [],
  }) async {
    final regularData = await rootBundle.load('assets/fonts/arial.ttf');
    final boldData = await rootBundle.load('assets/fonts/arialbd.ttf');
    final fontRegular = pw.Font.ttf(regularData);
    final fontBold = pw.Font.ttf(boldData);

    pw.MemoryImage? logoImage;
    try {
      final logoData =
          await rootBundle.load('assets/images/sarge_report_logo.jpg');
      logoImage = pw.MemoryImage(logoData.buffer.asUint8List());
    } catch (e) {
      debugPrint('Report logo load error: $e');
    }

    final embeddedPhotos = <pw.MemoryImage>[];
    for (final bytes in photoBytes) {
      try {
        if (bytes.isNotEmpty) {
          embeddedPhotos.add(pw.MemoryImage(bytes));
        }
      } catch (_) {}
    }

    final doc = pw.Document(
      theme: pw.ThemeData.withFont(
        base: fontRegular,
        bold: fontBold,
      ),
    );

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(36),
        build: (context) => [
          // Simple Header: SARGE logo on top-left, title & date next to it
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.center,
            children: [
              if (logoImage != null) ...[
                pw.ClipRRect(
                  horizontalRadius: 6,
                  verticalRadius: 6,
                  child: pw.Image(logoImage, width: 52, height: 52),
                ),
                pw.SizedBox(width: 14),
              ],
              pw.Expanded(
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      'SARGE KULÜBÜ',
                      style: pw.TextStyle(
                        font: fontBold,
                        fontSize: 16,
                        color: PdfColors.black,
                      ),
                    ),
                    pw.SizedBox(height: 2),
                    pw.Text(
                      'Günlük Atölye Çalışma Raporu',
                      style: pw.TextStyle(
                        font: fontRegular,
                        fontSize: 11,
                        color: PdfColors.grey700,
                      ),
                    ),
                  ],
                ),
              ),
              pw.Text(
                dateDisplay,
                style: pw.TextStyle(
                  font: fontBold,
                  fontSize: 11,
                  color: PdfColors.grey800,
                ),
              ),
            ],
          ),
          pw.SizedBox(height: 12),
          pw.Divider(color: PdfColors.grey400, thickness: 0.8),
          pw.SizedBox(height: 14),

          // Simple metadata table
          pw.Table(
            border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.6),
            columnWidths: {
              0: const pw.FlexColumnWidth(2),
              1: const pw.FlexColumnWidth(4),
            },
            children: [
              _tableRow('Üye', userName, fontBold, fontRegular),
              _tableRow('Takım', teamName, fontBold, fontRegular),
              _tableRow('Atölye', workshop, fontBold, fontRegular),
              _tableRow('Tarih', dateDisplay, fontBold, fontRegular),
              _tableRow(
                  'Saat', '$entryTime - $exitTime', fontBold, fontRegular),
            ],
          ),
          pw.SizedBox(height: 18),

          // Work notes
          pw.Text(
            'Yapılan Çalışmalar',
            style: pw.TextStyle(
              font: fontBold,
              fontSize: 12,
              color: PdfColors.black,
            ),
          ),
          pw.SizedBox(height: 6),
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.all(12),
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: PdfColors.grey300, width: 0.6),
              borderRadius: pw.BorderRadius.circular(4),
            ),
            child: pw.Text(
              correctedNotes,
              style: pw.TextStyle(
                font: fontRegular,
                fontSize: 10.5,
                lineSpacing: 3.5,
                color: PdfColors.black,
              ),
            ),
          ),

          // Optional Photos
          if (embeddedPhotos.isNotEmpty) ...[
            pw.SizedBox(height: 18),
            pw.Text(
              'Eklenen Fotoğraflar',
              style: pw.TextStyle(
                font: fontBold,
                fontSize: 12,
                color: PdfColors.black,
              ),
            ),
            pw.SizedBox(height: 8),
            pw.Wrap(
              spacing: 10,
              runSpacing: 10,
              children: embeddedPhotos
                  .map(
                    (img) => pw.Container(
                      width: 240,
                      height: 180,
                      decoration: pw.BoxDecoration(
                        border: pw.Border.all(
                            color: PdfColors.grey300, width: 0.6),
                        borderRadius: pw.BorderRadius.circular(4),
                      ),
                      child: pw.ClipRRect(
                        horizontalRadius: 4,
                        verticalRadius: 4,
                        child: pw.Image(img, fit: pw.BoxFit.contain),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ],

          pw.SizedBox(height: 20),
          pw.Divider(color: PdfColors.grey300, thickness: 0.5),
          pw.SizedBox(height: 4),
          pw.Text(
            fileName,
            style: pw.TextStyle(
              font: fontRegular,
              fontSize: 8.5,
              color: PdfColors.grey600,
            ),
          ),
        ],
      ),
    );

    return doc.save();
  }

  static pw.TableRow _tableRow(
    String label,
    String value,
    pw.Font bold,
    pw.Font regular,
  ) {
    return pw.TableRow(
      children: [
        pw.Container(
          color: PdfColors.grey100,
          padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          child: pw.Text(
            label,
            style: pw.TextStyle(font: bold, fontSize: 10),
          ),
        ),
        pw.Padding(
          padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          child: pw.Text(
            value,
            style: pw.TextStyle(font: regular, fontSize: 10),
          ),
        ),
      ],
    );
  }

  static Future<http.Response> _postAppsScript(
      String webhookUrl, Map<String, dynamic> body) async {
    final uri = Uri.parse(webhookUrl);
    var res = await http
        .post(
          uri,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 30));

    if (res.statusCode == 302 || res.statusCode == 301) {
      final redirectUrl = res.headers['location'];
      if (redirectUrl != null && redirectUrl.isNotEmpty) {
        res = await http
            .get(Uri.parse(redirectUrl))
            .timeout(const Duration(seconds: 20));
      }
    }
    return res;
  }

  /// Uploads the generated PDF to Google Drive inside `{parentFolderId}/{teamName}/{fileName}`.
  static Future<DriveUploadResult> uploadPdfToDrive({
    required WorkshopIntegrationsConfig config,
    required String teamName,
    required String dateKey,
    required String fileName,
    required Uint8List pdfBytes,
  }) async {
    if (config.driveWebhookUrl.isEmpty) {
      return const DriveUploadResult(
        status: 'pending_config',
        error: 'Google Drive yükleme bağlantısı (Apps Script) henüz tanımlanmadı.',
      );
    }

    try {
      final res = await _postAppsScript(config.driveWebhookUrl, {
        'action': 'upload',
        'parentFolderId': config.driveFolderId,
        'teamFolder': teamName,
        'dateFolder': dateKey,
        'fileName': fileName,
        'pdfBase64': base64Encode(pdfBytes),
      });

      if (res.statusCode >= 200 && res.statusCode < 300) {
        try {
          final decoded = jsonDecode(res.body) as Map<String, dynamic>;
          if (decoded['ok'] == true || decoded['success'] == true) {
            return DriveUploadResult(
              status: 'uploaded',
              fileId: decoded['fileId'] as String?,
              fileUrl: decoded['fileUrl'] as String?,
            );
          }
          return DriveUploadResult(
            status: 'error',
            error: decoded['error']?.toString() ?? 'Drive yükleme hatası',
          );
        } catch (_) {
          return const DriveUploadResult(status: 'uploaded');
        }
      }

      return DriveUploadResult(
        status: 'error',
        error: 'Drive sunucusu HTTP ${res.statusCode} döndürdü.',
      );
    } catch (e) {
      return DriveUploadResult(
        status: 'error',
        error: 'Drive bağlantısı başarısız: $e',
      );
    }
  }

  /// Moves a Drive file to trash (best-effort) when deleting a report from the app.
  static Future<void> deletePdfFromDrive({
    required WorkshopIntegrationsConfig config,
    required String? fileId,
  }) async {
    if (config.driveWebhookUrl.isEmpty ||
        fileId == null ||
        fileId.isEmpty) {
      return;
    }
    try {
      await _postAppsScript(config.driveWebhookUrl, {
        'action': 'delete',
        'fileId': fileId,
      });
    } catch (e) {
      debugPrint('Drive delete error: $e');
    }
  }

  /// Checks which [fileIds] still exist (and are not trashed) in Google Drive.
  /// Returns `null` if webhook is not configured or request fails.
  static Future<Set<String>?> checkDriveFilesExist({
    required WorkshopIntegrationsConfig config,
    required List<String> fileIds,
  }) async {
    if (config.driveWebhookUrl.isEmpty || fileIds.isEmpty) return null;
    try {
      final res = await _postAppsScript(config.driveWebhookUrl, {
        'action': 'check',
        'fileIds': fileIds,
      });
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final decoded = jsonDecode(res.body) as Map<String, dynamic>;
        if (decoded['ok'] == true && decoded['existingIds'] is List) {
          return (decoded['existingIds'] as List)
              .whereType<String>()
              .toSet();
        }
      }
    } catch (e) {
      debugPrint('Drive check error: $e');
    }
    return null;
  }
}
