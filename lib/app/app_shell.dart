import 'package:material_ui/material_ui.dart';

import '../core/theme/app_theme.dart';
import '../core/widgets/prototype_widgets.dart';
import '../features/activity/application/activity_controller.dart';
import '../features/activity/presentation/activity_history_screen.dart';
import '../features/auth/application/auth_controller.dart';
import '../features/auth/domain/auth_user.dart';
import '../features/capacity/application/capacity_controller.dart';
import '../features/capacity/presentation/capacity_dashboard_screen.dart';
import '../features/connected_drives/application/drive_accounts_controller.dart';
import '../features/connected_drives/presentation/drive_accounts_screen.dart';
import '../features/file_explorer/application/file_explorer_controller.dart';
import '../features/file_explorer/presentation/file_explorer_screen.dart';
import '../features/guest_links/application/guest_links_controller.dart';
import '../features/guest_links/presentation/guest_links_screen.dart';
import '../features/sharing/application/sharing_controller.dart';
import '../features/sharing/presentation/invitations_screen.dart';
import '../features/sharing/presentation/shared_with_me_screen.dart';
import '../features/trash/application/trash_controller.dart';
import '../features/trash/presentation/trash_screen.dart';

/// Top-level desktop navigation destinations for Multi Drive.
enum AppNavigationSection {
  driveAccounts,
  fileExplorer,
  sharedWithMe,
  invitations,
  guestLinks,
  capacity,
  activityHistory,
  trash,
}

/// Shared Windows desktop shell hosting the prototype sidebar, workspace, and status bar.
class AppShell extends StatefulWidget {
  const AppShell({
    required this.accountsController,
    this.fileExplorerController,
    this.sharingController,
    this.guestLinksController,
    this.capacityController,
    this.activityController,
    this.trashController,
    this.authController,
    this.initialSection = AppNavigationSection.driveAccounts,
    super.key,
  });

  final DriveAccountsController accountsController;
  final FileExplorerController? fileExplorerController;
  final SharingController? sharingController;
  final GuestLinksController? guestLinksController;
  final CapacityController? capacityController;
  final ActivityController? activityController;
  final TrashController? trashController;
  final AuthController? authController;
  final AppNavigationSection initialSection;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  late AppNavigationSection _activeSection;

  @override
  void initState() {
    super.initState();
    _activeSection = widget.initialSection;
    if (_activeSection == AppNavigationSection.fileExplorer) {
      widget.fileExplorerController?.ensureLoaded();
    }
  }

  void _selectSection(AppNavigationSection section) {
    if (_activeSection == section) {
      return;
    }
    setState(() {
      _activeSection = section;
    });
    if (section == AppNavigationSection.fileExplorer) {
      widget.fileExplorerController?.ensureLoaded();
    } else if (section == AppNavigationSection.sharedWithMe) {
      widget.sharingController?.loadSharedWithMe();
    } else if (section == AppNavigationSection.invitations) {
      widget.sharingController?.loadInvitations();
    } else if (section == AppNavigationSection.guestLinks) {
      widget.guestLinksController?.loadLinks();
    } else if (section == AppNavigationSection.capacity) {
      widget.capacityController?.loadDashboard(refresh: false);
    } else if (section == AppNavigationSection.activityHistory) {
      widget.activityController?.loadActivities();
    } else if (section == AppNavigationSection.trash) {
      widget.trashController?.loadTrash();
    }
  }

  Future<void> _confirmAndLogout() async {
    final auth = widget.authController;
    if (auth == null || auth.isSubmitting) {
      return;
    }
    final user = auth.currentUser;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Keluar dari Multi Drive?'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Text(
              'Anda akan keluar dari akun ${user?.email ?? 'Multi Drive'} dan '
              'kembali ke halaman masuk.\n\n'
              'Akun cloud yang sudah terhubung tidak akan dilepas dan '
              'file di cloud Anda tidak akan dihapus.',
            ),
          ),
          actions: [
            TextButton(
              key: const Key('logout_cancel_button'),
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Batal'),
            ),
            FilledButton(
              key: const Key('logout_confirm_button'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Keluar'),
            ),
          ],
        );
      },
    );

    if (confirmed == true) {
      await auth.logout();
    }
  }

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final listenables = <Listenable>[
      widget.accountsController,
      if (widget.sharingController != null) widget.sharingController!,
      if (widget.authController != null) widget.authController!,
    ];
    return ListenableBuilder(
      listenable: Listenable.merge(listenables),
      builder: (context, _) {
        final hasFileExplorer = widget.fileExplorerController != null;
        final hasSharing = widget.sharingController != null;
        final hasGuestLinks = widget.guestLinksController != null;
        final hasCapacity = widget.capacityController != null;
        final hasActivity = widget.activityController != null;
        final hasTrash = widget.trashController != null;
        final isCompact = MediaQuery.sizeOf(context).width < 760;

        final sidebar = _SharedDesktopSidebar(
          activeSection: _activeSection,
          showFileExplorerNav: hasFileExplorer,
          showSharingNav: hasSharing,
          showGuestLinksNav: hasGuestLinks,
          showCapacityNav: hasCapacity,
          showActivityNav: hasActivity,
          showTrashNav: hasTrash,
          pendingInvitationCount:
              widget.sharingController?.pendingInvitationCount ?? 0,
          totalCount: widget.accountsController.accounts.length,
          onSelectSection: (section) {
            _selectSection(section);
            if (isCompact && Navigator.of(context).canPop()) {
              Navigator.of(context).pop();
            }
          },
          currentUser: widget.authController?.currentUser,
          isLoggingOut: widget.authController?.isSubmitting ?? false,
          onLogoutRequested:
              widget.authController != null ? _confirmAndLogout : null,
        );

        final bodyContent = switch (_activeSection) {
          AppNavigationSection.driveAccounts => DriveAccountsWorkspace(
              controller: widget.accountsController,
            ),
          AppNavigationSection.fileExplorer => hasFileExplorer
              ? FileExplorerScreen(
                  controller: widget.fileExplorerController!,
                  sharingController: widget.sharingController,
                  guestLinksController: widget.guestLinksController,
                  onOpenAccountsScreen: () =>
                      _selectSection(AppNavigationSection.driveAccounts),
                )
              : DriveAccountsWorkspace(
                  controller: widget.accountsController,
                ),
          AppNavigationSection.sharedWithMe => hasSharing
              ? SharedWithMeScreen(
                  controller: widget.sharingController!,
                  onOpenInvitations: () =>
                      _selectSection(AppNavigationSection.invitations),
                )
              : DriveAccountsWorkspace(
                  controller: widget.accountsController,
                ),
          AppNavigationSection.invitations => hasSharing
              ? InvitationsScreen(
                  controller: widget.sharingController!,
                  onOpenSharedWithMe: () =>
                      _selectSection(AppNavigationSection.sharedWithMe),
                )
              : DriveAccountsWorkspace(
                  controller: widget.accountsController,
                ),
          AppNavigationSection.guestLinks => hasGuestLinks
              ? GuestLinksScreen(
                  controller: widget.guestLinksController!,
                )
              : DriveAccountsWorkspace(
                  controller: widget.accountsController,
                ),
          AppNavigationSection.capacity => hasCapacity
              ? CapacityDashboardScreen(
                  controller: widget.capacityController!,
                  onOpenAccountsScreen: () =>
                      _selectSection(AppNavigationSection.driveAccounts),
                )
              : DriveAccountsWorkspace(
                  controller: widget.accountsController,
                ),
          AppNavigationSection.activityHistory => hasActivity
              ? ActivityHistoryScreen(
                  controller: widget.activityController!,
                )
              : DriveAccountsWorkspace(
                  controller: widget.accountsController,
                ),
          AppNavigationSection.trash => hasTrash
              ? TrashScreen(
                  controller: widget.trashController!,
                  onOpenAccountsScreen: () =>
                      _selectSection(AppNavigationSection.driveAccounts),
                )
              : DriveAccountsWorkspace(
                  controller: widget.accountsController,
                ),
        };

        final connectedCount = widget.accountsController.connectedCount;
        final totalAccounts = widget.accountsController.accounts.length;
        final statusText = connectedCount > 0
            ? '$connectedCount drive terhubung'
            : totalAccounts > 0
                ? '$totalAccounts akun terdaftar (perlu verifikasi)'
                : 'Belum ada drive terhubung';

        if (isCompact) {
          return Scaffold(
            backgroundColor: AppColors.canvasBg,
            appBar: AppBar(
              backgroundColor: AppColors.surface,
              surfaceTintColor: Colors.transparent,
              title: Text(switch (_activeSection) {
                AppNavigationSection.driveAccounts => 'Akun Drive',
                AppNavigationSection.fileExplorer => 'File Saya',
                AppNavigationSection.sharedWithMe => 'Dibagikan kepada Saya',
                AppNavigationSection.invitations => 'Undangan',
                AppNavigationSection.guestLinks => 'Tautan Guest',
                AppNavigationSection.capacity => 'Kapasitas',
                AppNavigationSection.activityHistory => 'Riwayat Aktivitas',
                AppNavigationSection.trash => 'Sampah',
              }),
            ),
            drawer: Drawer(
              width: 240,
              backgroundColor: AppColors.surface,
              child: SafeArea(child: sidebar),
            ),
            body: Column(
              children: [
                Expanded(child: bodyContent),
                PrototypeStatusBar(leftText: statusText),
              ],
            ),
          );
        }

        return Scaffold(
          backgroundColor: AppColors.canvasBg,
          body: Column(
            children: [
              Expanded(
                child: Row(
                  children: [
                    sidebar,
                    Expanded(child: bodyContent),
                  ],
                ),
              ),
              PrototypeStatusBar(leftText: statusText),
            ],
          ),
        );
      },
    );
  }
}

class _SharedDesktopSidebar extends StatelessWidget {
  const _SharedDesktopSidebar({
    required this.activeSection,
    required this.showFileExplorerNav,
    required this.showSharingNav,
    required this.showGuestLinksNav,
    required this.showCapacityNav,
    required this.showActivityNav,
    required this.showTrashNav,
    required this.pendingInvitationCount,
    required this.totalCount,
    required this.onSelectSection,
    this.currentUser,
    this.isLoggingOut = false,
    this.onLogoutRequested,
  });

  final AppNavigationSection activeSection;
  final bool showFileExplorerNav;
  final bool showSharingNav;
  final bool showGuestLinksNav;
  final bool showCapacityNav;
  final bool showActivityNav;
  final bool showTrashNav;
  final int pendingInvitationCount;
  final int totalCount;
  final ValueChanged<AppNavigationSection> onSelectSection;
  final AuthUser? currentUser;
  final bool isLoggingOut;
  final VoidCallback? onLogoutRequested;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: AppSpacing.sidebarWidth,
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border(
          right: BorderSide(color: AppColors.divider),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(16, 18, 16, 16),
            child: Row(
              children: [
                MultiDriveLogo(size: 28),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Multi-Drive',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              children: [
                if (showFileExplorerNav) ...[
                  _SidebarNavButton(
                    icon: Icons.folder_copy_outlined,
                    label: 'File Saya',
                    isSelected:
                        activeSection == AppNavigationSection.fileExplorer,
                    onTap: () =>
                        onSelectSection(AppNavigationSection.fileExplorer),
                  ),
                  const SizedBox(height: 4),
                ],
                if (showSharingNav) ...[
                  _SidebarNavButton(
                    icon: Icons.people_outline_rounded,
                    label: 'Dibagikan kepada Saya',
                    badgeText: pendingInvitationCount > 0
                        ? '$pendingInvitationCount'
                        : null,
                    isSelected:
                        activeSection == AppNavigationSection.sharedWithMe,
                    onTap: () =>
                        onSelectSection(AppNavigationSection.sharedWithMe),
                  ),
                  const SizedBox(height: 4),
                  _SidebarNavButton(
                    icon: Icons.mail_outline_rounded,
                    label: 'Undangan',
                    badgeText: pendingInvitationCount > 0
                        ? '$pendingInvitationCount'
                        : null,
                    isSelected:
                        activeSection == AppNavigationSection.invitations,
                    onTap: () =>
                        onSelectSection(AppNavigationSection.invitations),
                  ),
                  const SizedBox(height: 4),
                ],
                _SidebarNavButton(
                  icon: Icons.storage_rounded,
                  label: 'Akun Drive',
                  badgeText: totalCount > 0 ? '$totalCount' : null,
                  isSelected:
                      activeSection == AppNavigationSection.driveAccounts,
                  onTap: () =>
                      onSelectSection(AppNavigationSection.driveAccounts),
                ),
                if (showGuestLinksNav) ...[
                  const SizedBox(height: 4),
                  _SidebarNavButton(
                    icon: Icons.link_rounded,
                    label: 'Tautan Guest',
                    isSelected: activeSection == AppNavigationSection.guestLinks,
                    onTap: () =>
                        onSelectSection(AppNavigationSection.guestLinks),
                  ),
                ],
                if (showCapacityNav) ...[
                  const SizedBox(height: 4),
                  _SidebarNavButton(
                    icon: Icons.donut_large_rounded,
                    label: 'Kapasitas',
                    isSelected: activeSection == AppNavigationSection.capacity,
                    onTap: () => onSelectSection(AppNavigationSection.capacity),
                  ),
                ],
                if (showActivityNav) ...[
                  const SizedBox(height: 4),
                  _SidebarNavButton(
                    icon: Icons.history_rounded,
                    label: 'Riwayat Aktivitas',
                    isSelected:
                        activeSection == AppNavigationSection.activityHistory,
                    onTap: () =>
                        onSelectSection(AppNavigationSection.activityHistory),
                  ),
                ],
                if (showTrashNav) ...[
                  const SizedBox(height: 4),
                  _SidebarNavButton(
                    icon: Icons.delete_outline_rounded,
                    label: 'Sampah',
                    isSelected: activeSection == AppNavigationSection.trash,
                    onTap: () => onSelectSection(AppNavigationSection.trash),
                  ),
                ],
              ],
            ),
          ),
          if (currentUser != null) ...[
            Divider(height: 1, color: AppColors.divider),
            _SidebarUserAccountMenu(
              user: currentUser!,
              isLoggingOut: isLoggingOut,
              onLogoutRequested: onLogoutRequested,
            ),
          ],
        ],
      ),
    );
  }
}

class _SidebarUserAccountMenu extends StatelessWidget {
  const _SidebarUserAccountMenu({
    required this.user,
    required this.isLoggingOut,
    required this.onLogoutRequested,
  });

  final AuthUser user;
  final bool isLoggingOut;
  final VoidCallback? onLogoutRequested;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(10),
      child: PopupMenuButton<String>(
        key: const Key('user_account_menu_button'),
        enabled: !isLoggingOut,
        tooltip: 'Menu Akun Pengguna',
        offset: const Offset(0, -110),
        onSelected: (value) {
          if (value == 'logout') {
            onLogoutRequested?.call();
          }
        },
        itemBuilder: (context) => [
          PopupMenuItem<String>(
            enabled: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  user.nama,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
                Text(
                  user.email,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          const PopupMenuDivider(),
          PopupMenuItem<String>(
            key: Key('menu_logout_item'),
            value: 'logout',
            child: Row(
              children: [
                Icon(Icons.logout_rounded, size: 17, color: AppColors.danger),
                SizedBox(width: 10),
                Text(
                  'Keluar',
                  style: TextStyle(
                    color: AppColors.danger,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(AppRadii.control),
          ),
          child: Row(
            children: [
              CircleAvatar(
                radius: 15,
                backgroundColor: AppColors.avatarBg,
                foregroundColor: AppColors.primary,
                child: Text(
                  user.initials,
                  style: TextStyle(
                    color: AppColors.primary,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      user.nama,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    Text(
                      user.email,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              if (isLoggingOut)
                const SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                Icon(
                  Icons.unfold_more_rounded,
                  size: 16,
                  color: AppColors.textMuted,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SidebarNavButton extends StatelessWidget {
  const _SidebarNavButton({
    required this.icon,
    required this.label,
    required this.isSelected,
    required this.onTap,
    this.badgeText,
  });

  final IconData icon;
  final String label;
  final bool isSelected;
  final VoidCallback onTap;
  final String? badgeText;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: isSelected ? AppColors.primaryLight : Colors.transparent,
      borderRadius: BorderRadius.circular(AppRadii.control),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadii.control),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          child: Row(
            children: [
              Icon(
                icon,
                size: 17,
                color: isSelected ? AppColors.primary : AppColors.textMuted,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
                    color:
                        isSelected ? AppColors.primary : AppColors.textPrimary,
                  ),
                ),
              ),
              if (badgeText != null)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 1.5,
                  ),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? AppColors.primary
                        : AppColors.mutedSurface,
                    borderRadius: BorderRadius.circular(AppRadii.pill),
                  ),
                  child: Text(
                    badgeText!,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: isSelected ? Colors.white : AppColors.textMuted,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
