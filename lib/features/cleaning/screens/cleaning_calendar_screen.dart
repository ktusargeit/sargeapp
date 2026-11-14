import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/models/app_user.dart';
import '../../../core/theme/app_colors.dart';
import '../models/cleaning_models.dart';
import '../providers/cleaning_providers.dart';
import '../providers/cleaning_resolver.dart';
import '../services/cleaning_excel_service.dart';

/// Takvim / Döngü Görünümü: önümüzdeki haftalarda kimin sırada olduğu ve
/// Excel (.xlsx) olarak indirme.
class CleaningCalendarScreen extends ConsumerWidget {
  const CleaningCalendarScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final upcomingAsync = ref.watch(upcomingCleaningProvider);

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surface,
        title: const Text('Temizlik Takvimi'),
        actions: [
          upcomingAsync.maybeWhen(
            data: (weeks) => Padding(
              padding: const EdgeInsets.only(right: 8),
              child: TextButton.icon(
                onPressed: () => CleaningExcelService.exportScheduleToExcel(
                  context: context,
                  ref: ref,
                  weeks: weeks,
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
            orElse: () => const SizedBox.shrink(),
          ),
        ],
      ),
      body: upcomingAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(
            child: Text('Hata: $e',
                style: const TextStyle(color: AppColors.error))),
        data: (weeks) {
          return ListView.builder(
            padding: const EdgeInsets.all(12),
            itemCount: weeks.length,
            itemBuilder: (_, i) => _WeekRow(
              key: ValueKey('cal_wk_${weeks[i].weekKey}'),
              schedule: weeks[i],
              weekNumber: i + 1,
            ),
          );
        },
      ),
    );
  }
}

class _WeekRow extends ConsumerWidget {
  final CleaningSchedule schedule;
  final int weekNumber;
  const _WeekRow({
    super.key,
    required this.schedule,
    required this.weekNumber,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = CleaningDates.keyOf(DateTime.now());
    final isCurrent = schedule.weekKey == now;
    final resolvedAsync = ref.watch(resolvedAssignmentProvider((
      schedule.effectiveAssignmentType,
      schedule.effectiveTargetIds,
      schedule.effectiveLabel,
    )));

    return Card(
      color: isCurrent ? AppColors.surface2 : AppColors.surface,
      shape: isCurrent
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: const BorderSide(color: AppColors.depoAccent, width: 1.2),
            )
          : null,
      child: ListTile(
        isThreeLine: true,
        leading: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: isCurrent
                    ? AppColors.depoAccent.withValues(alpha: 0.2)
                    : AppColors.surface2,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: isCurrent ? AppColors.depoAccent : AppColors.border,
                ),
              ),
              child: Text(
                isCurrent ? 'Bu hafta' : '$weekNumber. Hafta',
                style: TextStyle(
                  color:
                      isCurrent ? AppColors.depoAccent : AppColors.textPrimary,
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: 4),
            Icon(
              schedule.completed
                  ? Icons.check_circle
                  : Icons.calendar_today_outlined,
              color: schedule.completed
                  ? AppColors.success
                  : AppColors.textSecondary,
              size: 18,
            ),
          ],
        ),
        title: Row(
          children: [
            Expanded(
              child: Text(
                CleaningDates.humanRange(schedule.weekStart),
                style: TextStyle(
                    color: AppColors.textPrimary,
                    fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500),
              ),
            ),
            if (schedule.completed)
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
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
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: resolvedAsync.when(
            loading: () => Text('Yükleniyor...',
                style: TextStyle(color: AppColors.textSecondary)),
            error: (e, _) => Text('Hata: $e',
                style: const TextStyle(color: AppColors.error)),
            data: (resolved) {
              if (resolved.users.isEmpty && resolved.label == 'Tanımsız') {
                return Text('Atama yok',
                    style: TextStyle(color: AppColors.textSecondary));
              }
              final teamOrPersonText = resolved.label.isNotEmpty &&
                      resolved.users.isNotEmpty &&
                      resolved.label != _names(resolved.users)
                  ? '${resolved.label} · ${_names(resolved.users)}'
                  : (resolved.users.isNotEmpty
                      ? _names(resolved.users)
                      : resolved.label);
              final itemsInfo = schedule.items.isNotEmpty
                  ? '\nMalzeme: ${schedule.items.where((i) => i.done).length}/${schedule.items.length} alındı'
                  : '';
              return Text('$teamOrPersonText$itemsInfo');
            },
          ),
        ),
        trailing: Icon(
          Icons.chevron_right,
          color: AppColors.textSecondary,
          size: 18,
        ),
        onTap: () => context.push('/cleaning/week/${schedule.weekKey}'),
      ),
    );
  }

  String _names(List<AppUser> users) =>
      users.map((u) => u.displayName).join(', ');
}
