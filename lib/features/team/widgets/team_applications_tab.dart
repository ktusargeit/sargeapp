import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/providers/auth_providers.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/snackbar_utils.dart';
import '../providers/team_providers.dart';

/// Displays pending team membership applications and allows authorized
/// reviewers (admins, board members, or the team's captain) to approve or
/// reject them.
///
/// When [allowedTeamIds] is non-null, only applications whose `teamId` is in
/// [allowedTeamIds] are displayed and actionable. When null, all pending
/// applications are shown.
class TeamApplicationsTab extends ConsumerWidget {
  final Set<String>? allowedTeamIds;
  final bool showTeamName;
  final EdgeInsetsGeometry padding;

  const TeamApplicationsTab({
    super.key,
    this.allowedTeamIds,
    this.showTeamName = true,
    this.padding = const EdgeInsets.all(AppConstants.spacingMd),
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final appsAsync = ref.watch(teamApplicationsProvider);
    final currentUid = ref.watch(currentAppUserProvider).valueOrNull?.uid;

    return appsAsync.when(
      data: (apps) {
        final pending = apps.where((a) {
          if (a['status'] != 'pending') return false;
          if (allowedTeamIds != null) {
            final tid = a['teamId'] as String?;
            if (tid == null || !allowedTeamIds!.contains(tid)) return false;
          }
          return true;
        }).toList();

        if (pending.isEmpty) {
          return Center(
            child: Text(
              'Bekleyen başvuru yok.',
              style: TextStyle(color: AppColors.textSecondary),
            ),
          );
        }

        return ListView.builder(
          padding: padding,
          itemCount: pending.length,
          itemBuilder: (_, i) {
            final app = pending[i];
            final appId = app['id'] as String;
            final teamId = app['teamId'] as String?;
            final applicantUid = app['applicantUid'] as String?;

            return Card(
              color: AppColors.surface,
              margin: const EdgeInsets.only(bottom: 8),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      app['applicantName'] as String? ?? 'Bilinmiyor',
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (showTeamName)
                      Text(
                        'Takım: ${app['teamName'] ?? ''}',
                        style: TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton.icon(
                          onPressed: () async {
                            if (allowedTeamIds != null &&
                                (teamId == null ||
                                    !allowedTeamIds!.contains(teamId))) {
                              if (context.mounted) {
                                TopSnackBar.showSnackBar(
                                  context,
                                  const SnackBar(
                                    content:
                                        Text('Bu işlem için yetkiniz yok.'),
                                    backgroundColor: AppColors.error,
                                  ),
                                );
                              }
                              return;
                            }
                            try {
                              await ref
                                  .read(teamRepositoryProvider)
                                  .approveTeamApplication(
                                    applicationId: appId,
                                    teamId: teamId,
                                    applicantUid: applicantUid,
                                    reviewerUid: currentUid,
                                  );
                              if (context.mounted) {
                                TopSnackBar.showSnackBar(
                                  context,
                                  const SnackBar(
                                    content: Text('Onaylandı.'),
                                    backgroundColor: AppColors.success,
                                  ),
                                );
                              }
                            } catch (e) {
                              if (context.mounted) {
                                TopSnackBar.showSnackBar(
                                  context,
                                  SnackBar(
                                    content: Text('Onaylanamadı: $e'),
                                    backgroundColor: AppColors.error,
                                  ),
                                );
                              }
                            }
                          },
                          icon: const Icon(
                            Icons.check,
                            size: 16,
                            color: AppColors.success,
                          ),
                          label: const Text(
                            'Onayla',
                            style: TextStyle(color: AppColors.success),
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () async {
                            if (allowedTeamIds != null &&
                                (teamId == null ||
                                    !allowedTeamIds!.contains(teamId))) {
                              if (context.mounted) {
                                TopSnackBar.showSnackBar(
                                  context,
                                  const SnackBar(
                                    content:
                                        Text('Bu işlem için yetkiniz yok.'),
                                    backgroundColor: AppColors.error,
                                  ),
                                );
                              }
                              return;
                            }
                            try {
                              await ref
                                  .read(teamRepositoryProvider)
                                  .rejectTeamApplication(
                                    applicationId: appId,
                                    reviewerUid: currentUid,
                                  );
                              if (context.mounted) {
                                TopSnackBar.showSnackBar(
                                  context,
                                  const SnackBar(
                                    content: Text('Reddedildi.'),
                                    backgroundColor: AppColors.warning,
                                  ),
                                );
                              }
                            } catch (e) {
                              if (context.mounted) {
                                TopSnackBar.showSnackBar(
                                  context,
                                  SnackBar(
                                    content: Text('Reddedilemedi: $e'),
                                    backgroundColor: AppColors.error,
                                  ),
                                );
                              }
                            }
                          },
                          icon: const Icon(
                            Icons.close,
                            size: 16,
                            color: AppColors.error,
                          ),
                          label: const Text(
                            'Reddet',
                            style: TextStyle(color: AppColors.error),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text('Hata: $e')),
    );
  }
}
