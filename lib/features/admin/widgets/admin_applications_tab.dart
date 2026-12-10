import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/permissions/permission_system.dart';
import '../../../core/providers/auth_providers.dart';
import '../../../core/theme/app_colors.dart';
import '../../team/models/team_models.dart';
import '../../team/providers/team_providers.dart';
import '../../team/widgets/team_applications_tab.dart';

class AdminApplicationsTab extends ConsumerWidget {
  const AdminApplicationsTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currentUser = ref.watch(currentAppUserProvider).valueOrNull;
    final canReviewPerm =
        ref.watch(currentUserCanProvider(Permissions.reviewApplications));
    final teams = ref.watch(clubTeamsProvider).valueOrNull ?? const <ClubTeam>[];

    final canReviewAll = userCanReviewAllTeamApplications(currentUser) ||
        (userIsBoard(currentUser) && canReviewPerm);

    final currentUid = currentUser?.uid;
    final captainedTeamIds = currentUid == null
        ? const <String>{}
        : teams
            .where((t) => t.leadUid == currentUid)
            .map((t) => t.id)
            .toSet();

    if (!canReviewAll && captainedTeamIds.isEmpty) {
      return Center(
        child: Text(
          'Başvuruları görüntüleme yetkiniz yok.',
          style: TextStyle(color: AppColors.textSecondary),
        ),
      );
    }

    return TeamApplicationsTab(
      allowedTeamIds: canReviewAll ? null : captainedTeamIds,
      padding: const EdgeInsets.all(12),
    );
  }
}
