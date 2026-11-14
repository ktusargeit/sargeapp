import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/models/app_user.dart';
import '../../../core/providers/auth_providers.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/safe_date.dart';
import '../../../core/utils/snackbar_utils.dart';
import '../models/cleaning_models.dart';
import 'cleaning_excel_downloader_stub.dart'
    if (dart.library.html) 'cleaning_excel_downloader_web.dart'
    if (dart.library.io) 'cleaning_excel_downloader_io.dart';

class CleaningExcelRow {
  final int weekNumber;
  final String weekKey;
  final String dateRange;
  final String assignmentTypeLabel;
  final String responsibleGroupOrTitle;
  final String responsibleMembers;
  final String shoppingItems;
  final String statusText;
  final bool completed;

  const CleaningExcelRow({
    required this.weekNumber,
    required this.weekKey,
    required this.dateRange,
    required this.assignmentTypeLabel,
    required this.responsibleGroupOrTitle,
    required this.responsibleMembers,
    required this.shoppingItems,
    required this.statusText,
    required this.completed,
  });
}

class CleaningExcelService {
  CleaningExcelService._();

  /// Resolves all given [weeks] with live team/unit/user names from Firestore,
  /// builds a styled `.xlsx` OpenXML workbook, and triggers download/share.
  static Future<void> exportScheduleToExcel({
    required BuildContext context,
    required WidgetRef ref,
    required List<CleaningSchedule> weeks,
  }) async {
    if (weeks.isEmpty) {
      TopSnackBar.showSnackBar(
        context,
        const SnackBar(
          content: Text('İndirilecek planlanmış temizlik haftası bulunamadı.'),
          backgroundColor: AppColors.warning,
        ),
      );
      return;
    }

    try {
      final firestore = ref.read(firestoreProvider);

      // Preload users, teams, and units once for fast, consistent resolution.
      final results = await Future.wait([
        firestore.collection('users').get(),
        firestore.collection('teams').get(),
        firestore.collection('units').get(),
      ]);

      final usersSnap = results[0];
      final teamsSnap = results[1];
      final unitsSnap = results[2];

      final usersById = <String, AppUser>{};
      for (final d in usersSnap.docs) {
        usersById[d.id] = AppUser.fromDoc(d);
      }

      final teamsById = <String, Map<String, dynamic>>{};
      for (final d in teamsSnap.docs) {
        teamsById[d.id] = d.data();
      }

      final unitsById = <String, Map<String, dynamic>>{};
      for (final d in unitsSnap.docs) {
        unitsById[d.id] = d.data();
      }

      final sortedWeeks = List<CleaningSchedule>.from(weeks)
        ..sort((a, b) => a.weekKey.compareTo(b.weekKey));

      final rows = <CleaningExcelRow>[];
      for (var i = 0; i < sortedWeeks.length; i++) {
        final w = sortedWeeks[i];
        final type = w.effectiveAssignmentType;
        final targetIds = w.effectiveTargetIds;
        final customLabel = w.effectiveLabel;

        String groupOrTitle = customLabel ?? '';
        List<String> memberNames = [];

        if (targetIds.isEmpty) {
          if (groupOrTitle.isEmpty) groupOrTitle = 'Atanmadı';
        } else if (type == CleaningAssignmentType.team) {
          final teamData = teamsById[targetIds.first];
          final teamName = (teamData?['name'] as String?) ?? 'Takım';
          if (groupOrTitle.isEmpty) groupOrTitle = teamName;
          final mIds = (teamData?['memberIds'] as List?)
                  ?.map((e) => e.toString())
                  .where(usersById.containsKey)
                  .toSet()
                  .toList() ??
              const <String>[];
          memberNames = mIds
              .map((uid) => usersById[uid]!.displayName)
              .toList()
            ..sort();
        } else if (type == CleaningAssignmentType.unit) {
          final unitData = unitsById[targetIds.first];
          final unitName = (unitData?['name'] as String?) ?? 'Birim';
          if (groupOrTitle.isEmpty) groupOrTitle = unitName;
          final mIds = (unitData?['memberUids'] as List?)
                  ?.map((e) => e.toString())
                  .where(usersById.containsKey)
                  .toSet()
                  .toList() ??
              const <String>[];
          memberNames = mIds
              .map((uid) => usersById[uid]!.displayName)
              .toList()
            ..sort();
        } else {
          memberNames = targetIds
              .where(usersById.containsKey)
              .map((uid) => usersById[uid]!.displayName)
              .toList()
            ..sort();
          if (groupOrTitle.isEmpty) {
            groupOrTitle = memberNames.isNotEmpty
                ? memberNames.join(', ')
                : CleaningAssignmentType.label(type);
          }
        }

        final shoppingStr = w.items.isEmpty
            ? '-'
            : w.items
                .map((item) => item.done ? '✓ ${item.name}' : item.name)
                .join(', ');

        final endDay = w.weekStart.add(const Duration(days: 6));
        final dateRange =
            '${SafeDate.dayMonthYear(w.weekStart)} - ${SafeDate.dayMonthYear(endDay)}';

        final statusText = w.completed
            ? (w.completedByName != null && w.completedByName!.isNotEmpty
                ? 'Tamamlandı (${w.completedByName})'
                : 'Tamamlandı')
            : (w.allItemsDone ? 'Malzemeler Alındı' : 'Bekliyor');

        rows.add(
          CleaningExcelRow(
            weekNumber: i + 1,
            weekKey: w.weekKey,
            dateRange: dateRange,
            assignmentTypeLabel: targetIds.isEmpty
                ? '-'
                : CleaningAssignmentType.label(type),
            responsibleGroupOrTitle: groupOrTitle,
            responsibleMembers:
                memberNames.isEmpty ? '-' : memberNames.join(', '),
            shoppingItems: shoppingStr,
            statusText: statusText,
            completed: w.completed,
          ),
        );
      }

      final xlsxBytes = _buildXlsxBytes(rows);
      final todayStr = CleaningDates.keyOf(DateTime.now());
      final fileName = 'sarge_temizlik_tablosu_$todayStr.xlsx';

      await saveAndDownloadExcelBytes(xlsxBytes, fileName);

      if (context.mounted) {
        TopSnackBar.showSnackBar(
          context,
          SnackBar(
            content: Text('Excel tablosu hazırlandı ($fileName).'),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        TopSnackBar.showSnackBar(
          context,
          SnackBar(
            content: Text('Excel oluşturulamadı: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  /// Generates a valid, styled OpenXML `.xlsx` file in memory using `archive`.
  static Uint8List _buildXlsxBytes(List<CleaningExcelRow> rows) {
    final archive = Archive();

    void addXml(String path, String xmlContent) {
      final bytes = utf8.encode(xmlContent);
      archive.addFile(ArchiveFile(path, bytes.length, bytes));
    }

    addXml('[Content_Types].xml', '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
  <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
  <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
</Types>''');

    addXml('_rels/.rels', '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
</Relationships>''');

    addXml('xl/workbook.xml', '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
  <sheets>
    <sheet name="Temizlik Takvimi" sheetId="1" r:id="rId1"/>
  </sheets>
</workbook>''');

    addXml('xl/_rels/workbook.xml.rels', '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
</Relationships>''');

    // Styles:
    // s="0": Default
    // s="1": Title Banner (Bold 14pt White on Dark Navy #1E293B)
    // s="2": Table Header (Bold 11pt White on Teal/Green #0F766E, border)
    // s="3": Normal Data Row (10pt, wrapped, border)
    // s="4": Completed Data Row (10pt, light green fill #DCFCE7, border)
    addXml('xl/styles.xml', '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <fonts count="4">
    <font><sz val="10"/><name val="Calibri"/></font>
    <font><b/><sz val="13"/><color rgb="FFFFFFFF"/><name val="Calibri"/></font>
    <font><b/><sz val="11"/><color rgb="FFFFFFFF"/><name val="Calibri"/></font>
    <font><b/><sz val="10"/><color rgb="FF166534"/><name val="Calibri"/></font>
  </fonts>
  <fills count="5">
    <fill><patternFill patternType="none"/></fill>
    <fill><patternFill patternType="gray125"/></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FF1E293B"/></patternFill></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FF0F766E"/></patternFill></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FFDCFCE7"/></patternFill></fill>
  </fills>
  <borders count="2">
    <border><left/><right/><top/><bottom/><diagonal/></border>
    <border>
      <left style="thin"><color rgb="FFCBD5E1"/></left>
      <right style="thin"><color rgb="FFCBD5E1"/></right>
      <top style="thin"><color rgb="FFCBD5E1"/></top>
      <bottom style="thin"><color rgb="FFCBD5E1"/></bottom>
      <diagonal/>
    </border>
  </borders>
  <cellStyleXfs count="1">
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
  </cellStyleXfs>
  <cellXfs count="5">
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
    <xf numFmtId="0" fontId="1" fillId="2" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1">
      <alignment horizontal="center" vertical="center"/>
    </xf>
    <xf numFmtId="0" fontId="2" fillId="3" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1">
      <alignment horizontal="center" vertical="center" wrapText="1"/>
    </xf>
    <xf numFmtId="0" fontId="0" fillId="0" borderId="1" xfId="0" applyFont="1" applyBorder="1" applyAlignment="1">
      <alignment vertical="center" wrapText="1"/>
    </xf>
    <xf numFmtId="0" fontId="3" fillId="4" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1">
      <alignment vertical="center" wrapText="1"/>
    </xf>
  </cellXfs>
</styleSheet>''');

    final sb = StringBuffer();
    sb.write('''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <cols>
    <col min="1" max="1" width="11" customWidth="1"/>
    <col min="2" max="2" width="14" customWidth="1"/>
    <col min="3" max="3" width="28" customWidth="1"/>
    <col min="4" max="4" width="14" customWidth="1"/>
    <col min="5" max="5" width="26" customWidth="1"/>
    <col min="6" max="6" width="42" customWidth="1"/>
    <col min="7" max="7" width="38" customWidth="1"/>
    <col min="8" max="8" width="22" customWidth="1"/>
  </cols>
  <sheetData>''');

    // Row 1: Title row
    sb.write('<row r="1" ht="28" customHeight="1">');
    sb.write(_inlineCell('A1', 'SARGE ATÖLYE HAFTALIK TEMİZLİK VE NÖBET TABLOSU', style: 1));
    for (final col in ['B', 'C', 'D', 'E', 'F', 'G', 'H']) {
      sb.write(_inlineCell('${col}1', '', style: 1));
    }
    sb.write('</row>');

    // Row 2: Column headers
    final headers = [
      'Hafta No',
      'Hafta Kodu',
      'Tarih Aralığı',
      'Atama Türü',
      'Sorumlu Takım / Birim / Kişi',
      'Sorumlu Üyeler',
      'Alışveriş / Malzeme Listesi',
      'Durum',
    ];
    const colLetters = ['A', 'B', 'C', 'D', 'E', 'F', 'G', 'H'];
    sb.write('<row r="2" ht="24" customHeight="1">');
    for (var c = 0; c < headers.length; c++) {
      sb.write(_inlineCell('${colLetters[c]}2', headers[c], style: 2));
    }
    sb.write('</row>');

    // Data rows starting at row 3
    for (var i = 0; i < rows.length; i++) {
      final r = rows[i];
      final rowNum = i + 3;
      final style = r.completed ? 4 : 3;
      sb.write('<row r="$rowNum" ht="22" customHeight="1">');
      sb.write(_inlineCell('A$rowNum', '${r.weekNumber}. Hafta', style: style));
      sb.write(_inlineCell('B$rowNum', r.weekKey, style: style));
      sb.write(_inlineCell('C$rowNum', r.dateRange, style: style));
      sb.write(_inlineCell('D$rowNum', r.assignmentTypeLabel, style: style));
      sb.write(_inlineCell('E$rowNum', r.responsibleGroupOrTitle, style: style));
      sb.write(_inlineCell('F$rowNum', r.responsibleMembers, style: style));
      sb.write(_inlineCell('G$rowNum', r.shoppingItems, style: style));
      sb.write(_inlineCell('H$rowNum', r.statusText, style: style));
      sb.write('</row>');
    }

    sb.write('''  </sheetData>
  <mergeCells count="1">
    <mergeCell ref="A1:H1"/>
  </mergeCells>
</worksheet>''');

    addXml('xl/worksheets/sheet1.xml', sb.toString());

    final encoded = ZipEncoder().encode(archive);
    return Uint8List.fromList(encoded);
  }

  static String _inlineCell(String cellRef, String text, {int style = 0}) {
    final escaped = _escapeXml(text);
    return '<c r="$cellRef" s="$style" t="inlineStr"><is><t xml:space="preserve">$escaped</t></is></c>';
  }

  static String _escapeXml(String input) {
    return input
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }
}
