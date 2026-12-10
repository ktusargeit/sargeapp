import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/providers/auth_providers.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/operation_feedback.dart';
import '../../inventory/models/depo_models.dart';
import '../../inventory/providers/depo_providers.dart';

/// Admin panel tab for monitoring and managing active inventory usage.
///
/// Management panel users can end any member's active usage (returning the
/// item to 'Mevcut') from here.
class AdminInventoryUsageTab extends ConsumerStatefulWidget {
  const AdminInventoryUsageTab({super.key});

  @override
  ConsumerState<AdminInventoryUsageTab> createState() =>
      _AdminInventoryUsageTabState();
}

class _AdminInventoryUsageTabState
    extends ConsumerState<AdminInventoryUsageTab> {
  final _searchCtrl = TextEditingController();
  String _query = '';
  bool _onlyInUse = true;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _endUsing(DepoItem item) async {
    final user = ref.read(currentAppUserProvider).valueOrNull;
    if (user == null) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: Text('Kullanımı Bitir',
            style: TextStyle(color: AppColors.textPrimary)),
        content: Text(
          '"${item.name}" ürününün kullanımını sonlandırıp durumunu "Mevcut" yapmak istediğinize emin misiniz?',
          style: TextStyle(color: AppColors.textSecondary),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('İptal')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.depoAccent),
            child: const Text('Bitir'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    await runOperationWithFeedback(
      context: context,
      loadingMessage: 'Güncelleniyor...',
      successMessage: 'Kullanım sonlandırıldı, ürün "Mevcut" yapıldı.',
      operation: () => ref.read(depoRepositoryProvider).endUsing(
            item.id,
            uid: user.uid,
            isManager: true,
          ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final itemsAsync = ref.watch(inventoryItemsProvider);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchCtrl,
                  style: TextStyle(color: AppColors.textPrimary, fontSize: 14),
                  decoration: InputDecoration(
                    hintText: 'Ürün veya üye ara...',
                    hintStyle:
                        TextStyle(color: AppColors.textSecondary, fontSize: 13),
                    prefixIcon: Icon(Icons.search,
                        size: 20, color: AppColors.textSecondary),
                    suffixIcon: _query.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear, size: 18),
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() => _query = '');
                            },
                          )
                        : null,
                    filled: true,
                    fillColor: AppColors.surface,
                    contentPadding: const EdgeInsets.symmetric(vertical: 8),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: AppColors.border),
                    ),
                  ),
                  onChanged: (v) =>
                      setState(() => _query = v.trim().toLowerCase()),
                ),
              ),
              const SizedBox(width: 8),
              FilterChip(
                label: const Text('Sadece Kullanımda'),
                selected: _onlyInUse,
                selectedColor: AppColors.depoAccent.withValues(alpha: 0.2),
                checkmarkColor: AppColors.depoAccent,
                onSelected: (v) => setState(() => _onlyInUse = v),
              ),
            ],
          ),
        ),
        Expanded(
          child: itemsAsync.when(
            loading: () => const Center(
                child: CircularProgressIndicator(color: AppColors.depoAccent)),
            error: (e, _) => Center(
              child: Text('Hata: $e',
                  style: const TextStyle(color: AppColors.error)),
            ),
            data: (items) {
              var list = _onlyInUse
                  ? items.where((i) => i.isInUse).toList()
                  : items;
              if (_query.isNotEmpty) {
                list = list.where((i) {
                  final nameMatch = i.name.toLowerCase().contains(_query);
                  final userMatch =
                      (i.usedByName ?? '').toLowerCase().contains(_query);
                  final locMatch =
                      (i.usedLocation ?? '').toLowerCase().contains(_query);
                  return nameMatch || userMatch || locMatch;
                }).toList();
              }

              if (list.isEmpty) {
                return Center(
                  child: Text(
                    _onlyInUse
                        ? 'Şu an kullanımda olan malzeme yok.'
                        : 'Malzeme bulunamadı.',
                    style: TextStyle(color: AppColors.textSecondary),
                  ),
                );
              }

              return ListView.separated(
                padding: const EdgeInsets.all(12),
                itemCount: list.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (_, idx) {
                  final item = list[idx];
                  return Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.surface,
                      borderRadius: BorderRadius.circular(AppConstants.radiusMd),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.name,
                                style: TextStyle(
                                  color: AppColors.textPrimary,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 14,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                item.isInUse
                                    ? (item.inUseText ?? 'Kullanımda')
                                    : 'Durum: ${item.statusLabel}',
                                style: TextStyle(
                                  color: item.isInUse
                                      ? AppColors.depoAccent
                                      : AppColors.textSecondary,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (item.isInUse)
                          ElevatedButton.icon(
                            onPressed: () => _endUsing(item),
                            icon: const Icon(Icons.stop, size: 16),
                            label: const Text('Kullanımı Bitir'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.depoAccent,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 8),
                            ),
                          ),
                      ],
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}
