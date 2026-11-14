import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/providers/auth_providers.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/image_utils.dart';
import '../../../core/utils/safe_date.dart';
import '../../../core/utils/snackbar_utils.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/platform_image.dart';
import '../../../core/widgets/safe_network_image.dart';
import '../../notifications/providers/notification_providers.dart';
import '../../team/models/team_models.dart';
import '../../team/providers/team_providers.dart';
import '../widgets/report_detail_panel.dart';
import '../widgets/report_list.dart';

/// Atölye Arıza & Tehlike Bildirim Ekranı ("Arıza Bildir").
///
/// Üyelerin atölyedeki tehlikeli priz, patlak lamba, arızalı cihaz vb. durumları
/// fotoğraflayıp bildirmesini ve hem yönetimin hem de tüm üyelerin anında haberdar
/// olmasını sağlar.
class WorkshopFaultScreen extends ConsumerStatefulWidget {
  final String? initialFaultId;
  const WorkshopFaultScreen({super.key, this.initialFaultId});

  @override
  ConsumerState<WorkshopFaultScreen> createState() =>
      _WorkshopFaultScreenState();
}

class _WorkshopFaultScreenState extends ConsumerState<WorkshopFaultScreen>
    with SingleTickerProviderStateMixin {
  final _titleCtrl = TextEditingController();
  final _locationCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  PickedImage? _pickedImage;
  bool _sending = false;
  late TabController _tabCtrl;

  // 'fault_danger' (Tehlikeli / Acil) | 'fault_normal' (Normal Arıza)
  String _faultType = 'fault_danger';
  String _statusFilter = 'active'; // 'all' | 'active' | 'danger' | 'done'

  @override
  void initState() {
    super.initState();
    final targetId = widget.initialFaultId;
    _tabCtrl = TabController(
      length: 2,
      vsync: this,
      initialIndex: (targetId != null && targetId.isNotEmpty) ? 1 : 0,
    );
    if (targetId != null && targetId.isNotEmpty) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _openFaultDetail(targetId));
    }
  }

  void _openFaultDetail(String id) {
    if (!mounted) return;
    final isAdmin = ref.read(isAdminProvider);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => ReportDetailView(reportId: id, isAdmin: isAdmin),
    );
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _locationCtrl.dispose();
    _descCtrl.dispose();
    _tabCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickImage(ImageSource source) async {
    final img = await PickedImage.pick(source, context: context);
    if (img != null && mounted) {
      setState(() => _pickedImage = img);
    }
  }

  Future<void> _submit() async {
    final title = _titleCtrl.text.trim();
    final location = _locationCtrl.text.trim();
    final desc = _descCtrl.text.trim();

    if (title.isEmpty) {
      TopSnackBar.showSnackBar(
        context,
        const SnackBar(
          content: Text('Lütfen arıza başlığını girin (örn: Tehlikeli priz).'),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }

    setState(() => _sending = true);
    try {
      final repo = ref.read(teamRepositoryProvider);
      final firestore = ref.read(firestoreProvider);
      final authUser = ref.read(authStateProvider).valueOrNull;
      final appUser = ref.read(currentAppUserProvider).valueOrNull;
      final senderUid = authUser?.uid ?? '';
      final senderName =
          appUser?.displayName ?? authUser?.displayName ?? 'Üye';

      String? imageUrl;
      if (_pickedImage != null) {
        final tempId = 'fault_${DateTime.now().millisecondsSinceEpoch}';
        final compressed = await _pickedImage!.compressedUploadBytes();
        imageUrl = await repo.uploadReportImage(
          tempId,
          file: _pickedImage!.dartFile,
          bytes: compressed,
        );
      }

      final isDanger = _faultType == 'fault_danger';
      final reportId = await repo.submitReport(
        title: title,
        message: desc,
        location: location.isEmpty ? null : location,
        submittedBy: senderUid,
        submittedByName: senderName,
        imageUrl: imageUrl,
        type: _faultType,
      );

      // Broadcast notification to ALL club members & management immediately
      // so everyone is aware of the workshop hazard/fault right away.
      final notifTitle = isDanger
          ? '⚠️ TEHLİKELİ ARIZA: $title'
          : '🔧 Atölye Arıza Bildirimi: $title';
      final locPrefix = location.isNotEmpty ? '[$location] ' : '';
      final notifBody = desc.isNotEmpty
          ? '$locPrefix$senderName: $desc'
          : '$locPrefix$senderName tarafından atölyede arıza bildirildi.';

      Future(() async {
        try {
          final usersSnap = await firestore.collection('users').get();
          await ref.read(notificationServiceProvider).sendBatch(
                recipientIds: usersSnap.docs.map((d) => d.id),
                title: notifTitle,
                body: notifBody,
                type: 'workshop_fault',
                relatedId: reportId,
                senderUid: senderUid,
                senderName: senderName,
                broadcastPush: true,
              );
        } catch (e) {
          debugPrint('Workshop fault broadcast notify failed: $e');
        }
      });

      if (mounted) {
        TopSnackBar.showSnackBar(
          context,
          SnackBar(
            content: Text(
              isDanger
                  ? 'Tehlikeli arıza bildirildi! Tüm üyelere ve yönetime uyarı gönderildi.'
                  : 'Arıza bildiriminiz kaydedildi ve paylaşıldı.',
            ),
            backgroundColor: AppColors.success,
          ),
        );
        _titleCtrl.clear();
        _locationCtrl.clear();
        _descCtrl.clear();
        setState(() {
          _pickedImage = null;
          _sending = false;
          _faultType = 'fault_danger';
        });
        _tabCtrl.animateTo(1);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _sending = false);
        TopSnackBar.showSnackBar(
          context,
          SnackBar(
            content: Text('Hata: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final faultsAsync = ref.watch(workshopFaultsProvider);
    final activeCount = faultsAsync.valueOrNull
            ?.where((f) => !f.isResolved)
            .length ??
        0;

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text('Arıza & Tehlike Bildir'),
        backgroundColor: AppColors.surface,
        bottom: TabBar(
          controller: _tabCtrl,
          indicatorColor: AppColors.warning,
          labelColor: AppColors.textPrimary,
          unselectedLabelColor: AppColors.textSecondary,
          tabs: [
            const Tab(text: 'Arıza Bildir'),
            Tab(
              text: activeCount > 0
                  ? 'Atölye Arızaları ($activeCount Aktif)'
                  : 'Atölye Arızaları',
            ),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabCtrl,
        children: [
          _buildFaultForm(),
          _buildFaultList(faultsAsync),
        ],
      ),
    );
  }

  Widget _buildFaultForm() {
    final isDanger = _faultType == 'fault_danger';

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: (isDanger ? AppColors.error : AppColors.warning)
                .withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: (isDanger ? AppColors.error : AppColors.warning)
                  .withValues(alpha: 0.35),
            ),
          ),
          child: Row(
            children: [
              Icon(
                isDanger
                    ? Icons.warning_amber_rounded
                    : Icons.build_circle_outlined,
                color: isDanger ? AppColors.error : AppColors.warning,
                size: 24,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Atölyedeki tehlikeli priz, açık kablo, patlak lamba veya bozuk ekipmanların fotoğrafını çekip paylaşın. Bildiriminiz anında hem yönetime hem de diğer üyelere görünür.',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 12.5,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Text(
          'ACİLİYET / TEHLİKE DURUMU',
          style: TextStyle(
            color: AppColors.textSecondary,
            fontSize: 11,
            fontWeight: FontWeight.w600,
            letterSpacing: 1.2,
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: ReportTypeOption(
                label: 'Tehlikeli Durum',
                icon: Icons.warning_amber_rounded,
                selected: _faultType == 'fault_danger',
                color: AppColors.error,
                onTap: () => setState(() => _faultType = 'fault_danger'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: ReportTypeOption(
                label: 'Normal Arıza',
                icon: Icons.build_outlined,
                selected: _faultType == 'fault_normal',
                color: AppColors.warning,
                onTap: () => setState(() => _faultType = 'fault_normal'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Text(
          'ARIZA BAŞLIĞI *',
          style: TextStyle(
            color: AppColors.textSecondary,
            fontSize: 11,
            fontWeight: FontWeight.w600,
            letterSpacing: 1.2,
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _titleCtrl,
          style: TextStyle(color: AppColors.textPrimary),
          decoration: const InputDecoration(
            hintText: 'Örn: Lehim masası yanındaki priz tehlikeli / Lamba patlak',
            labelText: 'Arıza Başlığı *',
          ),
        ),
        const SizedBox(height: 16),
        Text(
          'KONUM / BÖLGE (İsteğe Bağlı)',
          style: TextStyle(
            color: AppColors.textSecondary,
            fontSize: 11,
            fontWeight: FontWeight.w600,
            letterSpacing: 1.2,
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _locationCtrl,
          style: TextStyle(color: AppColors.textPrimary),
          decoration: const InputDecoration(
            prefixIcon: Icon(Icons.place_outlined, size: 18),
            hintText: 'Örn: Atölye Girişi, Elektronik Masası 2, Depo Odası',
            labelText: 'Konum / Masa / Raf',
          ),
        ),
        const SizedBox(height: 16),
        Text(
          'ARIZA VE DİKKAT EDİLECEKLER AÇIKLAMASI',
          style: TextStyle(
            color: AppColors.textSecondary,
            fontSize: 11,
            fontWeight: FontWeight.w600,
            letterSpacing: 1.2,
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _descCtrl,
          maxLines: 4,
          style: TextStyle(color: AppColors.textPrimary),
          decoration: const InputDecoration(
            hintText:
                'Örn: Priz yerinden çıkmış, fiş takarken dikkat edin, dokunmayın.',
            labelText: 'Açıklama',
          ),
        ),
        const SizedBox(height: 16),
        Text(
          'ARIZA FOTOĞRAFI',
          style: TextStyle(
            color: AppColors.textSecondary,
            fontSize: 11,
            fontWeight: FontWeight.w600,
            letterSpacing: 1.2,
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => _pickImage(ImageSource.camera),
                icon: const Icon(Icons.photo_camera_outlined, size: 18),
                label: const Text('Fotoğraf Çek'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.textPrimary,
                  side: BorderSide(color: AppColors.border),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => _pickImage(ImageSource.gallery),
                icon: const Icon(Icons.photo_library_outlined, size: 18),
                label: const Text('Galeriden Seç'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.textPrimary,
                  side: BorderSide(color: AppColors.border),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
              ),
            ),
          ],
        ),
        if (_pickedImage != null) ...[
          const SizedBox(height: 12),
          Stack(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(AppConstants.radiusMd),
                child: SizedBox(
                  height: 200,
                  width: double.infinity,
                  child: PlatformImageFile(
                    bytes: _pickedImage!.bytes,
                    file: _pickedImage!.dartFile,
                    width: double.infinity,
                    height: 200,
                    fit: BoxFit.cover,
                  ),
                ),
              ),
              Positioned(
                top: 6,
                right: 6,
                child: GestureDetector(
                  onTap: () => setState(() => _pickedImage = null),
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: AppColors.error,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child:
                        const Icon(Icons.close, size: 16, color: Colors.white),
                  ),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 24),
        SizedBox(
          width: double.infinity,
          height: 50,
          child: ElevatedButton.icon(
            onPressed: _sending ? null : _submit,
            style: ElevatedButton.styleFrom(
              backgroundColor: isDanger ? AppColors.error : AppColors.warning,
              foregroundColor: isDanger ? Colors.white : Colors.black,
            ),
            icon: _sending
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white),
                  )
                : Icon(
                    isDanger
                        ? Icons.warning_amber_rounded
                        : Icons.send_outlined,
                    size: 18,
                  ),
            label: Text(
              _sending
                  ? 'Gönderiliyor...'
                  : (isDanger
                      ? 'Tehlikeli Arızayı Bildir & Herkesi Uyar'
                      : 'Arıza Bildirimini Gönder'),
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildFaultList(AsyncValue<List<BugReport>> faultsAsync) {
    final isAdmin = ref.watch(isAdminProvider);
    final currentUid = ref.watch(authStateProvider).valueOrNull?.uid;

    return faultsAsync.when(
      data: (faults) {
        final filtered = faults.where((f) {
          switch (_statusFilter) {
            case 'active':
              return !f.isResolved;
            case 'danger':
              return !f.isResolved && f.isDangerFault;
            case 'done':
              return f.isResolved;
            default:
              return true;
          }
        }).toList();

        return Column(
          children: [
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Row(
                children: [
                  _FilterChip(
                    label: 'Aktif Arızalar',
                    selected: _statusFilter == 'active',
                    color: AppColors.warning,
                    onTap: () => setState(() => _statusFilter = 'active'),
                  ),
                  const SizedBox(width: 8),
                  _FilterChip(
                    label: '⚠️ Tehlikeli',
                    selected: _statusFilter == 'danger',
                    color: AppColors.error,
                    onTap: () => setState(() => _statusFilter = 'danger'),
                  ),
                  const SizedBox(width: 8),
                  _FilterChip(
                    label: 'Giderilenler',
                    selected: _statusFilter == 'done',
                    color: AppColors.success,
                    onTap: () => setState(() => _statusFilter = 'done'),
                  ),
                  const SizedBox(width: 8),
                  _FilterChip(
                    label: 'Tümü (${faults.length})',
                    selected: _statusFilter == 'all',
                    color: AppColors.panelBlue,
                    onTap: () => setState(() => _statusFilter = 'all'),
                  ),
                ],
              ),
            ),
            Expanded(
              child: filtered.isEmpty
                  ? EmptyState(
                      icon: Icons.verified_outlined,
                      title: _statusFilter == 'done'
                          ? 'Henüz giderilmiş arıza kaydı yok'
                          : 'Aktif atölye arızası bulunmuyor',
                      subtitle:
                          'Atölyede fark ettiğiniz tehlike veya arızaları ilk sekmeden fotoğraflayarak bildirebilirsiniz.',
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.all(16),
                      itemCount: filtered.length,
                      itemBuilder: (context, index) {
                        final fault = filtered[index];
                        return _WorkshopFaultCard(
                          key: ValueKey('fault_${fault.id}'),
                          fault: fault,
                          canDelete:
                              isAdmin || fault.submittedBy == currentUid,
                          onTap: () => _openFaultDetail(fault.id),
                          onDelete: () async {
                            await ref
                                .read(firestoreProvider)
                                .collection('reports')
                                .doc(fault.id)
                                .delete();
                          },
                        );
                      },
                    ),
            ),
          ],
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(
        child: Text('Yüklenemedi: $e',
            style: const TextStyle(color: AppColors.error)),
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  final String label;
  final bool selected;
  final Color color;
  final VoidCallback onTap;

  const _FilterChip({
    required this.label,
    required this.selected,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? color.withValues(alpha: 0.18) : AppColors.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected ? color : AppColors.border,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? color : AppColors.textSecondary,
            fontSize: 12,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

class _WorkshopFaultCard extends StatelessWidget {
  final BugReport fault;
  final bool canDelete;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  const _WorkshopFaultCard({
    super.key,
    required this.fault,
    required this.canDelete,
    required this.onTap,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final isDanger = fault.isDangerFault;
    final isDone = fault.isResolved;
    final accentColor = isDone
        ? AppColors.success
        : (isDanger ? AppColors.error : AppColors.warning);

    return Card(
      color: AppColors.surface,
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: !isDone && isDanger
              ? AppColors.error.withValues(alpha: 0.6)
              : AppColors.border,
          width: !isDone && isDanger ? 1.5 : 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: accentColor.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                          color: accentColor.withValues(alpha: 0.45)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          isDone
                              ? Icons.check_circle_outline
                              : (isDanger
                                  ? Icons.warning_amber_rounded
                                  : Icons.build_outlined),
                          size: 13,
                          color: accentColor,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          isDone
                              ? 'GİDERİLDİ'
                              : (isDanger
                                  ? 'TEHLİKELİ DURUM'
                                  : 'NORMAL ARIZA'),
                          style: TextStyle(
                            color: accentColor,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (fault.status == 'investigating')
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: AppColors.warning.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Text(
                        'ONARIMDA',
                        style: TextStyle(
                          color: AppColors.warning,
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  const Spacer(),
                  if (fault.messageCount > 0)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.chat_bubble_outline,
                              size: 13, color: AppColors.textSecondary),
                          const SizedBox(width: 3),
                          Text(
                            '${fault.messageCount}',
                            style: TextStyle(
                                color: AppColors.textSecondary, fontSize: 11),
                          ),
                        ],
                      ),
                    ),
                  if (canDelete)
                    GestureDetector(
                      onTap: onDelete,
                      child: Icon(Icons.delete_outline,
                          size: 18,
                          color: AppColors.error.withValues(alpha: 0.8)),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                fault.title,
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  decoration: isDone ? TextDecoration.lineThrough : null,
                ),
              ),
              if (fault.location != null && fault.location!.isNotEmpty) ...[
                const SizedBox(height: 4),
                Row(
                  children: [
                    const Icon(Icons.place_outlined,
                        size: 14, color: AppColors.warning),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        fault.location!,
                        style: const TextStyle(
                          color: AppColors.warning,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              if (fault.message.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  fault.message,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
              ],
              if (fault.imageUrl != null && fault.imageUrl!.isNotEmpty) ...[
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: SafeNetworkImage(
                    key: ValueKey('fault_card_img_${fault.id}'),
                    url: fault.imageUrl,
                    height: 165,
                    width: double.infinity,
                    fit: BoxFit.cover,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Row(
                children: [
                  Icon(Icons.person_outline,
                      size: 13, color: AppColors.textSecondary),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      fault.submittedByName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                  if (fault.createdAt != null)
                    Text(
                      SafeDate.dayShortMonthTime(fault.createdAt!),
                      style: TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Banner displayed on the main Dashboard (Panel) when there are active
/// unresolved workshop faults so every member entering the app sees hazards.
class WorkshopFaultAlertBanner extends ConsumerWidget {
  const WorkshopFaultAlertBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final faultsAsync = ref.watch(workshopFaultsProvider);
    final activeFaults = faultsAsync.valueOrNull
            ?.where((f) => !f.isResolved)
            .toList() ??
        const <BugReport>[];

    if (activeFaults.isEmpty) return const SizedBox.shrink();

    final topFault = activeFaults.first;
    final hasDanger = activeFaults.any((f) => f.isDangerFault);
    final bannerColor = hasDanger ? AppColors.error : AppColors.warning;

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => context.push('/report-fault', extra: topFault.id),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: bannerColor.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: bannerColor.withValues(alpha: 0.55),
              width: 1.5,
            ),
          ),
          child: Row(
            children: [
              if (topFault.imageUrl != null && topFault.imageUrl!.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: SafeNetworkImage(
                      key: ValueKey('dash_fault_${topFault.id}'),
                      url: topFault.imageUrl,
                      width: 54,
                      height: 54,
                      fit: BoxFit.cover,
                    ),
                  ),
                )
              else
                Container(
                  width: 44,
                  height: 44,
                  margin: const EdgeInsets.only(right: 12),
                  decoration: BoxDecoration(
                    color: bannerColor.withValues(alpha: 0.2),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    hasDanger
                        ? Icons.warning_amber_rounded
                        : Icons.build_circle_outlined,
                    color: bannerColor,
                    size: 24,
                  ),
                ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            hasDanger
                                ? '⚠️ ATÖLYEDE TEHLİKELİ ARIZA UYARISI'
                                : '🔧 AKTİF ATÖLYE ARIZASI (${activeFaults.length})',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: bannerColor,
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      topFault.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (topFault.location != null &&
                        topFault.location!.isNotEmpty)
                      Text(
                        'Konum: ${topFault.location}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 11.5,
                        ),
                      )
                    else if (topFault.message.isNotEmpty)
                      Text(
                        topFault.message,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 11.5,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.chevron_right, color: bannerColor),
            ],
          ),
        ),
      ),
    );
  }
}
