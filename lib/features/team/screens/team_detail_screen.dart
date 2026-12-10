import 'package:sarge_depo_app/core/services/imgbb_service.dart';
import 'package:sarge_depo_app/core/utils/snackbar_utils.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/permissions/permission_system.dart';
import '../../../core/providers/auth_providers.dart';
import '../../../core/utils/image_utils.dart';
import '../../../core/utils/operation_feedback.dart';
import '../../../core/widgets/safe_network_image.dart';
import '../providers/team_providers.dart';
import '../models/team_models.dart';
import '../widgets/team_applications_tab.dart';
import '../widgets/team_members_tab.dart';
import '../widgets/team_units_tab.dart';

class TeamDetailScreen extends ConsumerStatefulWidget {
  final String teamId;
  const TeamDetailScreen({super.key, required this.teamId});
  @override
  ConsumerState<TeamDetailScreen> createState() => _TeamDetailScreenState();
}

class _TeamDetailScreenState extends ConsumerState<TeamDetailScreen> {

  @override
  Widget build(BuildContext context) {
    final teamsAsync = ref.watch(clubTeamsProvider);
    final appUser = ref.watch(currentAppUserProvider).valueOrNull;
    final isAdmin = appUser?.isAdmin ?? false;
    final currentUid = appUser?.uid;

    return Scaffold(
      backgroundColor: AppColors.teamBg,
      appBar: AppBar(
        title: const Text('Takım Detayı'),
        backgroundColor: AppColors.surface,
        actions: [
          if (isAdmin)
            PopupMenuButton<String>(
              icon: Icon(Icons.more_vert, color: AppColors.textSecondary),
              onSelected: (action) {
                // `.valueOrNull` — `.value` rethrows on a provider error and
                // would cancel this Scaffold's build.
                final teams = ref.read(clubTeamsProvider).valueOrNull ?? [];
                ClubTeam? team;
                try {
                  team = teams.firstWhere((t) => t.id == widget.teamId);
                } catch (_) {}
                if (team == null) return;
                if (action == 'edit') _showEditDialog(team);
                if (action == 'delete') _confirmDelete(team);
                if (action == 'photo') _pickTeamPhoto(team);
              },
              itemBuilder: (ctx) => const [
                PopupMenuItem(value: 'photo', child: Text('Fotoğraf Değiştir')),
                PopupMenuItem(value: 'edit', child: Text('Düzenle')),
                PopupMenuItem(
                    value: 'delete',
                    child:
                        Text('Sil', style: TextStyle(color: AppColors.error))),
              ],
            ),
        ],
      ),
      body: teamsAsync.when(
        data: (teams) {
          ClubTeam? team;
          try {
            team = teams.firstWhere((t) => t.id == widget.teamId);
          } catch (_) {}
          if (team == null) {
            return Center(
                child: Text('Takım bulunamadı.',
                    style: TextStyle(color: AppColors.textSecondary)));
          }
          final resolvedTeam = team;

          final isCaptain =
              currentUid != null && resolvedTeam.leadUid == currentUid;
          final canManage = isAdmin || isCaptain;
          final canReviewApplications = userCanReviewTeamApplications(
            appUser,
            teamLeadUid: resolvedTeam.leadUid,
          );
          final pendingApplicationsCount = canReviewApplications
              ? (ref.watch(teamApplicationsProvider).valueOrNull ?? const [])
                  .where((a) =>
                      a['status'] == 'pending' &&
                      a['teamId'] == resolvedTeam.id)
                  .length
              : 0;
          final hasHeaderDetails = (resolvedTeam.photoUrl != null &&
                  resolvedTeam.photoUrl!.isNotEmpty) ||
              resolvedTeam.hasLead ||
              resolvedTeam.description.isNotEmpty;
          final tabCount = canReviewApplications ? 3 : 2;

          return DefaultTabController(
            key: ValueKey('team_detail_tabs_${resolvedTeam.id}_$tabCount'),
            length: tabCount,
            child: NestedScrollView(
              headerSliverBuilder: (context, innerBoxIsScrolled) => [
                if (hasHeaderDetails)
                  SliverToBoxAdapter(
                    child: Container(
                      color: AppColors.surface,
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (resolvedTeam.photoUrl != null &&
                              resolvedTeam.photoUrl!.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(14),
                                child: SafeNetworkImage(
                                  key: ValueKey(
                                      'team_detail_photo_${resolvedTeam.id}_${resolvedTeam.photoUrl}'),
                                  url: resolvedTeam.photoUrl,
                                  height: 160,
                                  width: double.infinity,
                                  fit: BoxFit.cover,
                                ),
                              ),
                            ),
                          if (resolvedTeam.hasLead)
                            TeamCaptainRow(team: resolvedTeam),
                          if (resolvedTeam.description.isNotEmpty) ...[
                            if (resolvedTeam.hasLead) const SizedBox(height: 6),
                            Text(
                              resolvedTeam.description,
                              style: TextStyle(
                                color: AppColors.textSecondary,
                                fontSize: 13.5,
                                height: 1.45,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                SliverPersistentHeader(
                  pinned: true,
                  delegate: _TeamPinnedHeaderDelegate(
                    team: resolvedTeam,
                    showApplicationsTab: canReviewApplications,
                    pendingApplicationsCount: pendingApplicationsCount,
                  ),
                ),
              ],
              body: TabBarView(
                children: [
                  TeamUnitsTab(team: resolvedTeam, canManage: canManage),
                  TeamMembersTab(
                      team: resolvedTeam,
                      canManage: canManage,
                      isAdmin: isAdmin),
                  if (canReviewApplications)
                    TeamApplicationsTab(
                      allowedTeamIds: {resolvedTeam.id},
                      showTeamName: false,
                    ),
                ],
              ),
            ),
          );
        },
        loading: () => const Center(
            child: CircularProgressIndicator(color: AppColors.teamAccent)),
        error: (e, _) => Center(
            child: Text('Yüklenemedi: $e',
                style: const TextStyle(color: AppColors.error))),
      ),
    );
  }

  Future<void> _pickTeamPhoto(ClubTeam team) async {
    final picked = await showModalBottomSheet<ImageSource>(
      context: context,
      backgroundColor: AppColors.surface,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined,
                  color: AppColors.teamAccent),
              title: const Text('Galeriden Seç'),
              onTap: () => Navigator.pop(ctx, ImageSource.gallery),
            ),
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined,
                  color: AppColors.teamAccent),
              title: const Text('Kameradan Çek'),
              onTap: () => Navigator.pop(ctx, ImageSource.camera),
            ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    try {
      final image = await PickedImage.pick(picked);
      if (image == null) return;
      
      final compressed = await image.compressedUploadBytes();
      var uploadBytes = compressed.isNotEmpty ? compressed : image.bytes;
      if (uploadBytes == null && image.dartFile != null) {
        uploadBytes = await image.dartFile!.readAsBytes();
      }
      if (uploadBytes == null || uploadBytes.isEmpty) {
        throw Exception('No image data');
      }
      
      final url = await ImgbbService.uploadImage(uploadBytes);
      if (url == null) throw Exception('Image upload failed');
      
      await ref
          .read(firestoreProvider)
          .collection('teams')
          .doc(team.id)
          .update({'photoUrl': url});
      if (mounted) {
        TopSnackBar.showSnackBar(
            context,
            const SnackBar(
                content: Text('Takım fotoğrafı güncellendi.'),
                backgroundColor: AppColors.success));
      }
    } catch (e) {
      if (mounted) {
        TopSnackBar.showSnackBar(
            context,
            SnackBar(
                content: Text('Fotoğraf yüklenemedi: $e'),
                backgroundColor: AppColors.error));
      }
    }
  }

  void _showEditDialog(ClubTeam team) {
    final nameCtrl = TextEditingController(text: team.name);
    final descCtrl = TextEditingController(text: team.description);
    bool saving = false;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Takımı Düzenle'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                style: TextStyle(color: AppColors.textPrimary),
                decoration: const InputDecoration(labelText: 'Takım Adı *'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: descCtrl,
                maxLines: 3,
                style: TextStyle(color: AppColors.textPrimary),
                decoration: const InputDecoration(labelText: 'Açıklama'),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('İptal')),
            ElevatedButton(
              onPressed: saving
                  ? null
                  : () async {
                      if (nameCtrl.text.trim().isEmpty) {
                        return;
                      }
                      setDialogState(() => saving = true);
                      try {
                        await ref
                            .read(firestoreProvider)
                            .collection('teams')
                            .doc(team.id)
                            .update({
                          'name': nameCtrl.text.trim(),
                          'description': descCtrl.text.trim(),
                        });
                        if (ctx.mounted) {
                          Navigator.pop(ctx);
                        }
                        if (mounted) {
                          TopSnackBar.showSnackBar(
                              context,
                              const SnackBar(
                                  content: Text('Takım güncellendi.'),
                                  backgroundColor: AppColors.success));
                        }
                      } catch (e) {
                        if (mounted) {
                          TopSnackBar.showSnackBar(
                              context,
                              SnackBar(
                                  content: Text('Güncellenemedi: $e'),
                                  backgroundColor: AppColors.error));
                        }
                      }
                    },
              child: const Text('Kaydet'),
            ),
          ],
        ),
      ),
    );
  }

  void _confirmDelete(ClubTeam team) {
    showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Takımı Sil'),
        content: Text('"${team.name}" silinecek. Onaylıyor musunuz?'),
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
    ).then((confirmed) async {
      if (confirmed != true) return;
      if (!mounted) return;
      final ok = await runDeleteWithFeedback(
        context: context,
        successMessage: 'Takım başarıyla silindi.',
        operation: () => ref
            .read(firestoreProvider)
            .collection('teams')
            .doc(team.id)
            .delete(),
      );
      if (ok && mounted) context.pop();
    });
  }
}

/// Shows captain name with badge in team header.
class TeamCaptainRow extends ConsumerWidget {
  final ClubTeam team;
  const TeamCaptainRow({super.key, required this.team});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final captainAsync = ref.watch(userProfileProvider(team.leadUid!));
    return captainAsync.when(
      data: (captain) => Row(
        children: [
          const Icon(Icons.star, size: 14, color: AppColors.warning),
          const SizedBox(width: 4),
          Text(
            captain?.displayName ?? 'Bilinmiyor',
            style: TextStyle(
                color: AppColors.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w500),
          ),
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
            decoration: BoxDecoration(
              color: AppColors.warning.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(3),
              border:
                  Border.all(color: AppColors.warning.withValues(alpha: 0.4)),
            ),
            child: const Text('KAPTAN',
                style: TextStyle(
                    color: AppColors.warning,
                    fontSize: 9,
                    fontWeight: FontWeight.w700)),
          ),
        ],
      ),
      loading: () => const SizedBox(
          height: 18,
          child: Center(
              child: SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(strokeWidth: 1)))),
      error: (_, __) => const SizedBox.shrink(),
    );
  }
}

class _TeamPinnedHeaderDelegate extends SliverPersistentHeaderDelegate {
  final ClubTeam team;
  final bool showApplicationsTab;
  final int pendingApplicationsCount;

  _TeamPinnedHeaderDelegate({
    required this.team,
    required this.showApplicationsTab,
    required this.pendingApplicationsCount,
  });

  @override
  double get minExtent => 94;

  @override
  double get maxExtent => 94;

  @override
  Widget build(
      BuildContext context, double shrinkOffset, bool overlapsContent) {
    return Container(
      height: 94,
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border(
          bottom: BorderSide(color: AppColors.border, width: 1),
        ),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    team.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: AppColors.surface2,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.people_outline,
                          size: 13, color: AppColors.textSecondary),
                      const SizedBox(width: 4),
                      Text(
                        '${team.memberIds.length} üye',
                        style: TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: team.isActive
                        ? AppColors.success.withValues(alpha: 0.12)
                        : AppColors.error.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: team.isActive
                          ? AppColors.success.withValues(alpha: 0.4)
                          : AppColors.error.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Text(
                    team.isActive ? 'AKTİF' : 'PASİF',
                    style: TextStyle(
                      color:
                          team.isActive ? AppColors.success : AppColors.error,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            height: 44,
            child: TabBar(
              indicatorColor: AppColors.teamAccent,
              labelColor: AppColors.textPrimary,
              unselectedLabelColor: AppColors.textSecondary,
              tabs: [
                const Tab(text: 'Birimler'),
                Tab(text: 'Üyeler (${team.memberIds.length})'),
                if (showApplicationsTab)
                  Tab(
                    text: pendingApplicationsCount > 0
                        ? 'Başvurular ($pendingApplicationsCount)'
                        : 'Başvurular',
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  bool shouldRebuild(covariant _TeamPinnedHeaderDelegate oldDelegate) {
    return oldDelegate.team.id != team.id ||
        oldDelegate.team.name != team.name ||
        oldDelegate.team.isActive != team.isActive ||
        oldDelegate.team.memberIds.length != team.memberIds.length ||
        oldDelegate.showApplicationsTab != showApplicationsTab ||
        oldDelegate.pendingApplicationsCount != pendingApplicationsCount;
  }
}
