import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/models/app_user.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/operation_feedback.dart';
import '../models/cleaning_models.dart';
import '../providers/cleaning_providers.dart';
import '../providers/cleaning_resolver.dart';
import '../services/cleaning_excel_service.dart';
import '../widgets/assignment_editor_sheet.dart';

/// Temizlik Yönetim Ekranı (kaptan/admin): döngüyü düzenleme, haftaları
/// oluşturma, planlanan haftalar tablosunu düzenleme, Excel (.xlsx) olarak
/// indirme ve alışveriş listesi şablonu.
class CleaningManageScreen extends ConsumerWidget {
  const CleaningManageScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rotationAsync = ref.watch(cleaningRotationProvider);
    final config = ref.watch(cleaningConfigProvider).valueOrNull;
    final scheduledWeeksAsync = ref.watch(allScheduledCleaningWeeksProvider);
    final upcomingWeeksAsync = ref.watch(upcomingCleaningProvider);

    final exportableWeeks =
        (scheduledWeeksAsync.valueOrNull?.isNotEmpty == true)
            ? scheduledWeeksAsync.valueOrNull!
            : (upcomingWeeksAsync.valueOrNull ?? const <CleaningSchedule>[]);

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surface,
        title: const Text('Temizlik Yönetimi'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: TextButton.icon(
              onPressed: () => CleaningExcelService.exportScheduleToExcel(
                context: context,
                ref: ref,
                weeks: exportableWeeks,
              ),
              icon: const Icon(Icons.table_view_outlined,
                  size: 18, color: AppColors.depoAccent),
              label: const Text(
                'Excel İndir',
                style: TextStyle(
                  color: AppColors.depoAccent,
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                ),
              ),
            ),
          ),
        ],
      ),
      body: rotationAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(
            child: Text('Hata: $e',
                style: const TextStyle(color: AppColors.error))),
        data: (slots) {
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              const _SectionTitle(
                icon: Icons.repeat,
                title: 'Temizlik Döngüsü',
                subtitle:
                    'Sıralar bu sırayla, önümüzdeki haftalara döngüsel olarak atanır.',
              ),
              const SizedBox(height: 8),
              if (slots.isEmpty)
                Text('Henüz sıra eklenmedi.',
                    style: TextStyle(color: AppColors.textSecondary))
              else
                ReorderableListView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  buildDefaultDragHandles: false,
                  itemCount: slots.length,
                  onReorder: (oldIndex, newIndex) {
                    if (newIndex > oldIndex) newIndex--;
                    final ordered = slots.map((s) => s.id).toList();
                    final moved = ordered.removeAt(oldIndex);
                    ordered.insert(newIndex, moved);
                    _reorder(context, ref, ordered);
                  },
                  itemBuilder: (_, i) {
                    final slot = slots[i];
                    return _SlotTile(
                      key: ValueKey(slot.id),
                      slot: slot,
                      index: i,
                    );
                  },
                ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () => _addSlot(context, ref, slots.length),
                icon: const Icon(Icons.add),
                label: const Text('Sıra Ekle'),
              ),
              const SizedBox(height: 24),
              const _SectionTitle(
                icon: Icons.event_available,
                title: 'Haftaları Otomatik Oluştur',
                subtitle:
                    'Başlangıç haftasını ve hafta sayısını seçerek döngüyü takvime uygulayın.',
              ),
              const SizedBox(height: 8),
              _RealizePanel(slots: slots, config: config),
              const SizedBox(height: 24),
              const _SectionTitle(
                icon: Icons.table_chart_outlined,
                title: 'Planlanan Haftalar Tablosu & Excel',
                subtitle:
                    'Haftaların sorumlularını, tarihlerini ve malzemelerini buradan düzenleyebilir veya Excel (.xlsx) olarak indirebilirsiniz.',
              ),
              const SizedBox(height: 8),
              _PlannedWeeksTablePanel(
                scheduledAsync: scheduledWeeksAsync,
                exportableWeeks: exportableWeeks,
                shoppingTemplate: config?.shoppingTemplate ?? const [],
              ),
              const SizedBox(height: 24),
              const _SectionTitle(
                icon: Icons.list_alt,
                title: 'Alışveriş Listesi Şablonu',
                subtitle: 'Her yeni haftaya bu listedeki ürünler eklenir.',
              ),
              const SizedBox(height: 8),
              _TemplateEditor(initial: config?.shoppingTemplate ?? const []),
              const SizedBox(height: 24),
            ],
          );
        },
      ),
    );
  }

  Future<void> _addSlot(BuildContext context, WidgetRef ref, int order) async {
    final draft = await showAssignmentEditorSheet(context, ref);
    if (draft == null) return;
    await runOperationWithFeedback(
      context: context,
      loadingMessage: 'Ekleniyor...',
      successMessage: 'Sıra eklendi.',
      operation: () => ref.read(cleaningRepositoryProvider).addSlot(
            order: order,
            assignmentType: draft.assignmentType,
            targetIds: draft.targetIds,
            label: draft.label,
          ),
    );
  }

  Future<void> _reorder(
      BuildContext context, WidgetRef ref, List<String> orderedIds) async {
    await runOperationWithFeedback(
      context: context,
      loadingMessage: 'Sıralanıyor...',
      successMessage: 'Sıra güncellendi.',
      operation: () =>
          ref.read(cleaningRepositoryProvider).reorderSlots(orderedIds),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;

  const _SectionTitle({
    required this.icon,
    required this.title,
    this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: AppColors.depoAccent, size: 20),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title,
                  style: TextStyle(
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.w700,
                      fontSize: 15)),
              if (subtitle != null)
                Text(subtitle!,
                    style: TextStyle(
                        color: AppColors.textSecondary, fontSize: 12)),
            ],
          ),
        ),
      ],
    );
  }
}

class _SlotTile extends ConsumerWidget {
  final CleaningRotationSlot slot;
  final int index;

  const _SlotTile({super.key, required this.slot, required this.index});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final resolvedAsync = ref.watch(resolvedAssignmentProvider((
      slot.assignmentType,
      slot.targetIds,
      slot.label,
    )));

    return Card(
      color: AppColors.surface,
      child: ListTile(
        leading: ReorderableDragStartListener(
          index: index,
          child: Icon(Icons.drag_handle, color: AppColors.textSecondary),
        ),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: AppColors.depoAccent.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                '#${index + 1} ${CleaningAssignmentType.label(slot.assignmentType)}',
                style: const TextStyle(
                    color: AppColors.depoAccent,
                    fontSize: 11,
                    fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
        subtitle: resolvedAsync.when(
          data: (r) => Text(
            r.label.isNotEmpty ? r.label : _targetSummary(),
            style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
          ),
          loading: () => Text(slot.label ?? _targetSummary(),
              style: TextStyle(color: AppColors.textSecondary, fontSize: 12)),
          error: (_, __) => Text(slot.label ?? _targetSummary(),
              style: TextStyle(color: AppColors.textSecondary, fontSize: 12)),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: const Icon(Icons.edit_outlined, size: 18),
              onPressed: () => _edit(context, ref),
            ),
            IconButton(
              icon: const Icon(Icons.delete_outline,
                  size: 18, color: AppColors.error),
              onPressed: () => _delete(context, ref),
            ),
          ],
        ),
      ),
    );
  }

  String _targetSummary() {
    if (slot.assignmentType == CleaningAssignmentType.team ||
        slot.assignmentType == CleaningAssignmentType.unit ||
        slot.assignmentType == CleaningAssignmentType.customGroup) {
      return '${slot.targetIds.length} hedef';
    }
    return 'Kişi';
  }

  Future<void> _edit(BuildContext context, WidgetRef ref) async {
    final draft = await showAssignmentEditorSheet(
      context,
      ref,
      initial: AssignmentDraft(
        assignmentType: slot.assignmentType,
        targetIds: slot.targetIds,
        label: slot.label,
      ),
    );
    if (draft == null) return;
    await runOperationWithFeedback(
      context: context,
      loadingMessage: 'Güncelleniyor...',
      successMessage: 'Sıra güncellendi.',
      operation: () => ref.read(cleaningRepositoryProvider).updateSlot(
            slotId: slot.id,
            assignmentType: draft.assignmentType,
            targetIds: draft.targetIds,
            label: draft.label,
          ),
    );
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sırayı Sil'),
        content: const Text('Bu sıra silinecek. Onaylıyor musunuz?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('İptal')),
          ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: AppColors.error),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Sil')),
        ],
      ),
    );
    if (confirmed != true) return;
    await runDeleteWithFeedback(
      context: context,
      successMessage: 'Sıra silindi.',
      operation: () => ref.read(cleaningRepositoryProvider).deleteSlot(slot.id),
    );
  }
}

class _RealizePanel extends ConsumerStatefulWidget {
  final List<CleaningRotationSlot> slots;
  final CleaningConfig? config;

  const _RealizePanel({required this.slots, required this.config});

  @override
  ConsumerState<_RealizePanel> createState() => _RealizePanelState();
}

class _RealizePanelState extends ConsumerState<_RealizePanel> {
  int _count = 8;
  late DateTime _startMonday;
  bool _overwriteExisting = false;

  @override
  void initState() {
    super.initState();
    _startMonday = CleaningDates.mondayOf(DateTime.now());
  }

  Future<void> _pickStartMonday() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _startMonday,
      firstDate: DateTime(2024, 1, 1),
      lastDate: DateTime(2030, 12, 31),
      helpText: 'Başlangıç Haftası Seçin',
    );
    if (picked != null && mounted) {
      setState(() {
        _startMonday = CleaningDates.mondayOf(picked);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      color: AppColors.surface,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.calendar_today_outlined,
                    size: 16, color: AppColors.depoAccent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Başlangıç Haftası: ${CleaningDates.humanRange(_startMonday)}',
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: _pickStartMonday,
                  child: const Text('Tarih Seç'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Text('Hafta sayısı',
                    style:
                        TextStyle(color: AppColors.textPrimary, fontSize: 13)),
                const SizedBox(width: 12),
                Expanded(
                  child: Slider(
                    value: _count.toDouble(),
                    min: 1,
                    max: 24,
                    divisions: 23,
                    label: '$_count',
                    activeColor: AppColors.depoAccent,
                    onChanged: (v) => setState(() => _count = v.round()),
                  ),
                ),
                Text('$_count hafta',
                    style: const TextStyle(
                        color: AppColors.depoAccent,
                        fontWeight: FontWeight.w700)),
              ],
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: _overwriteExisting,
              activeThumbColor: AppColors.depoAccent,
              title: Text(
                'Mevcut planlanan haftaların üzerine yaz',
                style: TextStyle(color: AppColors.textPrimary, fontSize: 13),
              ),
              subtitle: Text(
                'Açılırsa seçilen tarih aralığındaki mevcut haftalar yeni döngüye göre baştan yazılır.',
                style: TextStyle(color: AppColors.textSecondary, fontSize: 11),
              ),
              onChanged: (v) => setState(() => _overwriteExisting = v),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.depoAccent),
                onPressed:
                    widget.slots.isEmpty ? null : () => _generate(context),
                icon: const Icon(Icons.auto_awesome),
                label: Text(_overwriteExisting
                    ? 'Haftaları Yeniden Oluştur ($_count Hafta)'
                    : 'Haftaları Oluştur ($_count Hafta)'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _generate(BuildContext context) async {
    final repo = ref.read(cleaningRepositoryProvider);
    await runOperationWithFeedback(
      context: context,
      loadingMessage: 'Oluşturuluyor...',
      successMessage: _overwriteExisting
          ? '$_count hafta yeni döngüye göre güncellendi.'
          : 'Haftalar oluşturuldu.',
      operation: () => repo.realizeWeeks(
        rotation: widget.slots,
        startMonday: _startMonday,
        count: _count,
        shoppingTemplate: widget.config?.shoppingTemplate ?? const [],
        overwriteExisting: _overwriteExisting,
      ),
    );
  }
}

class _PlannedWeeksTablePanel extends ConsumerWidget {
  final AsyncValue<List<CleaningSchedule>> scheduledAsync;
  final List<CleaningSchedule> exportableWeeks;
  final List<String> shoppingTemplate;

  const _PlannedWeeksTablePanel({
    required this.scheduledAsync,
    required this.exportableWeeks,
    required this.shoppingTemplate,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Card(
      color: AppColors.surface,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton.icon(
                  onPressed: () => _addCustomWeek(context, ref),
                  icon: const Icon(Icons.add_circle_outline, size: 18),
                  label: const Text('Özel Hafta Ekle'),
                ),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.depoAccent,
                  ),
                  onPressed: () => CleaningExcelService.exportScheduleToExcel(
                    context: context,
                    ref: ref,
                    weeks: exportableWeeks,
                  ),
                  icon: const Icon(Icons.download_outlined, size: 18),
                  label: const Text('Excel Tablosu İndir (.xlsx)'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            scheduledAsync.when(
              loading: () => const Padding(
                padding: EdgeInsets.all(20),
                child: Center(child: CircularProgressIndicator()),
              ),
              error: (e, _) => Text('Hata: $e',
                  style: const TextStyle(color: AppColors.error)),
              data: (weeks) {
                if (weeks.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Text(
                      'Henüz oluşturulmuş hafta yok. Yukarıdan "Haftaları Oluştur" veya "Özel Hafta Ekle" butonunu kullanabilirsiniz.',
                      style: TextStyle(
                          color: AppColors.textSecondary, fontSize: 12.5),
                    ),
                  );
                }
                return Column(
                  children: [
                    for (var i = 0; i < weeks.length; i++) ...[
                      _ManageWeekRow(
                        key: ValueKey('mgr_wk_${weeks[i].weekKey}'),
                        index: i + 1,
                        schedule: weeks[i],
                      ),
                      if (i < weeks.length - 1)
                        Divider(height: 1, color: AppColors.border),
                    ],
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _addCustomWeek(BuildContext context, WidgetRef ref) async {
    final nowMonday = CleaningDates.mondayOf(DateTime.now());
    final pickedDate = await showDatePicker(
      context: context,
      initialDate: nowMonday,
      firstDate: DateTime(2024, 1, 1),
      lastDate: DateTime(2030, 12, 31),
      helpText: 'Eklenecek Haftanın Tarihini Seçin',
    );
    if (pickedDate == null || !context.mounted) return;

    final monday = CleaningDates.mondayOf(pickedDate);
    final weekKey = CleaningDates.keyOfMonday(monday);

    final draft = await showAssignmentEditorSheet(context, ref);
    if (draft == null || !context.mounted) return;

    await runOperationWithFeedback(
      context: context,
      loadingMessage: 'Hafta kaydediliyor...',
      successMessage:
          '${CleaningDates.humanRange(monday)} haftası kaydedildi.',
      operation: () => ref.read(cleaningRepositoryProvider).saveSingleWeek(
            weekKey: weekKey,
            assignmentType: draft.assignmentType,
            targetIds: draft.targetIds,
            label: draft.label,
            shoppingTemplate: shoppingTemplate,
          ),
    );
  }
}

class _ManageWeekRow extends ConsumerWidget {
  final int index;
  final CleaningSchedule schedule;

  const _ManageWeekRow({
    super.key,
    required this.index,
    required this.schedule,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currentWeekKey = CleaningDates.keyOf(DateTime.now());
    final isCurrent = schedule.weekKey == currentWeekKey;
    final resolvedAsync = ref.watch(resolvedAssignmentProvider((
      schedule.effectiveAssignmentType,
      schedule.effectiveTargetIds,
      schedule.effectiveLabel,
    )));

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 62,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            decoration: BoxDecoration(
              color: isCurrent
                  ? AppColors.depoAccent.withValues(alpha: 0.18)
                  : AppColors.surface2,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: isCurrent ? AppColors.depoAccent : AppColors.border,
              ),
            ),
            child: Column(
              children: [
                Text(
                  '$index. Hafta',
                  style: TextStyle(
                    color: isCurrent
                        ? AppColors.depoAccent
                        : AppColors.textPrimary,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (isCurrent)
                  const Text(
                    'Bu Hafta',
                    style: TextStyle(
                      color: AppColors.depoAccent,
                      fontSize: 9,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: InkWell(
              onTap: () => context.push('/cleaning/week/${schedule.weekKey}'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${CleaningDates.humanRange(schedule.weekStart)} (${schedule.weekStart.year})',
                          style: TextStyle(
                            color: AppColors.textPrimary,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (schedule.completed)
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: AppColors.success.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: const Text(
                            'Tamamlandı',
                            style: TextStyle(
                              color: AppColors.success,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  resolvedAsync.when(
                    loading: () => Text('Sorumlu yükleniyor...',
                        style: TextStyle(
                            color: AppColors.textSecondary, fontSize: 12)),
                    error: (e, _) => Text('Hata: $e',
                        style: const TextStyle(
                            color: AppColors.error, fontSize: 12)),
                    data: (resolved) {
                      final names = _names(resolved.users);
                      final title = resolved.label.isNotEmpty
                          ? resolved.label
                          : 'Atanmadı';
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Sorumlu: $title (${CleaningAssignmentType.label(schedule.effectiveAssignmentType)})',
                            style: const TextStyle(
                              color: AppColors.depoAccent,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (names.isNotEmpty && names != title)
                            Text(
                              'Üyeler: $names',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: AppColors.textSecondary,
                                fontSize: 11.5,
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                  if (schedule.items.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      'Alışveriş: ${schedule.items.map((i) => i.name).join(', ')}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: 'Sorumluyu Değiştir',
                icon: const Icon(Icons.edit_outlined, size: 18),
                onPressed: () => _editWeekAssignment(context, ref),
              ),
              IconButton(
                tooltip: 'Hafta Detayı & Alışveriş Listesi',
                icon: const Icon(Icons.checklist_outlined, size: 18),
                onPressed: () =>
                    context.push('/cleaning/week/${schedule.weekKey}'),
              ),
              IconButton(
                tooltip: 'Haftayı Sil',
                icon: const Icon(Icons.delete_outline,
                    size: 18, color: AppColors.error),
                onPressed: () => _deleteWeek(context, ref),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _names(List<AppUser> users) =>
      users.map((u) => u.displayName).join(', ');

  Future<void> _editWeekAssignment(BuildContext context, WidgetRef ref) async {
    final draft = await showAssignmentEditorSheet(
      context,
      ref,
      initial: AssignmentDraft(
        assignmentType: schedule.effectiveAssignmentType,
        targetIds: schedule.effectiveTargetIds,
        label: schedule.effectiveLabel,
      ),
    );
    if (draft == null || !context.mounted) return;
    await runOperationWithFeedback(
      context: context,
      loadingMessage: 'Güncelleniyor...',
      successMessage: 'Hafta sorumlusu güncellendi.',
      operation: () => ref.read(cleaningRepositoryProvider).overrideWeek(
            weekKey: schedule.weekKey,
            assignmentType: draft.assignmentType,
            targetIds: draft.targetIds,
            label: draft.label,
          ),
    );
  }

  Future<void> _deleteWeek(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Haftayı Sil'),
        content: Text(
          '${CleaningDates.humanRange(schedule.weekStart)} haftası planlanan listeden silinecek. Onaylıyor musunuz?',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('İptal')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Sil'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    await runDeleteWithFeedback(
      context: context,
      successMessage: 'Hafta silindi.',
      operation: () => ref
          .read(cleaningRepositoryProvider)
          .deleteWeekSchedule(schedule.weekKey),
    );
  }
}

class _TemplateEditor extends ConsumerStatefulWidget {
  final List<String> initial;

  const _TemplateEditor({required this.initial});

  @override
  ConsumerState<_TemplateEditor> createState() => _TemplateEditorState();
}

class _TemplateEditorState extends ConsumerState<_TemplateEditor> {
  late List<String> _items;

  @override
  void initState() {
    super.initState();
    _items = List.of(widget.initial);
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      color: AppColors.surface,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_items.isEmpty)
              Text('Şablon boş.',
                  style: TextStyle(color: AppColors.textSecondary))
            else
              ..._items.map((item) => ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.check_box_outline_blank,
                        color: AppColors.textSecondary),
                    title: Text(item,
                        style: TextStyle(color: AppColors.textPrimary)),
                    trailing: IconButton(
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () => setState(() => _items.remove(item)),
                    ),
                  )),
            const SizedBox(height: 4),
            TextButton.icon(
              onPressed: _addItem,
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Öğe Ekle'),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: _save,
                icon: const Icon(Icons.save_outlined),
                label: const Text('Şablonu Kaydet'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _addItem() async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Öğe Ekle'),
        content: TextField(
            controller: ctrl,
            autofocus: true,
            decoration: const InputDecoration(hintText: 'Örn: Çöp poşeti')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('İptal')),
          ElevatedButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
              child: const Text('Ekle')),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    setState(() => _items.add(name));
  }

  Future<void> _save() async {
    await runOperationWithFeedback(
      context: context,
      loadingMessage: 'Kaydediliyor...',
      successMessage: 'Şablon kaydedildi.',
      operation: () =>
          ref.read(cleaningRepositoryProvider).saveShoppingTemplate(_items),
    );
  }
}
