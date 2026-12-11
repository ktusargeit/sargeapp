import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/providers/auth_providers.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/snackbar_utils.dart';
import '../../team/providers/team_providers.dart';
import '../models/workshop_report_model.dart';
import '../services/workshop_report_ai_pdf_service.dart';

final workshopReportsProvider =
    StreamProvider<List<WorkshopReport>>((ref) {
  final firestore = ref.watch(firestoreProvider);
  return firestore
      .collection('workshop_reports')
      .orderBy('createdAt', descending: true)
      .limit(100)
      .snapshots()
      .map((snap) => snap.docs.map(WorkshopReport.fromDoc).toList());
});

class WorkshopReportScreen extends ConsumerStatefulWidget {
  const WorkshopReportScreen({super.key});

  @override
  ConsumerState<WorkshopReportScreen> createState() =>
      _WorkshopReportScreenState();
}

class _WorkshopReportScreenState extends ConsumerState<WorkshopReportScreen> {
  static const List<String> _workshops = [
    'Otopark Atölyesi',
    'Hukuk Atölyesi',
  ];

  String _selectedWorkshop = _workshops.first;
  String? _selectedTeamId;
  String? _selectedTeamName;
  TimeOfDay _entryTime = const TimeOfDay(hour: 13, minute: 0);
  TimeOfDay _exitTime = TimeOfDay.now();
  final _notesCtrl = TextEditingController();
  bool _submitting = false;
  String _statusStep = '';
  bool _onlyMine = true;

  @override
  void dispose() {
    _notesCtrl.dispose();
    super.dispose();
  }

  String _formatTimeOfDay(TimeOfDay t) {
    final h = t.hour.toString().padLeft(2, '0');
    final m = t.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  Future<void> _pickTime({required bool isEntry}) async {
    final initial = isEntry ? _entryTime : _exitTime;
    final picked = await showTimePicker(
      context: context,
      initialTime: initial,
      builder: (ctx, child) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(alwaysUse24HourFormat: true),
        child: child ?? const SizedBox.shrink(),
      ),
    );
    if (picked == null) return;
    setState(() {
      if (isEntry) {
        _entryTime = picked;
      } else {
        _exitTime = picked;
      }
    });
  }

  Future<void> _submitReport() async {
    final user = ref.read(currentAppUserProvider).valueOrNull;
    if (user == null) return;

    final rawNotes = _notesCtrl.text.trim();
    if (rawNotes.isEmpty) {
      TopSnackBar.show(
        context: context,
        message: 'Lütfen bugün atölyede yaptığınız çalışmaları kısaca yazın.',
        isError: true,
      );
      return;
    }

    final teamName = _selectedTeamName ??
        (user.teamNames.isNotEmpty ? user.teamNames.first : 'Genel');
    final teamId = _selectedTeamId ?? '';

    final now = DateTime.now();
    final dateKey = DateFormat('yyyy-MM-dd').format(now);
    final dateDisplay = DateFormat('dd.MM.yyyy').format(now);
    final entryStr = _formatTimeOfDay(_entryTime);
    final exitStr = _formatTimeOfDay(_exitTime);

    setState(() {
      _submitting = true;
      _statusStep = 'Ayarlar yükleniyor...';
    });

    try {
      final firestore = ref.read(firestoreProvider);
      final config = await WorkshopReportAiPdfService.loadConfig(firestore);

      if (mounted) {
        setState(() => _statusStep = 'AI yazım hatalarını düzeltiyor...');
      }
      final aiResult = await WorkshopReportAiPdfService.proofreadWithAi(
        rawNotes: rawNotes,
        userName: user.displayName,
        teamName: teamName,
        workshop: _selectedWorkshop,
        geminiApiKey: config.geminiApiKey,
      );

      final fileName = WorkshopReportAiPdfService.buildPdfFileName(
        userName: user.displayName,
        dateKey: dateKey,
        teamName: teamName,
      );

      if (mounted) {
        setState(() => _statusStep = 'PDF raporu hazırlanıyor...');
      }
      final pdfBytes = await WorkshopReportAiPdfService.buildReportPdf(
        userName: user.displayName,
        teamName: teamName,
        workshop: _selectedWorkshop,
        dateDisplay: dateDisplay,
        entryTime: entryStr,
        exitTime: exitStr,
        correctedNotes: aiResult.text,
        fileName: fileName,
      );

      if (mounted) {
        setState(() => _statusStep = 'Google Drive\'a yükleniyor...');
      }
      final driveRes = await WorkshopReportAiPdfService.uploadPdfToDrive(
        config: config,
        dateKey: dateKey,
        fileName: fileName,
        pdfBytes: pdfBytes,
      );

      final report = WorkshopReport(
        id: '',
        userId: user.uid,
        userName: user.displayName,
        teamId: teamId,
        teamName: teamName,
        workshop: _selectedWorkshop,
        dateKey: dateKey,
        dateDisplay: dateDisplay,
        entryTime: entryStr,
        exitTime: exitStr,
        rawNotes: rawNotes,
        correctedNotes: aiResult.text,
        pdfFileName: fileName,
        driveFileUrl: driveRes.fileUrl,
        driveStatus: driveRes.status,
        driveError: driveRes.error,
      );

      await firestore.collection('workshop_reports').add(report.toMap());

      if (!mounted) return;
      _notesCtrl.clear();

      final aiNote = aiResult.aiApplied
          ? 'AI ile düzeltildi'
          : 'AI uygulanamadı (${aiResult.error ?? 'ham metin kullanıldı'})';
      final msg = driveRes.status == 'uploaded'
          ? 'Rapor $aiNote ve Drive ($dateKey/$fileName) klasörüne yüklendi!'
          : driveRes.status == 'pending_config'
              ? 'Rapor kaydedildi ($aiNote). Drive bağlantısı ayarlandığında yüklenecek.'
              : 'Rapor kaydedildi ($aiNote) fakat Drive yüklemesi başarısız: ${driveRes.error}';

      TopSnackBar.showSnackBar(
        context,
        SnackBar(
          content: Text(msg),
          backgroundColor: driveRes.status == 'uploaded'
              ? AppColors.success
              : AppColors.sargeGold,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      TopSnackBar.show(
        context: context,
        message: 'Rapor kaydedilirken hata oluştu: $e',
        isError: true,
      );
    } finally {
      if (mounted) {
        setState(() {
          _submitting = false;
          _statusStep = '';
        });
      }
    }
  }

  Future<void> _sharePdf(WorkshopReport report) async {
    try {
      final bytes = await WorkshopReportAiPdfService.buildReportPdf(
        userName: report.userName,
        teamName: report.teamName,
        workshop: report.workshop,
        dateDisplay: report.dateDisplay,
        entryTime: report.entryTime,
        exitTime: report.exitTime,
        correctedNotes: report.correctedNotes,
        fileName: report.pdfFileName,
      );
      if (kIsWeb) {
        await Share.shareXFiles([
          XFile.fromData(bytes,
              mimeType: 'application/pdf', name: report.pdfFileName),
        ]);
      } else {
        final dir = await getTemporaryDirectory();
        final file = File('${dir.path}/${report.pdfFileName}');
        await file.writeAsBytes(bytes, flush: true);
        await Share.shareXFiles([XFile(file.path)], text: report.pdfFileName);
      }
    } catch (e) {
      if (!mounted) return;
      TopSnackBar.show(
        context: context,
        message: 'PDF oluşturulamadı: $e',
        isError: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentAppUserProvider).valueOrNull;
    final teams = ref.watch(clubTeamsProvider).valueOrNull ?? [];
    final activeTeams = teams.where((t) => !t.isArchived).toList();
    final reportsAsync = ref.watch(workshopReportsProvider);
    final isManager = user != null && (user.isAdmin || user.isUnitLead);

    // Pre-select user's first team if none chosen yet
    if (_selectedTeamName == null && activeTeams.isNotEmpty) {
      final userTeam = user != null
          ? activeTeams.where((t) => t.memberIds.contains(user.uid)).firstOrNull
          : null;
      final fallback = userTeam ?? activeTeams.first;
      _selectedTeamId = fallback.id;
      _selectedTeamName = fallback.name;
    }

    final now = DateTime.now();
    final todayDisplay = DateFormat('dd.MM.yyyy EEEE', 'tr_TR').format(now);

    return ListView(
      padding: const EdgeInsets.all(AppConstants.spacingMd),
      children: [
        // Form Card
        Container(
          padding: const EdgeInsets.all(AppConstants.spacingMd),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(AppConstants.radiusMd),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.assignment_turned_in_outlined,
                      color: AppColors.sargeGold, size: 22),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Günlük Atölye Yoklama & Rapor',
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: AppColors.sargeGold.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.calendar_today,
                        size: 14, color: AppColors.sargeGold),
                    const SizedBox(width: 6),
                    Text(
                      'Tarih: $todayDisplay',
                      style: const TextStyle(
                        color: AppColors.sargeGold,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // Atölye Seçimi
              Text(
                'Hangi Atölyeye Geldin?',
                style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                children: _workshops.map((w) {
                  final selected = _selectedWorkshop == w;
                  return ChoiceChip(
                    label: Text(w),
                    selected: selected,
                    selectedColor: AppColors.sargeGold.withValues(alpha: 0.25),
                    labelStyle: TextStyle(
                      color: selected
                          ? AppColors.sargeGold
                          : AppColors.textSecondary,
                      fontWeight:
                          selected ? FontWeight.w700 : FontWeight.normal,
                    ),
                    onSelected: _submitting
                        ? null
                        : (_) => setState(() => _selectedWorkshop = w),
                  );
                }).toList(),
              ),
              const SizedBox(height: 14),

              // Takım Seçimi
              Text(
                'Takım',
                style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              if (activeTeams.isNotEmpty)
                DropdownButtonFormField<String>(
                  initialValue: activeTeams
                          .any((t) => t.id == _selectedTeamId)
                      ? _selectedTeamId
                      : activeTeams.first.id,
                  dropdownColor: AppColors.surface2,
                  style: TextStyle(color: AppColors.textPrimary, fontSize: 14),
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: AppColors.surface2,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: AppColors.border),
                    ),
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  ),
                  items: activeTeams
                      .map((t) => DropdownMenuItem(
                            value: t.id,
                            child: Text(t.name),
                          ))
                      .toList(),
                  onChanged: _submitting
                      ? null
                      : (val) {
                          if (val == null) return;
                          final found =
                              activeTeams.where((t) => t.id == val).firstOrNull;
                          setState(() {
                            _selectedTeamId = val;
                            _selectedTeamName = found?.name ?? 'Genel';
                          });
                        },
                )
              else
                Text(
                  'Takım: ${_selectedTeamName ?? 'Genel'}',
                  style: TextStyle(color: AppColors.textPrimary),
                ),
              const SizedBox(height: 14),

              // Giriş ve Çıkış Saatleri
              Row(
                children: [
                  Expanded(
                    child: InkWell(
                      onTap: _submitting
                          ? null
                          : () => _pickTime(isEntry: true),
                      child: InputDecorator(
                        decoration: InputDecoration(
                          labelText: 'Kulübe Geliş Saati',
                          labelStyle: TextStyle(
                              color: AppColors.textSecondary, fontSize: 12),
                          filled: true,
                          fillColor: AppColors.surface2,
                          prefixIcon: const Icon(Icons.login,
                              size: 18, color: AppColors.primaryGreen),
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8)),
                        ),
                        child: Text(
                          _formatTimeOfDay(_entryTime),
                          style: TextStyle(
                              color: AppColors.textPrimary,
                              fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: InkWell(
                      onTap: _submitting
                          ? null
                          : () => _pickTime(isEntry: false),
                      child: InputDecorator(
                        decoration: InputDecoration(
                          labelText: 'Kulüpten Çıkış Saati',
                          labelStyle: TextStyle(
                              color: AppColors.textSecondary, fontSize: 12),
                          filled: true,
                          fillColor: AppColors.surface2,
                          prefixIcon: const Icon(Icons.logout,
                              size: 18, color: AppColors.teamOrange),
                          border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8)),
                        ),
                        child: Text(
                          _formatTimeOfDay(_exitTime),
                          style: TextStyle(
                              color: AppColors.textPrimary,
                              fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),

              // Ne yaptın?
              TextField(
                controller: _notesCtrl,
                enabled: !_submitting,
                maxLines: 5,
                style: TextStyle(color: AppColors.textPrimary, fontSize: 14),
                decoration: InputDecoration(
                  labelText: 'Bugün Atölyede Ne Yaptın?',
                  hintText:
                      'Örn: Mekanik şase kesimi yapıldı, motor bağlantıları test edildi...',
                  hintStyle:
                      TextStyle(color: AppColors.textSecondary, fontSize: 12),
                  alignLabelWithHint: true,
                  filled: true,
                  fillColor: AppColors.surface2,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
              const SizedBox(height: 14),

              ElevatedButton.icon(
                onPressed: _submitting ? null : _submitReport,
                icon: _submitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.black),
                      )
                    : const Icon(Icons.auto_fix_high),
                label: Text(_submitting
                    ? _statusStep
                    : 'AI ile Düzelt & Drive\'a PDF Kaydet'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.sargeGold,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  textStyle: const TextStyle(
                      fontWeight: FontWeight.w700, fontSize: 14),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),

        // Geçmiş Raporlar Başlığı
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Kayıtlı Raporlar',
              style: TextStyle(
                color: AppColors.textPrimary,
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (isManager)
              FilterChip(
                label: Text(_onlyMine ? 'Sadece Benim' : 'Tüm Üyeler'),
                selected: !_onlyMine,
                onSelected: (v) => setState(() => _onlyMine = !v),
              ),
          ],
        ),
        const SizedBox(height: 8),

        reportsAsync.when(
          data: (reports) {
            final filtered = (!isManager || _onlyMine) && user != null
                ? reports.where((r) => r.userId == user.uid).toList()
                : reports;
            if (filtered.isEmpty) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  child: Text(
                    'Henüz kaydedilmiş atölye raporu yok.',
                    style: TextStyle(color: AppColors.textSecondary),
                  ),
                ),
              );
            }
            return Column(
              children: filtered.map((r) => _buildReportCard(r)).toList(),
            );
          },
          loading: () => const Center(
            child: Padding(
              padding: EdgeInsets.all(20),
              child: CircularProgressIndicator(color: AppColors.sargeGold),
            ),
          ),
          error: (e, _) => Text('Raporlar yüklenemedi: $e',
              style: const TextStyle(color: AppColors.error)),
        ),
      ],
    );
  }

  Widget _buildReportCard(WorkshopReport r) {
    final uploaded = r.driveStatus == 'uploaded';
    final statusColor =
        uploaded ? AppColors.success : AppColors.sargeGold;
    final statusText = uploaded
        ? 'Drive\'a Yüklendi'
        : r.driveStatus == 'pending_config'
            ? 'Yerel Kayıt (Drive Bekliyor)'
            : 'Drive Hatası';

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppConstants.radiusMd),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${r.userName} • ${r.teamName}',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                  ),
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  statusText,
                  style: TextStyle(
                    color: statusColor,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '${r.dateDisplay}  •  ${r.entryTime} - ${r.exitTime}  •  ${r.workshop}',
            style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
          ),
          const SizedBox(height: 8),
          Text(
            r.correctedNotes,
            style: TextStyle(
                color: AppColors.textPrimary, fontSize: 13, height: 1.4),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Text(
                  r.pdfFileName,
                  style: TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 11,
                      fontStyle: FontStyle.italic),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (r.driveFileUrl != null && r.driveFileUrl!.isNotEmpty)
                TextButton.icon(
                  onPressed: () => launchUrl(Uri.parse(r.driveFileUrl!),
                      mode: LaunchMode.externalApplication),
                  icon: const Icon(Icons.open_in_new, size: 16),
                  label: const Text('Drive'),
                ),
              TextButton.icon(
                onPressed: () => _sharePdf(r),
                icon: const Icon(Icons.picture_as_pdf_outlined, size: 16),
                label: const Text('PDF'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
