import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/widgets/safe_network_image.dart';
import '../models/depo_models.dart';
import '../providers/depo_providers.dart';

class InventoryScreen extends ConsumerStatefulWidget {
  const InventoryScreen({super.key});

  @override
  ConsumerState<InventoryScreen> createState() => _InventoryScreenState();
}

class _InventoryScreenState extends ConsumerState<InventoryScreen> {
  final _searchCtrl = TextEditingController();
  String _searchQuery = '';
  String? _filterCategory;
  String? _filterLocationCategoryId;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final itemsAsync = ref.watch(inventoryItemsProvider);
    final locationsAsync = ref.watch(locationsProvider);
    final categoriesAsync = ref.watch(locationCategoriesProvider);
    final width = MediaQuery.of(context).size.width;
    final crossAxisCount =
        width >= 1200 ? 6 : (width >= AppConstants.breakpointTablet ? 5 : 3);

    final headerSliver = SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 4),
        child: Column(
          children: [
            // Search bar
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: TextField(
                controller: _searchCtrl,
                style: TextStyle(color: AppColors.textPrimary, fontSize: 14),
                decoration: InputDecoration(
                  hintText: 'Ürün ara...',
                  hintStyle:
                      TextStyle(color: AppColors.textSecondary, fontSize: 13),
                  prefixIcon: Icon(Icons.search,
                      size: 20, color: AppColors.textSecondary),
                  suffixIcon: _searchQuery.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear, size: 18),
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() => _searchQuery = '');
                          },
                        )
                      : null,
                  filled: true,
                  fillColor: AppColors.surface.withValues(alpha: 0.6),
                  contentPadding: const EdgeInsets.symmetric(vertical: 6),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide.none,
                  ),
                ),
                onChanged: (v) =>
                    setState(() => _searchQuery = v.trim().toLowerCase()),
              ),
            ),
            // Location category filter buttons (Tümü / categories)
            _buildLocationCategoryFilter(categoriesAsync.valueOrNull ?? []),
            // Category filter (4 fixed categories)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Row(
                children: [
                  _FilterChipGroup(
                    label: 'Kategori',
                    allLabel: 'Tüm Kategoriler',
                    selected: _filterCategory,
                    stream: kInventoryCategories,
                    labelFn: (c) => c as String,
                    idFn: (c) => c as String,
                    onChanged: (v) => setState(() => _filterCategory = v),
                  ),
                  const SizedBox(width: 8),
                  if (_filterCategory != null)
                    TextButton(
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () => setState(() => _filterCategory = null),
                      child: const Text('Temizle',
                          style:
                              TextStyle(fontSize: 12, color: AppColors.error)),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    return Scaffold(
      backgroundColor: AppColors.depoBg,
      body: itemsAsync.when(
        data: (items) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!context.mounted) return;
            for (final item in items) {
              final raw = item.imageUrl;
              if (raw == null || raw.isEmpty) continue;
              final firstUrl = raw.split(RegExp(r',\s*|\n')).first.trim();
              if (firstUrl.isNotEmpty) {
                SafeNetworkImage.prewarmUrl(context, firstUrl,
                    targetWidth: 480);
              }
            }
          });

          // Build location→category map so category filtering works even for
          // items that predate the denormalized `locationCategoryId` field.
          final locations =
              locationsAsync.valueOrNull ?? const <DepoLocation>[];
          final locCategoryById = <String, String>{
            for (final l in locations)
              if (l.categoryId != null) l.id: l.categoryId!,
          };

          // Apply filters
          List<DepoItem> filtered = items;
          if (_filterCategory != null) {
            filtered = filtered
                .where((i) => i.effectiveCategory == _filterCategory)
                .toList();
          }
          if (_filterLocationCategoryId != null) {
            filtered = filtered.where((i) {
              final direct = i.locationCategoryId;
              if (direct != null) return direct == _filterLocationCategoryId;
              final viaLocation =
                  i.locationId != null ? locCategoryById[i.locationId] : null;
              return viaLocation == _filterLocationCategoryId;
            }).toList();
          }
          // Apply search query
          if (_searchQuery.isNotEmpty) {
            filtered = filtered
                .where((i) => i.name.toLowerCase().contains(_searchQuery))
                .toList();
          }

          return CustomScrollView(
            slivers: [
              headerSliver,
              if (filtered.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Text('Henüz ürün yok.',
                        style: TextStyle(color: AppColors.textSecondary)),
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.all(8),
                  sliver: SliverGrid(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: crossAxisCount,
                      mainAxisSpacing: 8,
                      crossAxisSpacing: 8,
                      childAspectRatio: 0.9,
                    ),
                    delegate: SliverChildBuilderDelegate(
                      (_, i) {
                        final item = filtered[i];
                        return _ItemCard(
                          key: ValueKey(item.id),
                          item: item,
                        );
                      },
                      childCount: filtered.length,
                    ),
                  ),
                ),
            ],
          );
        },
        loading: () => const Center(
            child: CircularProgressIndicator(color: AppColors.depoAccent)),
        error: (e, _) => Center(
            child: Text('Hata: $e',
                style: const TextStyle(color: AppColors.error))),
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => context.push('/inventory/add'),
        backgroundColor: AppColors.depoAccent,
        child: const Icon(Icons.add),
      ),
    );
  }

  Widget _buildLocationCategoryFilter(List<LocationCategory> categories) {
    // "Tümü" filter always present; then one button per location category.
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        children: [
          _LocationFilterButton(
            label: 'Tümü',
            selected: _filterLocationCategoryId == null,
            onTap: () => setState(() => _filterLocationCategoryId = null),
          ),
          ...categories.map((c) => _LocationFilterButton(
                label: c.name,
                selected: _filterLocationCategoryId == c.id,
                onTap: () => setState(() => _filterLocationCategoryId = c.id),
              )),
        ],
      ),
    );
  }
}

class _LocationFilterButton extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _LocationFilterButton({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Material(
        color: selected
            ? AppColors.depoAccent.withValues(alpha: 0.16)
            : AppColors.surface.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: selected
                    ? AppColors.depoAccent.withValues(alpha: 0.5)
                    : AppColors.border,
              ),
            ),
            child: Text(
              label,
              style: TextStyle(
                color: selected ? AppColors.depoAccent : AppColors.textPrimary,
                fontSize: 12,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Horizontal scrollable filter chip group.
class _FilterChipGroup extends StatelessWidget {
  final String label;
  final String? allLabel;
  final String? selected;
  final List<dynamic>? stream;
  final String Function(dynamic) labelFn;
  final String Function(dynamic) idFn;
  final ValueChanged<String?> onChanged;

  const _FilterChipGroup({
    required this.label,
    this.allLabel,
    required this.selected,
    required this.stream,
    required this.labelFn,
    required this.idFn,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final items = stream ?? [];
    if (items.isEmpty) return const SizedBox.shrink();

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: AppColors.surface.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.border),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String?>(
          value: selected,
          isDense: true,
          dropdownColor: AppColors.surface2,
          style: TextStyle(color: AppColors.textPrimary, fontSize: 12),
          hint: Text(label,
              style: TextStyle(color: AppColors.textSecondary, fontSize: 12)),
          items: [
            DropdownMenuItem<String?>(
              value: null,
              child: Text(allLabel ?? 'Tüm $label',
                  style: TextStyle(
                      color: AppColors.textSecondary.withValues(alpha: 0.6),
                      fontSize: 12)),
            ),
            ...items.map((item) => DropdownMenuItem(
                  value: idFn(item),
                  child:
                      Text(labelFn(item), style: const TextStyle(fontSize: 12)),
                )),
          ],
          onChanged: onChanged,
        ),
      ),
    );
  }
}

/// Static product image (no separate tap handler — the whole card navigates
/// to the detail screen). Supports a single image or a gallery of images
/// (comma-separated or a `List`), with a proper placeholder on error.
class _ProductImage extends StatelessWidget {
  final DepoItem item;
  const _ProductImage({required this.item});

  List<String> _imageUrls() {
    final raw = item.imageUrl;
    if (raw == null || raw.isEmpty) return const [];
    // Support both a single URL and multiple URLs separated by a delimiter
    // (comma) or stored as a Firestore list.
    final parts = raw
        .split(RegExp(r',\s*|\n'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    return parts;
  }

  @override
  Widget build(BuildContext context) {
    final urls = _imageUrls();

    if (urls.isEmpty) {
      return Container(
        color: AppColors.surface2,
        child: Center(
          child: Icon(Icons.inventory_2_outlined,
              size: 28, color: AppColors.textSecondary),
        ),
      );
    }

    return SafeNetworkImage(
      key: ValueKey('inv_img_${item.id}_${urls.first}'),
      url: urls.first,
      width: 160,
      height: 160,
      fit: BoxFit.cover,
      errorWidget: Container(
        color: AppColors.surface2,
        child: Center(
          child: Icon(Icons.image_not_supported_outlined,
              size: 28, color: AppColors.textSecondary),
        ),
      ),
    );
  }
}

class _ItemCard extends StatelessWidget {
  final DepoItem item;
  const _ItemCard({super.key, required this.item});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(AppConstants.radiusMd),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        // Card-wide tap → product detail screen.
        onTap: () => context.push('/inventory/detail/${item.id}'),
        child: Container(
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(AppConstants.radiusMd),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Image fills most of the card. It is NOT interactive on its
              // own — tapping anywhere (including the image) resolves to the
              // card-wide detail onTap above.
              Expanded(
                child: _ProductImage(item: item),
              ),
              // Static text footer (no separate onTap — the whole card
              // already navigates to the detail screen).
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 4, 6, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(item.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: AppColors.textPrimary,
                              fontSize: 11,
                              fontWeight: FontWeight.w600)),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 4, vertical: 1),
                      decoration: BoxDecoration(
                        color: AppColors.depoAccent.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(3),
                      ),
                      child: Text(item.statusLabel,
                          style: const TextStyle(
                              color: AppColors.depoAccent,
                              fontSize: 9,
                              fontWeight: FontWeight.w600)),
                    ),
                  ],
                ),
              ),
              if (item.inUseText != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(6, 0, 6, 4),
                  child: Text(item.inUseText!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: AppColors.depoAccent,
                          fontSize: 9,
                          fontWeight: FontWeight.w500)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
