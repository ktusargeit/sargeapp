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
  final String? fileUrl;
  final String? error;

  const DriveUploadResult({
    required this.status,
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
  /// `app_config/integrations` with fallback to `.env`.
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
  /// Falls back to the original text if API key is missing or request fails.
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

    const models = ['gemini-2.5-flash', 'gemini-2.0-flash', 'gemini-1.5-flash'];
    String? lastError;

    for (final model in models) {
      try {
        final uri = Uri.parse(
          'https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent',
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
          lastError = '$model boş yanıt döndürdü.';
        } else {
          lastError = '$model HTTP ${res.statusCode}';
          debugPrint('Gemini AI ($model) HTTP ${res.statusCode}: ${res.body}');
          // If auth error (401/403), no need to retry other models.
          if (res.statusCode == 401 || res.statusCode == 403) {
            break;
          }
        }
      } catch (e) {
        lastError = e.toString();
        debugPrint('Gemini AI ($model) proofread error: $e');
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

  /// Builds a clean Turkish-supported PDF document for the workshop report.
  static Future<Uint8List> buildReportPdf({
    required String userName,
    required String teamName,
    required String workshop,
    required String dateDisplay,
    required String entryTime,
    required String exitTime,
    required String correctedNotes,
    required String fileName,
  }) async {
    final regularData = await rootBundle.load('assets/fonts/arial.ttf');
    final boldData = await rootBundle.load('assets/fonts/arialbd.ttf');
    final fontRegular = pw.Font.ttf(regularData);
    final fontBold = pw.Font.ttf(boldData);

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
          pw.Container(
            padding: const pw.EdgeInsets.all(16),
            decoration: pw.BoxDecoration(
              color: PdfColor.fromHex('#141A24'),
              borderRadius: pw.BorderRadius.circular(8),
            ),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              crossAxisAlignment: pw.CrossAxisAlignment.center,
              children: [
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      'SARGE KULÜBÜ',
                      style: pw.TextStyle(
                        font: fontBold,
                        fontSize: 18,
                        color: PdfColor.fromHex('#F5A623'),
                      ),
                    ),
                    pw.SizedBox(height: 4),
                    pw.Text(
                      'Günlük Atölye Katılım ve Çalışma Raporu',
                      style: pw.TextStyle(
                        font: fontRegular,
                        fontSize: 12,
                        color: PdfColors.white,
                      ),
                    ),
                  ],
                ),
                pw.Text(
                  dateDisplay,
                  style: pw.TextStyle(
                    font: fontBold,
                    fontSize: 13,
                    color: PdfColors.white,
                  ),
                ),
              ],
            ),
          ),
          pw.SizedBox(height: 20),
          pw.Table(
            border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.8),
            columnWidths: {
              0: const pw.FlexColumnWidth(2),
              1: const pw.FlexColumnWidth(4),
            },
            children: [
              _tableRow('Üye Adı', userName, fontBold, fontRegular),
              _tableRow('Takım', teamName, fontBold, fontRegular),
              _tableRow('Atölye', workshop, fontBold, fontRegular),
              _tableRow('Tarih', dateDisplay, fontBold, fontRegular),
              _tableRow('Kulübe Geliş Saati', entryTime, fontBold, fontRegular),
              _tableRow('Kulüpten Çıkış Saati', exitTime, fontBold, fontRegular),
            ],
          ),
          pw.SizedBox(height: 22),
          pw.Text(
            'YAPILAN ÇALIŞMALAR',
            style: pw.TextStyle(
              font: fontBold,
              fontSize: 12,
              color: PdfColor.fromHex('#141A24'),
            ),
          ),
          pw.SizedBox(height: 8),
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.all(14),
            decoration: pw.BoxDecoration(
              color: PdfColors.grey100,
              borderRadius: pw.BorderRadius.circular(6),
              border: pw.Border.all(color: PdfColors.grey300),
            ),
            child: pw.Text(
              correctedNotes,
              style: pw.TextStyle(
                font: fontRegular,
                fontSize: 11,
                lineSpacing: 4,
                color: PdfColors.black,
              ),
            ),
          ),
          pw.SizedBox(height: 24),
          pw.Divider(color: PdfColors.grey300),
          pw.SizedBox(height: 6),
          pw.Text(
            'Dosya: $fileName  •  SARGE Mobil Uygulaması tarafından oluşturuldu.',
            style: pw.TextStyle(
              font: fontRegular,
              fontSize: 9,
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
          padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: pw.Text(
            label,
            style: pw.TextStyle(font: bold, fontSize: 10),
          ),
        ),
        pw.Padding(
          padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: pw.Text(
            value,
            style: pw.TextStyle(font: regular, fontSize: 10),
          ),
        ),
      ],
    );
  }

  /// Uploads the generated PDF to Google Drive via the configured Apps Script
  /// Web App URL, placing it inside `{parentFolderId}/{dateKey}/{fileName}`.
  static Future<DriveUploadResult> uploadPdfToDrive({
    required WorkshopIntegrationsConfig config,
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
      final payload = jsonEncode({
        'parentFolderId': config.driveFolderId,
        'dateFolder': dateKey,
        'fileName': fileName,
        'pdfBase64': base64Encode(pdfBytes),
      });

      final uri = Uri.parse(config.driveWebhookUrl);
      var res = await http
          .post(
            uri,
            headers: {'Content-Type': 'application/json'},
            body: payload,
          )
          .timeout(const Duration(seconds: 30));

      // Google Apps Script Web Apps respond with 302 redirect to script.googleusercontent.com
      if (res.statusCode == 302 || res.statusCode == 301) {
        final redirectUrl = res.headers['location'];
        if (redirectUrl != null && redirectUrl.isNotEmpty) {
          res = await http
              .get(Uri.parse(redirectUrl))
              .timeout(const Duration(seconds: 20));
        }
      }

      if (res.statusCode >= 200 && res.statusCode < 300) {
        try {
          final decoded = jsonDecode(res.body) as Map<String, dynamic>;
          if (decoded['ok'] == true || decoded['success'] == true) {
            return DriveUploadResult(
              status: 'uploaded',
              fileUrl: decoded['fileUrl'] as String?,
            );
          }
          return DriveUploadResult(
            status: 'error',
            error: decoded['error']?.toString() ?? 'Drive yükleme hatası',
          );
        } catch (_) {
          // If response was non-JSON 200 OK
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
}
