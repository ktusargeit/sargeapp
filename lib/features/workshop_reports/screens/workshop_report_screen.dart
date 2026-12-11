import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/providers/auth_providers.dart';
import '../../../core/services/imgbb_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/image_utils.dart';
import '../../../core/utils/snackbar_utils.dart';
import '../../../core/widgets/safe_network_image.dart';
import '../../team/models/team_models.dart';
import '../../team/providers/team_providers.dart';
import '../models/workshop_report_model.dart';
import '../services/workshop_report_ai_pdf_service.dart';

/// Streams ONLY the current user's own workshop reports so members never see
/// each other's reports.
final myWorkshopReportsProvider =
    StreamProvider<List<WorkshopReport>>((ref) {
  final uid = ref.watch(currentAppUserProvider).valueOrNull?.uid;
  if (uid == null || uid.isEmpty) {
    return Stream.value(const []);
  }
  final firestore = ref.watch(firestoreProvider);
  return firestore
      .collection('workshop_reports')
      .where('userId', isEqualTo: uid)
      .snapshots()
      .map((snap) {
    final list = snap.docs.map(WorkshopReport.fromDoc).toList();
    list.sort((a, b) {
      final ad = a.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final bd = b.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      return bd.compareTo(ad);
    });
    return list;
  });
});

class _TeamDraft {
  final TextEditingController notesCtrl = TextEditingController();
  final List<Uint8List> photos = [];

  void dispose() {
    notesCtrl.dispose();
  }
}

class WorkshopReportScreen extends ConsumerStatefulWidget {
  const WorkshopReportScreen({super.key});

  @override
  ConsumerState<WorkshopReportScreen> createState() =>
      _WorkshopReportScreenState();
}

class _WorkshopReportScreenState extends ConsumerState<WorkshopReportScreen> {
  static const List<String> _workshops = [
    'SARGE MTA Atölyesi',
    'SARGE Yazılım Mühendisliği Atölyesi',
  ];

  String _selectedWorkshop = _workshops.first;
  DateTime _selectedDate = DateTime.now();
  TimeOfDay _entryTime = const TimeOfDay(hour: 13, minute: 0);
  TimeOfDay _exitTime = TimeOfDay.now();

  /// Selected team IDs -> per-team draft (notes + photos).
  final List<String> _selectedTeamIds = [];
  final Map<String, _TeamDraft> _drafts = {};
  bool _teamsInitialized = false;

  bool _aiRunning = false;
  bool _aiPreviewApplied = false;
  bool _submitting = false;
  bool _syncingDrive = false;
  String _statusStep = '';
  bool _initialSyncDone = false;

  @override
  void dispose() {
    for (final d in _drafts.values) {
      d.dispose();
    }
    super.dispose();
  }

  _TeamDraft _draftFor(String teamId) =>
      _drafts.putIfAbsent(teamId, () => _TeamDraft());

  String _formatTimeOfDay(TimeOfDay t) {
    final h = t.hour.toString().padLeft(2, '0');
    final m = t.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final minDate = today.subtract(const Duration(days: 3));
    final initial = _selectedDate.isBefore(minDate)
        ? minDate
        : (_selectedDate.isAfter(today) ? today : _selectedDate);

    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: minDate,
      lastDate: today,
      helpText: 'Rapor Tarihi Seç (Son 3 Gün)',
    );
    if (picked == null) return;
    setState(() => _selectedDate = picked);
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

  Future<void> _pickPhotosForTeam(String teamId) async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      backgroundColor: AppColors.surface,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined,
                  color: AppColors.sargeGold),
              title: Text('Galeriden Fotoğraf Seç',
                  style: TextStyle(color: AppColors.textPrimary)),
              onTap: () => Navigator.pop(ctx, ImageSource.gallery),
            ),
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined,
                  color: AppColors.sargeGold),
              title: Text('Kamera ile Çek',
                  style: TextStyle(color: AppColors.textPrimary)),
              onTap: () => Navigator.pop(ctx, ImageSource.camera),
            ),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;

    try {
      final draft = _draftFor(teamId);
      if (source == ImageSource.gallery) {
        final picked = await PickedImage.pickMultiple();
        for (final img in picked) {
          final bytes = await img.compressedUploadBytes();
          if (bytes.isNotEmpty) {
            draft.photos.add(bytes);
          }
        }
      } else {
        final picked = await PickedImage.pick(ImageSource.camera);
        if (picked != null) {
          final bytes = await picked.compressedUploadBytes();
          if (bytes.isNotEmpty) {
            draft.photos.add(bytes);
          }
        }
      }
      if (mounted) setState(() {});
    } catch (e) {
      if (!mounted) return;
      TopSnackBar.show(
        context: context,
        message: 'Fotoğraf eklenemedi: $e',
        isError: true,
      );
    }
  }

  Future<void> _runAiPreview(List<ClubTeam> activeTeams) async {
    final user = ref.read(currentAppUserProvider).valueOrNull;
    if (user == null) return;

    final filledTeams = _selectedTeamIds.where((id) {
      final ctrl = _drafts[id]?.notesCtrl;
      return ctrl != null && ctrl.text.trim().isNotEmpty;
    }).toList();

    if (filledTeams.isEmpty) {
      TopSnackBar.show(
        context: context,
        message: 'Önce en az bir takım için yaptığın çalışmaları yaz.',
        isError: true,
      );
      return;
    }

    setState(() {
      _aiRunning = true;
      _statusStep = 'AI metinleri düzenliyor...';
    });

    try {
      final firestore = ref.read(firestoreProvider);
      final config = await WorkshopReportAiPdfService.loadConfig(firestore);
      if (config.geminiApiKey.isEmpty) {
        if (!mounted) return;
        TopSnackBar.show(
          context: context,
          message:
              'Gemini API anahtarı tanımlı değil. Admin Paneli > Sürüm & Entegrasyon kısmından ekleyebilirsiniz.',
          isError: true,
        );
        return;
      }

      var anyApplied = false;
      String? lastError;

      for (final teamId in filledTeams) {
        final team = activeTeams.where((t) => t.id == teamId).firstOrNull;
        final teamName = team?.name ?? 'Genel';
        final draft = _draftFor(teamId);
        final res = await WorkshopReportAiPdfService.proofreadWithAi(
          rawNotes: draft.notesCtrl.text,
          userName: user.displayName,
          teamName: teamName,
          workshop: _selectedWorkshop,
          geminiApiKey: config.geminiApiKey,
        );
        if (res.aiApplied) {
          draft.notesCtrl.text = res.text;
          anyApplied = true;
        } else {
          lastError = res.error;
        }
      }

      if (!mounted) return;
      if (anyApplied) {
        setState(() => _aiPreviewApplied = true);
        TopSnackBar.show(
          context: context,
          message:
              'AI düzenlemesi uygulandı! Metni kontrol edip düzenledikten sonra Drive\'a kaydedebilirsin.',
        );
      } else {
        TopSnackBar.show(
          context: context,
          message:
              'AI düzeltme başarısız: ${lastError ?? 'Bilinmeyen hata'}',
          isError: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _aiRunning = false;
          _statusStep = '';
        });
      }
    }
  }

  Future<void> _saveToDriveAndFirestore(List<ClubTeam> activeTeams) async {
    final user = ref.read(currentAppUserProvider).valueOrNull;
    if (user == null) return;

    final filledTeams = _selectedTeamIds.where((id) {
      final ctrl = _drafts[id]?.notesCtrl;
      return ctrl != null && ctrl.text.trim().isNotEmpty;
    }).toList();

    if (filledTeams.isEmpty) {
      TopSnackBar.show(
        context: context,
        message: 'Lütfen seçili takımlar için yaptığın çalışmaları yaz.',
        isError: true,
      );
      return;
    }

    final dateKey = DateFormat('yyyy-MM-dd').format(_selectedDate);
    final dateDisplay = DateFormat('dd.MM.yyyy').format(_selectedDate);
    final entryStr = _formatTimeOfDay(_entryTime);
    final exitStr = _formatTimeOfDay(_exitTime);

    setState(() {
      _submitting = true;
      _statusStep = 'Ayarlar yükleniyor...';
    });

    try {
      final firestore = ref.read(firestoreProvider);
      final config = await WorkshopReportAiPdfService.loadConfig(firestore);

      var uploadedCount = 0;
      var savedCount = 0;
      String? lastDriveError;

      for (final teamId in filledTeams) {
        final team = activeTeams.where((t) => t.id == teamId).firstOrNull;
        final teamName = team?.name ?? 'Genel';
        final draft = _draftFor(teamId);
        final finalText = draft.notesCtrl.text.trim();

        final fileName = WorkshopReportAiPdfService.buildPdfFileName(
          userName: user.displayName,
          dateKey: dateKey,
          teamName: teamName,
        );

        if (mounted) {
          setState(() =>
              _statusStep = '$teamName için PDF hazırlanıyor...');
        }

        final pdfBytes = await WorkshopReportAiPdfService.buildReportPdf(
          userName: user.displayName,
          teamName: teamName,
          workshop: _selectedWorkshop,
          dateDisplay: dateDisplay,
          entryTime: entryStr,
          exitTime: exitStr,
          correctedNotes: finalText,
          fileName: fileName,
          photoBytes: draft.photos,
        );

        // Best-effort photo URL upload for in-app viewing
        final photoUrls = <String>[];
        for (final pBytes in draft.photos) {
          final url = await ImgbbService.uploadImage(pBytes);
          if (url != null && url.isNotEmpty) {
            photoUrls.add(url);
          }
        }

        if (mounted) {
          setState(() =>
              _statusStep = '$teamName raporu Drive\'a yükleniyor...');
        }

        final driveRes = await WorkshopReportAiPdfService.uploadPdfToDrive(
          config: config,
          teamName: teamName,
          dateKey: dateKey,
          fileName: fileName,
          pdfBytes: pdfBytes,
        );

        if (driveRes.status == 'uploaded') {
          uploadedCount++;
        } else if (driveRes.error != null) {
          lastDriveError = driveRes.error;
        }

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
          rawNotes: finalText,
          correctedNotes: finalText,
          pdfFileName: fileName,
          driveFileId: driveRes.fileId,
          driveFileUrl: driveRes.fileUrl,
          driveStatus: driveRes.status,
          driveError: driveRes.error,
          photoUrls: photoUrls,
        );

        await firestore.collection('workshop_reports').add(report.toMap());
        savedCount++;
        draft.notesCtrl.clear();
        draft.photos.clear();
      }

      if (!mounted) return;
      setState(() => _aiPreviewApplied = false);

      final msg = uploadedCount == savedCount
          ? '$savedCount takım raporu ayrı PDF olarak Drive\'a kaydedildi!'
          : '$savedCount rapor kaydedildi ($uploadedCount Drive\'a yüklendi). ${lastDriveError ?? ''}';

      TopSnackBar.showSnackBar(
        context,
        SnackBar(
          content: Text(msg),
          backgroundColor: uploadedCount == savedCount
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

  Future<void> _deleteReport(WorkshopReport report) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Raporu Sil'),
        content: Text(
          '${report.teamName} (${report.dateDisplay}) raporu hem uygulamadan hem de Google Drive\'dan silinecektir. Emin misiniz?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('İptal'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.error),
            child: const Text('Sil'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;

    try {
      final firestore = ref.read(firestoreProvider);
      if (report.driveFileId != null && report.driveFileId!.isNotEmpty) {
        final config = await WorkshopReportAiPdfService.loadConfig(firestore);
        await WorkshopReportAiPdfService.deletePdfFromDrive(
          config: config,
          fileId: report.driveFileId,
        );
      }
      await firestore.collection('workshop_reports').doc(report.id).delete();
      if (!mounted) return;
      TopSnackBar.show(context: context, message: 'Rapor silindi.');
    } catch (e) {
      if (!mounted) return;
      TopSnackBar.show(
        context: context,
        message: 'Silinemedi: $e',
        isError: true,
      );
    }
  }

  Future<void> _syncWithDrive(List<WorkshopReport> reports) async {
    final withIds = reports
        .where((r) => r.driveFileId != null && r.driveFileId!.isNotEmpty)
        .toList();
    if (withIds.isEmpty || _syncingDrive) return;

    setState(() => _syncingDrive = true);
    try {
      final firestore = ref.read(firestoreProvider);
      final config = await WorkshopReportAiPdfService.loadConfig(firestore);
      final existing = await WorkshopReportAiPdfService.checkDriveFilesExist(
        config: config,
        fileIds: withIds.map((r) => r.driveFileId!).toList(),
      );
      if (existing == null) return;

      var removed = 0;
      for (final r in withIds) {
        if (!existing.contains(r.driveFileId)) {
          await firestore.collection('workshop_reports').doc(r.id).delete();
          removed++;
        }
      }
      if (removed > 0 && mounted) {
        TopSnackBar.show(
          context: context,
          message:
              'Drive\'dan silinen $removed rapor listeden kaldırıldı.',
        );
      }
    } catch (e) {
      debugPrint('Drive sync error: $e');
    } finally {
      if (mounted) setState(() => _syncingDrive = false);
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
    final reportsAsync = ref.watch(myWorkshopReportsProvider);

    // Initialize default selected teams once
    if (!_teamsInitialized && activeTeams.isNotEmpty) {
      _teamsInitialized = true;
      final userTeams = user != null
          ? activeTeams
              .where((t) => t.memberIds.contains(user.uid))
              .map((t) => t.id)
              .toList()
          : <String>[];
      if (userTeams.isNotEmpty) {
        _selectedTeamIds.addAll(userTeams);
      } else {
        _selectedTeamIds.add(activeTeams.first.id);
      }
      for (final id in _selectedTeamIds) {
        _draftFor(id);
      }
    }

    // Trigger one-time Drive existence sync when reports load
    reportsAsync.whenData((reports) {
      if (!_initialSyncDone && reports.isNotEmpty) {
        _initialSyncDone = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _syncWithDrive(reports);
        });
      }
    });

    final selectedDateDisplay =
        DateFormat('dd.MM.yyyy EEEE', 'tr_TR').format(_selectedDate);
    final busy = _aiRunning || _submitting;

    return ListView(
      padding: const EdgeInsets.all(AppConstants.spacingMd),
      children: [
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
                      'Atölye Yoklama & Rapor',
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),

              // Tarih seçici (Bugün veya en fazla 3 gün önce)
              InkWell(
                onTap: busy ? null : _pickDate,
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: AppColors.sargeGold.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                        color: AppColors.sargeGold.withValues(alpha: 0.35)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.calendar_today,
                          size: 16, color: AppColors.sargeGold),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Tarih: $selectedDateDisplay',
                          style: const TextStyle(
                            color: AppColors.sargeGold,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Text(
                        'Değiştir (Son 3 gün)',
                        style: TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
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
                    onSelected: busy
                        ? null
                        : (_) => setState(() => _selectedWorkshop = w),
                  );
                }).toList(),
              ),
              const SizedBox(height: 14),

              // Giriş ve Çıkış Saatleri
              Row(
                children: [
                  Expanded(
                    child: InkWell(
                      onTap: busy ? null : () => _pickTime(isEntry: true),
                      child: InputDecorator(
                        decoration: InputDecoration(
                          labelText: 'Geliş Saati',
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
                      onTap: busy ? null : () => _pickTime(isEntry: false),
                      child: InputDecorator(
                        decoration: InputDecoration(
                          labelText: 'Çıkış Saati',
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

              // Çoklu Takım Seçimi
              Text(
                'Çalıştığın Takımlar (Birden fazla seçebilirsin)',
                style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: activeTeams.map((team) {
                  final selected = _selectedTeamIds.contains(team.id);
                  return FilterChip(
                    label: Text(team.name),
                    selected: selected,
                    selectedColor: AppColors.sargeGold.withValues(alpha: 0.25),
                    checkmarkColor: AppColors.sargeGold,
                    labelStyle: TextStyle(
                      color: selected
                          ? AppColors.sargeGold
                          : AppColors.textSecondary,
                      fontWeight:
                          selected ? FontWeight.w700 : FontWeight.normal,
                    ),
                    onSelected: busy
                        ? null
                        : (val) {
                            setState(() {
                              if (val) {
                                _selectedTeamIds.add(team.id);
                                _draftFor(team.id);
                              } else if (_selectedTeamIds.length > 1) {
                                _selectedTeamIds.remove(team.id);
                              }
                            });
                          },
                  );
                }).toList(),
              ),
              const SizedBox(height: 14),

              // Her seçili takım için ayrı metin kutusu & fotoğraf ekleme
              ..._selectedTeamIds.map((teamId) {
                final team =
                    activeTeams.where((t) => t.id == teamId).firstOrNull;
                final teamName = team?.name ?? 'Genel';
                final draft = _draftFor(teamId);
                return Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.surface2,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.groups_outlined,
                              size: 16, color: AppColors.sargeGold),
                          const SizedBox(width: 6),
                          Text(
                            teamName,
                            style: TextStyle(
                              color: AppColors.textPrimary,
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: draft.notesCtrl,
                        enabled: !busy,
                        maxLines: 4,
                        style: TextStyle(
                            color: AppColors.textPrimary, fontSize: 13.5),
                        decoration: InputDecoration(
                          hintText:
                              '$teamName için bugün atölyede ne yaptın?',
                          hintStyle: TextStyle(
                              color: AppColors.textSecondary, fontSize: 12),
                          filled: true,
                          fillColor: AppColors.surface,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          OutlinedButton.icon(
                            onPressed: busy
                                ? null
                                : () => _pickPhotosForTeam(teamId),
                            icon: const Icon(Icons.add_a_photo_outlined,
                                size: 16),
                            label: Text(
                              draft.photos.isEmpty
                                  ? 'Fotoğraf Ekle'
                                  : 'Fotoğraf Ekle (${draft.photos.length})',
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                        ],
                      ),
                      if (draft.photos.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        SizedBox(
                          height: 76,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            itemCount: draft.photos.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(width: 8),
                            itemBuilder: (_, idx) => Stack(
                              children: [
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(6),
                                  child: Image.memory(
                                    draft.photos[idx],
                                    width: 76,
                                    height: 76,
                                    fit: BoxFit.cover,
                                  ),
                                ),
                                Positioned(
                                  top: 2,
                                  right: 2,
                                  child: GestureDetector(
                                    onTap: busy
                                        ? null
                                        : () => setState(() =>
                                            draft.photos.removeAt(idx)),
                                    child: Container(
                                      padding: const EdgeInsets.all(2),
                                      decoration: const BoxDecoration(
                                        color: Colors.black87,
                                        shape: BoxShape.circle,
                                      ),
                                      child: const Icon(Icons.close,
                                          size: 14, color: Colors.white),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              }),

              if (_aiPreviewApplied)
                Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppColors.success.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                        color: AppColors.success.withValues(alpha: 0.4)),
                  ),
                  child: const Text(
                    'AI düzenlemesi kutulara aktarıldı. Beğenmediğin yerleri düzenleyip ardından "Drive\'a PDF Kaydet" butonuna basabilirsin.',
                    style: TextStyle(color: AppColors.success, fontSize: 12),
                  ),
                ),

              // 2 Aşamalı Butonlar: 1) AI ile Düzelt (Önizleme) 2) Drive'a Kaydet
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed:
                          busy ? null : () => _runAiPreview(activeTeams),
                      icon: _aiRunning
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: AppColors.sargeGold),
                            )
                          : const Icon(Icons.auto_fix_high, size: 18),
                      label: Text(_aiRunning ? 'Düzenleniyor...' : 'AI ile Düzelt'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.sargeGold,
                        side: const BorderSide(color: AppColors.sargeGold),
                        padding: const EdgeInsets.symmetric(vertical: 13),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: busy
                          ? null
                          : () => _saveToDriveAndFirestore(activeTeams),
                      icon: _submitting
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.black),
                            )
                          : const Icon(Icons.cloud_upload_outlined, size: 18),
                      label: Text(_submitting ? 'Kaydediliyor...' : 'Drive\'a Kaydet'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.sargeGold,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        textStyle: const TextStyle(
                            fontWeight: FontWeight.w700, fontSize: 13),
                      ),
                    ),
                  ),
                ],
              ),
              if (busy && _statusStep.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  _statusStep,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: AppColors.textSecondary, fontSize: 12),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 20),

        // Kendi Raporlarım (Üyeler birbirinin raporunu görmez)
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Kayıtlı Raporlarım',
              style: TextStyle(
                color: AppColors.textPrimary,
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
            IconButton(
              tooltip: 'Drive ile Eşitle',
              onPressed: _syncingDrive
                  ? null
                  : () {
                      final list = reportsAsync.valueOrNull;
                      if (list != null) _syncWithDrive(list);
                    },
              icon: _syncingDrive
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: AppColors.sargeGold),
                    )
                  : Icon(Icons.sync, color: AppColors.textSecondary, size: 20),
            ),
          ],
        ),
        const SizedBox(height: 8),

        reportsAsync.when(
          data: (reports) {
            if (reports.isEmpty) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  child: Text(
                    'Henüz kaydedilmiş atölye raporun yok.',
                    style: TextStyle(color: AppColors.textSecondary),
                  ),
                ),
              );
            }
            return Column(
              children: reports.map((r) => _buildReportCard(r)).toList(),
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
    final statusColor = uploaded ? AppColors.success : AppColors.sargeGold;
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
                  '${r.teamName} • ${r.dateDisplay}',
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
              IconButton(
                tooltip: 'Raporu Sil',
                onPressed: () => _deleteReport(r),
                icon: const Icon(Icons.delete_outline,
                    size: 19, color: AppColors.error),
              ),
            ],
          ),
          Text(
            '${r.entryTime} - ${r.exitTime}  •  ${r.workshop}',
            style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
          ),
          const SizedBox(height: 8),
          Text(
            r.correctedNotes,
            style: TextStyle(
                color: AppColors.textPrimary, fontSize: 13, height: 1.4),
          ),
          if (r.photoUrls.isNotEmpty) ...[
            const SizedBox(height: 8),
            SizedBox(
              height: 64,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: r.photoUrls.length,
                separatorBuilder: (_, __) => const SizedBox(width: 6),
                itemBuilder: (_, idx) => SafeNetworkImage(
                  url: r.photoUrls[idx],
                  width: 64,
                  height: 64,
                  fit: BoxFit.cover,
                  borderRadius: BorderRadius.circular(6),
                ),
              ),
            ),
          ],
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
