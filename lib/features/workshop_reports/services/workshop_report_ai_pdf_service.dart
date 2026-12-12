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

  /// Offline rule-based Turkish spelling, common typo, fuzzy correction,
  /// capitalization, and punctuation corrector.
  static ({String text, bool aiApplied, String? error}) proofreadLocally(
      String rawNotes) {
    var text = rawNotes.trim();
    if (text.isEmpty) {
      return (text: '', aiApplied: false, error: null);
    }

    const replacements = <String, String>{
      'atolye': 'atölye',
      'atolyede': 'atölyede',
      'atolyeye': 'atölyeye',
      'atolyeden': 'atölyeden',
      'calisma': 'çalışma',
      'calismalar': 'çalışmalar',
      'calismalari': 'çalışmaları',
      'calistim': 'çalıştım',
      'calistik': 'çalıştık',
      'calisiyor': 'çalışıyor',
      'calismiyor': 'çalışmıyor',
      'surum': 'sürüm',
      'surumu': 'sürümü',
      'surume': 'sürüme',
      'guncelleme': 'güncelleme',
      'guncellendi': 'güncellendi',
      'guncelledik': 'güncelledik',
      'guncelledim': 'güncelledim',
      'fotograf': 'fotoğraf',
      'fotograflar': 'fotoğraflar',
      'fotografi': 'fotoğrafı',
      'goruntu': 'görüntü',
      'goruntuler': 'görüntüler',
      'goruldu': 'görüldü',
      'yapildi': 'yapıldı',
      'yapilmis': 'yapılmış',
      'yapicam': 'yapacağım',
      'yapcak': 'yapacak',
      'yaptim': 'yaptım',
      'yaptik': 'yaptık',
      'olcak': 'olacak',
      'olucak': 'olacak',
      'edicek': 'edecek',
      'gelicek': 'gelecek',
      'gidicek': 'gidecek',
      'cozuldu': 'çözüldü',
      'cozduk': 'çözdük',
      'cozdum': 'çözdüm',
      'cozum': 'çözüm',
      'sase': 'şase',
      'sasesi': 'şasesi',
      'baglanti': 'bağlantı',
      'baglantisi': 'bağlantısı',
      'baglantilar': 'bağlantılar',
      'baglantilari': 'bağlantıları',
      'baglandi': 'bağlandı',
      'olcum': 'ölçüm',
      'olcumler': 'ölçümler',
      'olcumu': 'ölçümü',
      'olctum': 'ölçtüm',
      'olctuk': 'ölçtük',
      'uretim': 'üretim',
      'uretimi': 'üretimi',
      'urettik': 'ürettik',
      'uretimde': 'üretimde',
      'tasarim': 'tasarım',
      'tasarimi': 'tasarımı',
      'tasarlandi': 'tasarlandı',
      'duzenleme': 'düzenleme',
      'duzenlendi': 'düzenlendi',
      'duzenledik': 'düzenledik',
      'duzeltildi': 'düzeltildi',
      'duzelttik': 'düzelttik',
      'duzelttim': 'düzelttim',
      'duzeltme': 'düzeltme',
      'hazirlandi': 'hazırlandı',
      'hazirladim': 'hazırladım',
      'hazirladik': 'hazırladık',
      'yazilim': 'yazılım',
      'yazilimi': 'yazılımı',
      'muhendislik': 'mühendislik',
      'muhendisligi': 'mühendisliği',
      'elektronik': 'elektronik',
      'mekanik': 'mekanik',
      'ciktim': 'çıktım',
      'ciktik': 'çıktık',
      'cikis': 'çıkış',
      'giris': 'giriş',
      'kulube': 'kulübe',
      'kulupte': 'kulüpte',
      'kulupten': 'kulüpten',
      'kulup': 'kulüp',
      'bugun': 'bugün',
      'yarin': 'yarın',
      'dun': 'dün',
      'fln': 'falan',
      'bisey': 'bir şey',
      'bişey': 'bir şey',
      'hersey': 'her şey',
      'oyuzden': 'o yüzden',
      'birkac': 'birkaç',
      'hicbir': 'hiçbir',
      'yalniz': 'yalnız',
      'yanlis': 'yanlış',
      'dogru': 'doğru',
      'cok': 'çok',
      'guzel': 'güzel',
      'kotu': 'kötü',
      'buyuk': 'büyük',
      'kucuk': 'küçük',
      'hizli': 'hızlı',
      'yavas': 'yavaş',
      'yuksek': 'yüksek',
      'dusuk': 'düşük',
      'agir': 'ağır',
      'gec': 'geç',
      'simdi': 'şimdi',
      'once': 'önce',
      'ayrica': 'ayrıca',
      'cunku': 'çünkü',
      'degil': 'değil',
      'icin': 'için',
      'degistirildi': 'değiştirildi',
      'degistirdim': 'değiştirdim',
      'degistirdik': 'değiştirdik',
      'parca': 'parça',
      'parcalar': 'parçalar',
      'parcasi': 'parçası',
      'guc': 'güç',
      'sarj': 'şarj',
      'ucus': 'uçuş',
      'ucak': 'uçak',
      'iha': 'İHA',
      'sarge': 'SARGE',
      'ktu': 'KTÜ',
      'aldim': 'aldım',
      'aldik': 'aldık',
      'alindi': 'alındı',
      'verdim': 'verdim',
      'verdik': 'verdik',
      'verildi': 'verildi',
      'baktim': 'baktım',
      'baktik': 'baktık',
      'bakildi': 'bakıldı',
      'gittim': 'gittim',
      'gittik': 'gittik',
      'kestim': 'kestim',
      'kestik': 'kestik',
      'kesildi': 'kesildi',
      'cizdim': 'çizdim',
      'cizdik': 'çizdik',
      'cizildi': 'çizildi',
      'yazdim': 'yazdım',
      'yazdik': 'yazdık',
      'yazildi': 'yazıldı',
      'taktim': 'taktım',
      'taktik': 'taktık',
      'takildi': 'takıldı',
      'soktum': 'söktüm',
      'soktuk': 'söktük',
      'sokuldu': 'söküldü',
      'ayarladim': 'ayarladım',
      'ayarladik': 'ayarladık',
      'ayarlandi': 'ayarlandı',
      'tamamladim': 'tamamladım',
      'tamamladik': 'tamamladık',
      'tamamlandi': 'tamamlandı',
      'basladim': 'başladım',
      'basladik': 'başladık',
      'baslandi': 'başlandı',
      'bitirdim': 'bitirdim',
      'bitirdik': 'bitirdik',
      'bitirildi': 'bitirildi',
      'kullandik': 'kullandık',
      'kullandim': 'kullandım',
      'kullanildi': 'kullanıldı',
      'ekledik': 'ekledik',
      'ekledim': 'ekledim',
      'eklendi': 'eklendi',
      'cikardik': 'çıkardık',
      'cikarildi': 'çıkarıldı',
      'denedik': 'denedik',
      'denedim': 'denedim',
      'denendi': 'denendi',
      'olusturuldu': 'oluşturuldu',
      'olusturduk': 'oluşturduk',
      'basarili': 'başarılı',
      'basarisiz': 'başarısız',
      'onemli': 'önemli',
      'ozellik': 'özellik',
      'ozellikler': 'özellikler',
      'gelistirildi': 'geliştirildi',
      'gelistirdik': 'geliştirdik',
      'gelistirme': 'geliştirme',
      'arastirma': 'araştırma',
      'yuklendi': 'yüklendi',
      'yukledik': 'yükledik',
      'indirildi': 'indirildi',
      'gonderildi': 'gönderildi',
      'gonderdik': 'gönderdik',
      'acildi': 'açıldı',
      'kapandi': 'kapandı',
      'secildi': 'seçildi',
      'isaretlendi': 'işaretlendi',
      'kontrolu': 'kontrolü',
      'montaji': 'montajı',
      'lehimlendi': 'lehimlendi',
      'lehimleme': 'lehimleme',
      'denemesi': 'denemesi',
      'toplanti': 'toplantı',
      'toplantisi': 'toplantısı',
      'gorev': 'görev',
      'gorevler': 'görevler',
      'takim': 'takım',
      'takimi': 'takımı',
      'takimlar': 'takımlar',
      'gun': 'gün',
      'aksam': 'akşam',
      'oglen': 'öğlen',
      'odev': 'ödev',
    };

    final validWords = replacements.values.map(_trLower).toSet();

    final lines = text.split(RegExp(r'\r?\n'));
    final fixedLines = <String>[];

    for (var line in lines) {
      var l = line.trim();
      if (l.isEmpty) continue;

      l = l.replaceAll(RegExp(r'\s+'), ' ');

      l = l.replaceAllMapped(
        RegExp(r'([A-Za-zçÇğĞıİöÖşŞüÜ]+)'),
        (m) {
          final word = m.group(1)!;
          final lower = _trLower(word);
          var fixed = replacements[lower];

          // Fuzzy fallback (edit distance 1) for misspelled words >= 5 chars
          if (fixed == null &&
              lower.length >= 5 &&
              !validWords.contains(lower)) {
            fixed = _findClosestWord(lower, validWords);
          }

          if (fixed == null) return word;
          if (word == _trUpper(word) && word.length > 1) {
            return _trUpper(fixed);
          }
          if (word[0] == _trUpper(word[0]) &&
              word[0] != _trLower(word[0])) {
            return _trUpper(fixed[0]) + fixed.substring(1);
          }
          return fixed;
        },
      );

      l = l.replaceAll(RegExp(r'\s+([,\.!?:;])'), r'$1');
      l = l.replaceAllMapped(
        RegExp(r'([,\.!?:;])([A-Za-zçÇğĞıİöÖşŞüÜ0-9])'),
        (m) => '${m.group(1)} ${m.group(2)}',
      );

      l = _capitalizeTurkishSentences(l);

      if (!RegExp(r'[\.!?…]$').hasMatch(l)) {
        l = '$l.';
      }
      fixedLines.add(l);
    }

    return (text: fixedLines.join('\n'), aiApplied: true, error: null);
  }

  static String? _findClosestWord(String target, Set<String> dictionary) {
    for (final candidate in dictionary) {
      if ((candidate.length - target.length).abs() > 1) continue;
      if (_isEditDistanceOne(target, candidate)) {
        return candidate;
      }
    }
    return null;
  }

  static bool _isEditDistanceOne(String a, String b) {
    final la = a.length;
    final lb = b.length;
    if ((la - lb).abs() > 1) return false;
    var i = 0;
    var j = 0;
    var diffs = 0;
    while (i < la && j < lb) {
      if (a[i] != b[j]) {
        diffs++;
        if (diffs > 1) return false;
        if (la > lb) {
          i++;
        } else if (lb > la) {
          j++;
        } else {
          i++;
          j++;
        }
      } else {
        i++;
        j++;
      }
    }
    if (i < la || j < lb) diffs++;
    return diffs == 1;
  }

  static String _trLower(String s) =>
      s.replaceAll('İ', 'i').replaceAll('I', 'ı').toLowerCase();

  static String _trUpper(String s) =>
      s.replaceAll('i', 'İ').replaceAll('ı', 'I').toUpperCase();

  static String _capitalizeTurkishSentences(String input) {
    if (input.isEmpty) return input;
    final buf = StringBuffer();
    var capitalizeNext = true;
    for (var i = 0; i < input.length; i++) {
      final ch = input[i];
      if (capitalizeNext && RegExp(r'[A-Za-zçÇğĞıİöÖşŞüÜ]').hasMatch(ch)) {
        buf.write(_trUpper(ch));
        capitalizeNext = false;
      } else {
        buf.write(ch);
        if (ch == '.' || ch == '!' || ch == '?') {
          capitalizeNext = true;
        } else if (ch != ' ' && ch != '\t') {
          capitalizeNext = false;
        }
      }
    }
    return buf.toString();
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

