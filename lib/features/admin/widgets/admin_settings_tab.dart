import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/providers/app_update_provider.dart';
import '../../../core/providers/auth_providers.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/snackbar_utils.dart';
import '../../notifications/providers/notification_providers.dart';
import '../../workshop_reports/services/workshop_report_ai_pdf_service.dart';

class AdminSettingsTab extends ConsumerStatefulWidget {
  const AdminSettingsTab({super.key});

  @override
  ConsumerState<AdminSettingsTab> createState() => _AdminSettingsTabState();
}

class _AdminSettingsTabState extends ConsumerState<AdminSettingsTab> {
  final _minVersionCtrl =
      TextEditingController(text: AppConstants.appVersion);
  final _minBuildCtrl =
      TextEditingController(text: AppConstants.appBuildNumber.toString());
  final _updateMsgCtrl = TextEditingController(
    text:
        'Yeni sürüm yayında! Güncel özellikler ve iyileştirmeler için lütfen Google Play Store üzerinden güncelleme yapın.',
  );
  bool _forceUpdate = true;

  final _geminiKeyCtrl = TextEditingController();
  final _driveWebhookCtrl = TextEditingController();
  final _driveFolderCtrl = TextEditingController(
    text: WorkshopReportAiPdfService.defaultDriveFolderId,
  );

  bool _loading = true;
  bool _savingUpdate = false;
  bool _savingIntegrations = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _minVersionCtrl.dispose();
    _minBuildCtrl.dispose();
    _updateMsgCtrl.dispose();
    _geminiKeyCtrl.dispose();
    _driveWebhookCtrl.dispose();
    _driveFolderCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final db = ref.read(firestoreProvider);
      final verDoc = await db.collection('app_config').doc('version').get();
      if (verDoc.exists) {
        final d = verDoc.data() ?? {};
        if ((d['minVersion'] as String?)?.isNotEmpty == true) {
          _minVersionCtrl.text = d['minVersion'] as String;
        }
        if (d['minBuildNumber'] != null) {
          _minBuildCtrl.text = d['minBuildNumber'].toString();
        }
        if ((d['message'] as String?)?.isNotEmpty == true) {
          _updateMsgCtrl.text = d['message'] as String;
        }
        _forceUpdate = d['forceUpdate'] != false;
      }

      final intDoc =
          await db.collection('app_config').doc('integrations').get();
      if (intDoc.exists) {
        final d = intDoc.data() ?? {};
        _geminiKeyCtrl.text = (d['geminiApiKey'] as String?) ?? '';
        _driveWebhookCtrl.text = (d['driveWebhookUrl'] as String?) ?? '';
        final folder = (d['driveFolderId'] as String?) ?? '';
        if (folder.isNotEmpty) _driveFolderCtrl.text = folder;
      }
    } catch (e) {
      debugPrint('AdminSettingsTab load error: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _publishUpdateAndNotify({bool useCurrentVersion = false}) async {
    final minVer = useCurrentVersion
        ? AppConstants.appVersion
        : _minVersionCtrl.text.trim();
    final minBuild = useCurrentVersion
        ? AppConstants.appBuildNumber
        : (int.tryParse(_minBuildCtrl.text.trim()) ??
            AppConstants.appBuildNumber);
    final msg = _updateMsgCtrl.text.trim();

    if (minVer.isEmpty) {
      TopSnackBar.show(
        context: context,
        message: 'Lütfen geçerli bir minimum sürüm girin (örn. 6.0.7).',
        isError: true,
      );
      return;
    }

    final isNewerThanCurrent =
        compareSemver(AppConstants.appVersion, minVer) < 0 ||
            AppConstants.appBuildNumber < minBuild;
    if (isNewerThanCurrent && _forceUpdate) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Dikkat: Kilitlenme Riski!'),
          content: Text(
            'Girdiğiniz sürüm (v$minVer / Build $minBuild), şu an kullandığınız sürümden (v${AppConstants.appVersion} / Build ${AppConstants.appBuildNumber}) daha yüksek!\n\nBunu yayınlarsanız siz dahil bu sürümü henüz yüklememiş herkes güncelleme ekranında kilitlenir. Devam etmek istiyor musunuz?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('İptal'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(backgroundColor: AppColors.error),
              child: const Text('Yine de Yayınla'),
            ),
          ],
        ),
      );
      if (proceed != true || !mounted) return;
    }

    if (useCurrentVersion) {
      _minVersionCtrl.text = minVer;
      _minBuildCtrl.text = minBuild.toString();
    }

    setState(() => _savingUpdate = true);
    try {
      final db = ref.read(firestoreProvider);
      await db.collection('app_config').doc('version').set({
        'minVersion': minVer,
        'minBuildNumber': minBuild,
        'forceUpdate': _forceUpdate,
        'storeUrl': AppConstants.playStoreUrl,
        'message': msg.isEmpty
            ? 'Yeni sürüm yayında! Lütfen uygulamayı güncelleyin.'
            : msg,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

      final users = ref.read(allUsersProvider).valueOrNull ?? [];
      final currentUid = ref.read(currentAppUserProvider).valueOrNull?.uid;
      final recipientIds = users
          .where((u) => !u.isSuspended && u.uid != currentUid)
          .map((u) => u.uid)
          .toList();

      await ref.read(notificationServiceProvider).sendBatch(
            recipientIds: recipientIds,
            title: 'Yeni Sürüm Yayında! (v$minVer)',
            body:
                'SARGE uygulamasının yeni sürümü yayınlandı. Hemen Google Play üzerinden güncelleyin.',
            type: 'app_update',
            broadcastPush: true,
          );

      if (!mounted) return;
      TopSnackBar.show(
        context: context,
        message:
            'v$minVer zorunlu güncellemesi aktif edildi ve tüm üyelere bildirim gönderildi!',
      );
    } catch (e) {
      if (!mounted) return;
      TopSnackBar.show(
        context: context,
        message: 'Hata: $e',
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _savingUpdate = false);
    }
  }

  Future<void> _saveIntegrations() async {
    setState(() => _savingIntegrations = true);
    try {
      final db = ref.read(firestoreProvider);
      await db.collection('app_config').doc('integrations').set({
        'geminiApiKey': _geminiKeyCtrl.text.trim(),
        'driveWebhookUrl': _driveWebhookCtrl.text.trim(),
        'driveFolderId': _driveFolderCtrl.text.trim().isEmpty
            ? WorkshopReportAiPdfService.defaultDriveFolderId
            : _driveFolderCtrl.text.trim(),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

      if (!mounted) return;
      TopSnackBar.show(
        context: context,
        message: 'AI ve Google Drive ayarları kaydedildi.',
      );
    } catch (e) {
      if (!mounted) return;
      TopSnackBar.show(
        context: context,
        message: 'Kaydedilemedi: $e',
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _savingIntegrations = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(color: AppColors.sargeGold),
      );
    }

    return ListView(
      padding: const EdgeInsets.all(AppConstants.spacingMd),
      children: [
        _sectionCard(
          title: 'Zorunlu Güncelleme & Sürüm Bildirimi',
          icon: Icons.system_update_rounded,
          children: [
            Text(
              'Play Store\'a yeni sürüm çıktıktan sonra buradan minimum sürümü yükseltip tek tuşla tüm üyelere bildirim gönderebilirsiniz. Eski sürümdeki kullanıcılar uygulamaya girdiğinde güncelleme ekranıyla karşılaşır.',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _minVersionCtrl,
                    style: TextStyle(color: AppColors.textPrimary),
                    decoration: const InputDecoration(
                      labelText: 'Minimum Sürüm (Örn: 6.0.6)',
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _minBuildCtrl,
                    keyboardType: TextInputType.number,
                    style: TextStyle(color: AppColors.textPrimary),
                    decoration: const InputDecoration(
                      labelText: 'Build No (Örn: 31)',
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _updateMsgCtrl,
              maxLines: 3,
              style: TextStyle(color: AppColors.textPrimary),
              decoration: const InputDecoration(
                labelText: 'Güncelleme Ekranı Mesajı',
              ),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('Zorunlu Güncelleme Aktif',
                  style: TextStyle(color: AppColors.textPrimary, fontSize: 14)),
              value: _forceUpdate,
              activeThumbColor: AppColors.sargeGold,
              onChanged: (v) => setState(() => _forceUpdate = v),
            ),
            const SizedBox(height: 10),
            ElevatedButton.icon(
              onPressed: _savingUpdate
                  ? null
                  : () => _publishUpdateAndNotify(useCurrentVersion: true),
              icon: _savingUpdate
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.black),
                    )
                  : const Icon(Icons.verified_outlined),
              label: const Text(
                  'Mevcut Sürümü (v${AppConstants.appVersion}) Zorunlu Yap & Bildirim Gönder'),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.sargeGold,
                foregroundColor: Colors.black,
              ),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _savingUpdate
                  ? null
                  : () => _publishUpdateAndNotify(useCurrentVersion: false),
              icon: const Icon(Icons.campaign_outlined),
              label: const Text(
                  'Yukarıdaki Özel Sürümü Yayınla & Bildirim Gönder'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.sargeGold,
                side: const BorderSide(color: AppColors.sargeGold),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _sectionCard(
          title: 'AI Bot & Google Drive Rapor Ayarları',
          icon: Icons.cloud_upload_outlined,
          children: [
            Text(
              'Atölye raporlarında yazım hatalarını düzelten Gemini AI anahtarını ve PDF\'leri Drive klasörüne yükleyen Apps Script Web App URL\'sini buradan tanımlayabilirsiniz.',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _geminiKeyCtrl,
              obscureText: true,
              style: TextStyle(color: AppColors.textPrimary),
              decoration: const InputDecoration(
                labelText: 'Gemini API Key',
                hintText: 'AIza...',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _driveWebhookCtrl,
              style: TextStyle(color: AppColors.textPrimary),
              decoration: const InputDecoration(
                labelText: 'Google Drive Apps Script Webhook URL',
                hintText: 'https://script.google.com/macros/s/.../exec',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _driveFolderCtrl,
              style: TextStyle(color: AppColors.textPrimary),
              decoration: const InputDecoration(
                labelText: 'Hedef Drive Klasör ID',
              ),
            ),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              onPressed: _savingIntegrations ? null : _saveIntegrations,
              icon: _savingIntegrations
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.black),
                    )
                  : const Icon(Icons.save_outlined),
              label: const Text('Entegrasyon Ayarlarını Kaydet'),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primaryGreen,
                foregroundColor: Colors.black,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _sectionCard({
    required String title,
    required IconData icon,
    required List<Widget> children,
  }) {
    return Container(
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
              Icon(icon, color: AppColors.sargeGold, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    );
  }
}
