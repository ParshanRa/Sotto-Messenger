import 'dart:async';
import 'dart:io';
import 'package:material_ui/material_ui.dart';
import '../net/app_updater.dart';
import 'app_controller.dart';
import 'screens/call_overlay.dart';
import 'screens/chat_screen.dart';
import 'screens/connect_hub_sheet.dart';
import 'screens/contact_profile_screen.dart';
import 'screens/editorial_views.dart';
import 'screens/lock_screen.dart';
import 'screens/onboarding_screen.dart';
import 'screens/secondary_screens.dart';
import 'screens/settings_screens.dart';
import 'sotto_theme.dart';
import 'widgets/common_widgets.dart';

enum _SideView {
  chats,
  newChat,
  calls,
  starred,
  archived,
  settingsHub,
  settingsProfile,
  settingsNetwork,
  settingsPrivacy,
  settingsChats,
  settingsAbout,
}

class SottoApp extends StatefulWidget {
  final AppController ctrl;

  const SottoApp({super.key, required this.ctrl});

  @override
  State<SottoApp> createState() => _SottoAppState();
}

class _SottoAppState extends State<SottoApp> with WidgetsBindingObserver {
  _SideView _sideView = _SideView.chats;
  String? _activePeerId;
  bool _showContactDrawer = false;
  bool _updateCheckedOnce = false;
  ReleaseInfo? _pendingUpdateBanner;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.ctrl.addListener(_onChanged);
    widget.ctrl.setAppInBackground(false);
    _scheduleNonIntrusiveUpdateCheck();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final inBg = state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden;
    widget.ctrl.setAppInBackground(inBg);
  }

  void _scheduleNonIntrusiveUpdateCheck() {
    if (_updateCheckedOnce) return;
    _updateCheckedOnce = true;
    // Only check in live runtime when Auto-Update is ON
    if (!widget.ctrl.store.hasIdentity || widget.ctrl.isLocked) return;
    if (!widget.ctrl.store.prefs.autoUpdateEnabled) return;
    unawaited(() async {
      await Future<void>.delayed(const Duration(seconds: 4));
      if (!mounted || !widget.ctrl.store.prefs.autoUpdateEnabled) return;
      try {
        final saveDir = Directory(
          '${Directory.systemTemp.path}${Platform.pathSeparator}sotto_updates',
        );
        await AppUpdater.runAutoUpdateIfEnabled(
          autoUpdateEnabled: widget.ctrl.store.prefs.autoUpdateEnabled,
          saveDir: saveDir,
          dismissedTag: widget.ctrl.store.prefs.dismissedUpdateTag,
          remindAfterSec: widget.ctrl.store.prefs.remindUpdateAfterSec,
          onInstallVerified: (verified) async {
            if (!mounted) return;
            await AppUpdater.launchVerifiedInstaller(
              verified,
              isFa: widget.ctrl.lang == 'fa',
            );
          },
        );
      } catch (_) {}
    }());
  }

  Future<void> _installPendingUpdate(BuildContext ctx) async {
    final rel = _pendingUpdateBanner;
    if (rel == null) return;
    final ctrl = widget.ctrl;
    setState(() => _pendingUpdateBanner = null);
    try {
      final saveDir = Directory('${Directory.systemTemp.path}${Platform.pathSeparator}sotto_updates');
      final verified = await AppUpdater.downloadAndVerify(release: rel, saveDir: saveDir);
      final msg = await AppUpdater.launchVerifiedInstaller(verified, isFa: ctrl.lang == 'fa');
      if (ctx.mounted) {
        ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text(msg)));
      }
    } catch (e) {
      if (ctx.mounted) {
        ScaffoldMessenger.of(ctx).showSnackBar(
          SnackBar(
            content: Text(
              ctrl.tr('به‌روزرسانی متوقف شد: $e', 'Update aborted: $e'),
            ),
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.ctrl.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  void _openChat(String peerId) {
    setState(() {
      _activePeerId = peerId;
      _showContactDrawer = false;
    });
  }

  void _openConnectHub(BuildContext context, {int initialTab = 0}) {
    ConnectHubSheet.show(
      context,
      ctrl: widget.ctrl,
      initialTab: initialTab,
      onConnected: (c) {
        widget.ctrl.refresh();
        _openChat(c.id);
        setState(() => _sideView = _SideView.chats);
      },
    );
  }

  Widget _buildSidebarContent(BuildContext context, {required bool embedded}) {
    final ctrl = widget.ctrl;
    return switch (_sideView) {
      _SideView.chats => ChatsPane(
          ctrl: ctrl,
          selectedPeerId: embedded ? _activePeerId : null,
          onSelectChat: _openChat,
          onOpenNewChat: () => setState(() => _sideView = _SideView.newChat),
          onOpenConnectHub: (tab) => _openConnectHub(context, initialTab: tab),
          onOpenStarred: () => setState(() => _sideView = _SideView.starred),
          onOpenArchived: () => setState(() => _sideView = _SideView.archived),
          onOpenSettings: () => setState(() => _sideView = _SideView.settingsHub),
        ),
      _SideView.newChat => NewChatPane(
          ctrl: ctrl,
          onBack: embedded ? () => setState(() => _sideView = _SideView.chats) : null,
          onSelectChat: (pid) {
            _openChat(pid);
            if (embedded) setState(() => _sideView = _SideView.chats);
          },
          onOpenConnectHub: (tab) => _openConnectHub(context, initialTab: tab),
        ),
      _SideView.calls => CallsPane(
          ctrl: ctrl,
          onOpenConnectHub: (tab) => _openConnectHub(context, initialTab: tab),
        ),
      _SideView.starred => StarredMessagesScreen(
          ctrl: ctrl,
          embedded: embedded,
          onBack: () => setState(() => _sideView = _SideView.chats),
          onOpenChat: (pid) {
            _openChat(pid);
            if (embedded) setState(() => _sideView = _SideView.chats);
          },
        ),
      _SideView.archived => ArchivedChatsScreen(
          ctrl: ctrl,
          embedded: embedded,
          onBack: () => setState(() => _sideView = _SideView.chats),
          onOpenChat: (pid) {
            _openChat(pid);
            if (embedded) setState(() => _sideView = _SideView.chats);
          },
        ),
      _SideView.settingsHub => SettingsHubPane(
          ctrl: ctrl,
          onOpenProfile: () => setState(() => _sideView = _SideView.settingsProfile),
          onOpenNetwork: () => setState(() => _sideView = _SideView.settingsNetwork),
          onOpenPrivacy: () => setState(() => _sideView = _SideView.settingsPrivacy),
          onOpenChats: () => setState(() => _sideView = _SideView.settingsChats),
          onOpenStarred: () => setState(() => _sideView = _SideView.starred),
          onOpenAbout: () => setState(() => _sideView = _SideView.settingsAbout),
        ),
      _SideView.settingsProfile => MyProfileScreen(
          ctrl: ctrl,
          embedded: embedded,
          onBack: () => setState(() => _sideView = _SideView.settingsHub),
        ),
      _SideView.settingsNetwork => NetworkSettingsScreen(
          ctrl: ctrl,
          embedded: embedded,
          onBack: () => setState(() => _sideView = _SideView.settingsHub),
        ),
      _SideView.settingsPrivacy => PrivacySettingsScreen(
          ctrl: ctrl,
          embedded: embedded,
          onBack: () => setState(() => _sideView = _SideView.settingsHub),
        ),
      _SideView.settingsChats => AppearanceSettingsScreen(
          ctrl: ctrl,
          embedded: embedded,
          onBack: () => setState(() => _sideView = _SideView.settingsHub),
        ),
      _SideView.settingsAbout => AboutScreen(
          ctrl: ctrl,
          embedded: embedded,
          onBack: () => setState(() => _sideView = _SideView.settingsHub),
        ),
    };
  }

  Widget _buildDesktopShell(BuildContext context, SottoPalette pal) {
    final ctrl = widget.ctrl;
    final totalUnread = ctrl.store.contacts
        .where((c) => !c.archived && c.chatType == 'dm')
        .fold<int>(0, (s, c) => s + c.unread);
    final nearbyCount = ctrl.node.nearbyPeers.length;
    final me = ctrl.store.me;
    final isSettings = _sideView == _SideView.settingsHub ||
        _sideView == _SideView.settingsProfile ||
        _sideView == _SideView.settingsNetwork ||
        _sideView == _SideView.settingsPrivacy ||
        _sideView == _SideView.settingsChats ||
        _sideView == _SideView.settingsAbout;

    return Scaffold(
      backgroundColor: pal.bg,
      body: Row(
        children: [
          // 1. 64px Editorial Nav Rail (ZERO moon button!)
          Container(
            width: 64,
            decoration: BoxDecoration(
              color: pal.rail,
              border: BorderDirectional(end: BorderSide(color: pal.border)),
            ),
            child: Column(
              children: [
                const SizedBox(height: 12),
                _RailIconButton(
                  pal: pal,
                  icon: Icons.chat_bubble_outline_rounded,
                  activeIcon: Icons.chat_bubble_rounded,
                  tooltip: ctrl.tr('گفتگوها', 'Chats'),
                  active: _sideView == _SideView.chats || _sideView == _SideView.archived,
                  badgeCount: totalUnread,
                  onTap: () => setState(() => _sideView = _SideView.chats),
                ),
                const SizedBox(height: 6),
                _RailIconButton(
                  pal: pal,
                  icon: Icons.call_outlined,
                  activeIcon: Icons.call_rounded,
                  tooltip: ctrl.tr('تماس‌ها', 'Calls'),
                  active: _sideView == _SideView.calls,
                  onTap: () => setState(() => _sideView = _SideView.calls),
                ),
                const SizedBox(height: 6),
                _RailIconButton(
                  pal: pal,
                  icon: Icons.people_outline_rounded,
                  activeIcon: Icons.people_rounded,
                  tooltip: ctrl.tr('مخاطبین', 'Contacts'),
                  active: _sideView == _SideView.newChat,
                  badgeCount: nearbyCount,
                  onTap: () => setState(() => _sideView = _SideView.newChat),
                ),
                const SizedBox(height: 6),
                _RailIconButton(
                  pal: pal,
                  icon: Icons.star_outline_rounded,
                  activeIcon: Icons.star_rounded,
                  tooltip: ctrl.tr('پیام‌های ستاره‌دار', 'Starred'),
                  active: _sideView == _SideView.starred,
                  onTap: () => setState(() => _sideView = _SideView.starred),
                ),
                const Spacer(),
                _RailIconButton(
                  pal: pal,
                  icon: Icons.settings_outlined,
                  activeIcon: Icons.settings_rounded,
                  tooltip: ctrl.tr('تنظیمات', 'Settings'),
                  active: isSettings,
                  onTap: () => setState(() => _sideView = _SideView.settingsHub),
                ),
                const SizedBox(height: 10),
                Tooltip(
                  message: me?.displayName ?? ctrl.tr('پروفایل من', 'My Profile'),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () => setState(() => _sideView = _SideView.settingsHub),
                    child: SottoAvatar(
                      pal: pal,
                      name: me?.displayName ?? 'S',
                      keySeed: me?.pubHex ?? 'me',
                      avatarB64: ctrl.store.prefs.avatarB64,
                      radius: 17,
                      isSelf: true,
                    ),
                  ),
                ),
                const SizedBox(height: 14),
              ],
            ),
          ),

          // 2. 356px Multi-View Editorial Sidebar
          Container(
            width: 356,
            decoration: BoxDecoration(
              color: pal.side,
              border: BorderDirectional(end: BorderSide(color: pal.border)),
            ),
            child: _buildSidebarContent(context, embedded: true),
          ),

          // 3. Main Stage (Empty Dashboard OR Embedded Chat)
          Expanded(
            child: _activePeerId == null
                ? EmptyDashboardStage(
                    ctrl: ctrl,
                    onNewChat: () => setState(() => _sideView = _SideView.newChat),
                    onOpenSavedNotes: () {
                      final self = ctrl.store.contacts.where((c) => c.isSelf).firstOrNull;
                      if (self != null) _openChat(self.id);
                    },
                    onOpenConnectHub: (tab) => _openConnectHub(context, initialTab: tab),
                    onOpenCalls: () => setState(() => _sideView = _SideView.calls),
                  )
                : ChatScreen(
                    ctrl: ctrl,
                    peerId: _activePeerId!,
                    embedded: true,
                    onBack: () => setState(() {
                      _activePeerId = null;
                      _showContactDrawer = false;
                    }),
                    onOpenProfile: () =>
                        setState(() => _showContactDrawer = !_showContactDrawer),
                  ),
          ),

          // 4. Optional 365px Contact Info Drawer
          if (_activePeerId != null && _showContactDrawer)
            ContactProfileScreen(
              ctrl: ctrl,
              peerId: _activePeerId!,
              isDrawer: true,
              onBack: () => setState(() => _showContactDrawer = false),
              onDeleted: () => setState(() {
                _activePeerId = null;
                _showContactDrawer = false;
              }),
            ),
        ],
      ),
    );
  }

  Widget _buildMobileShell(BuildContext context, SottoPalette pal) {
    final ctrl = widget.ctrl;

    // Full-screen Contact Profile on mobile
    if (_activePeerId != null && _showContactDrawer) {
      return ContactProfileScreen(
        ctrl: ctrl,
        peerId: _activePeerId!,
        isDrawer: false,
        onBack: () => setState(() => _showContactDrawer = false),
        onDeleted: () => setState(() {
          _activePeerId = null;
          _showContactDrawer = false;
        }),
      );
    }

    // Full-screen Chat on mobile
    if (_activePeerId != null) {
      return ChatScreen(
        ctrl: ctrl,
        peerId: _activePeerId!,
        embedded: false,
        onBack: () => setState(() => _activePeerId = null),
        onOpenProfile: () => setState(() => _showContactDrawer = true),
      );
    }

    // Full-screen sub-pages (settings sub-screens, starred, archived)
    final isTopTab = _sideView == _SideView.chats ||
        _sideView == _SideView.calls ||
        _sideView == _SideView.newChat ||
        _sideView == _SideView.settingsHub;

    if (!isTopTab) {
      return _buildSidebarContent(context, embedded: false);
    }

    final totalUnread = ctrl.store.contacts
        .where((c) => !c.archived && c.chatType == 'dm')
        .fold<int>(0, (s, c) => s + c.unread);

    return Scaffold(
      backgroundColor: pal.side,
      body: SafeArea(
        bottom: false,
        child: _buildSidebarContent(context, embedded: true),
      ),
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          color: pal.header,
          border: Border(top: BorderSide(color: pal.border)),
        ),
        child: SafeArea(
          top: false,
          child: SizedBox(
            height: 62,
            child: Row(
              children: [
                _BottomNavItem(
                  pal: pal,
                  icon: Icons.chat_bubble_outline_rounded,
                  activeIcon: Icons.chat_bubble_rounded,
                  label: ctrl.tr('گفتگوها', 'Chats'),
                  active: _sideView == _SideView.chats,
                  badgeCount: totalUnread,
                  onTap: () => setState(() => _sideView = _SideView.chats),
                ),
                _BottomNavItem(
                  pal: pal,
                  icon: Icons.call_outlined,
                  activeIcon: Icons.call_rounded,
                  label: ctrl.tr('تماس‌ها', 'Calls'),
                  active: _sideView == _SideView.calls,
                  onTap: () => setState(() => _sideView = _SideView.calls),
                ),
                _BottomNavItem(
                  pal: pal,
                  icon: Icons.people_outline_rounded,
                  activeIcon: Icons.people_rounded,
                  label: ctrl.tr('مخاطبین', 'Contacts'),
                  active: _sideView == _SideView.newChat,
                  onTap: () => setState(() => _sideView = _SideView.newChat),
                ),
                _BottomNavItem(
                  pal: pal,
                  icon: Icons.settings_outlined,
                  activeIcon: Icons.settings_rounded,
                  label: ctrl.tr('تنظیمات', 'Settings'),
                  active: _sideView == _SideView.settingsHub,
                  onTap: () => setState(() => _sideView = _SideView.settingsHub),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  bool get _isAtRoot =>
      !_showContactDrawer && _activePeerId == null && _sideView == _SideView.chats;

  void _handleSystemBack() {
    if (_showContactDrawer) {
      setState(() => _showContactDrawer = false);
      return;
    }
    if (_activePeerId != null) {
      setState(() => _activePeerId = null);
      return;
    }
    switch (_sideView) {
      case _SideView.settingsProfile:
      case _SideView.settingsNetwork:
      case _SideView.settingsPrivacy:
      case _SideView.settingsChats:
      case _SideView.settingsAbout:
        setState(() => _sideView = _SideView.settingsHub);
      case _SideView.chats:
        break;
      default:
        setState(() => _sideView = _SideView.chats);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.ctrl;
    final pal = SottoThemes.get(
      ctrl.store.prefs.theme,
      accentHex: ctrl.store.prefs.accentHex,
      isSystemDark:
          MediaQuery.maybePlatformBrightnessOf(context) == Brightness.dark,
    );

    return MaterialApp(
      title: 'Sotto Messenger',
      debugShowCheckedModeBanner: false,
      theme: SottoThemes.buildThemeData(pal),
      home: PopScope(
        canPop: _isAtRoot || !ctrl.store.hasIdentity || ctrl.isLocked,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _handleSystemBack();
        },
        child: Directionality(
          textDirection: ctrl.isRtl ? TextDirection.rtl : TextDirection.ltr,
          child: Builder(
            builder: (innerCtx) {
              Widget body;
              if (ctrl.store.vaultKeyError != null) {
                body = _VaultErrorScreen(ctrl: ctrl);
              } else if (!ctrl.store.hasIdentity) {
                body = OnboardingScreen(ctrl: ctrl);
              } else if (ctrl.isLocked) {
                body = LockScreen(ctrl: ctrl);
              } else {
                body = LayoutBuilder(
                  builder: (ctx, constraints) {
                    if (constraints.maxWidth >= 780) {
                      return _buildDesktopShell(ctx, pal);
                    }
                    return _buildMobileShell(ctx, pal);
                  },
                );
              }

              return Stack(
                children: [
                  body,
                  if (_pendingUpdateBanner != null &&
                      ctrl.store.hasIdentity &&
                      !ctrl.isLocked)
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: 72,
                      child: Material(
                        color: pal.surface,
                        elevation: 6,
                        borderRadius: BorderRadius.circular(14),
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: pal.accent),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                ctrl.tr(
                                  'نسخهٔ جدید ${_pendingUpdateBanner!.tagName} سوتو آماده است',
                                  'Sotto ${_pendingUpdateBanner!.tagName} is available',
                                ),
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: pal.text,
                                  fontSize: 13.5,
                                ),
                              ),
                              if (_pendingUpdateBanner!.releaseNotes.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(
                                  _pendingUpdateBanner!.releaseNotes,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 11.5, color: pal.muted),
                                ),
                              ],
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 8,
                                children: [
                                  FilledButton(
                                    style: FilledButton.styleFrom(
                                      backgroundColor: pal.accent,
                                      foregroundColor: pal.onAccent,
                                      visualDensity: VisualDensity.compact,
                                    ),
                                    onPressed: () => _installPendingUpdate(innerCtx),
                                    child: Text(ctrl.tr('دانلود و نصب', 'Download & Install')),
                                  ),
                                  TextButton(
                                    onPressed: () {
                                      ctrl.store.prefs.remindUpdateAfterSec =
                                          (DateTime.now().millisecondsSinceEpoch ~/ 1000) + 86400;
                                      ctrl.store.save();
                                      setState(() => _pendingUpdateBanner = null);
                                    },
                                    child: Text(ctrl.tr('بعداً یادآوری کن', 'Remind Later')),
                                  ),
                                  TextButton(
                                    onPressed: () {
                                      ctrl.store.prefs.dismissedUpdateTag =
                                          _pendingUpdateBanner!.tagName;
                                      ctrl.store.save();
                                      setState(() => _pendingUpdateBanner = null);
                                    },
                                    child: Text(ctrl.tr('رد کردن', 'Skip')),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  if (ctrl.callState.active) CallOverlay(ctrl: ctrl),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _RailIconButton extends StatelessWidget {
  final SottoPalette pal;
  final IconData icon;
  final IconData activeIcon;
  final String tooltip;
  final bool active;
  final int badgeCount;
  final VoidCallback onTap;

  const _RailIconButton({
    required this.pal,
    required this.icon,
    required this.activeIcon,
    required this.tooltip,
    required this.active,
    this.badgeCount = 0,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Material(
            color: active ? pal.accentSoft : Colors.transparent,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onTap,
              child: SizedBox(
                width: 42,
                height: 42,
                child: Icon(
                  active ? activeIcon : icon,
                  size: 21,
                  color: active ? pal.accent : pal.muted,
                ),
              ),
            ),
          ),
          if (badgeCount > 0)
            PositionedDirectional(
              end: 0,
              top: 0,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: pal.accent,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  badgeCount > 99 ? '99+' : '$badgeCount',
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    color: pal.onAccent,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _BottomNavItem extends StatelessWidget {
  final SottoPalette pal;
  final IconData icon;
  final IconData activeIcon;
  final String label;
  final bool active;
  final int badgeCount;
  final VoidCallback onTap;

  const _BottomNavItem({
    required this.pal,
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.active,
    this.badgeCount = 0,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                  decoration: BoxDecoration(
                    color: active ? pal.accentSoft : Colors.transparent,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(
                    active ? activeIcon : icon,
                    size: 21,
                    color: active ? pal.accent : pal.muted,
                  ),
                ),
                if (badgeCount > 0)
                  PositionedDirectional(
                    end: 4,
                    top: -2,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                      decoration: BoxDecoration(
                        color: pal.accent,
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: Text(
                        badgeCount > 99 ? '99+' : '$badgeCount',
                        style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w700,
                          color: pal.onAccent,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                color: active ? pal.accent : pal.muted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _VaultErrorScreen extends StatelessWidget {
  final AppController ctrl;

  const _VaultErrorScreen({required this.ctrl});

  @override
  Widget build(BuildContext context) {
    final pal = ctrl.paletteFor(context);
    return Scaffold(
      backgroundColor: pal.bg,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline_rounded, size: 48, color: pal.danger),
              const SizedBox(height: 14),
              Text(
                ctrl.store.vaultKeyError ?? 'Vault error',
                textAlign: TextAlign.center,
                style: TextStyle(color: pal.text),
              ),
              const SizedBox(height: 18),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: pal.danger),
                onPressed: () {
                  ctrl.store.backupAndResetCorruptVault();
                  ctrl.refresh();
                },
                child: Text(
                  ctrl.tr('پشتیبان‌گیری و بازنشانی', 'Backup & Reset Vault'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
