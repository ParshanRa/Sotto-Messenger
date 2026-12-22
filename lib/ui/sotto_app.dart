import 'package:material_ui/material_ui.dart';
import 'app_controller.dart';
import 'screens/call_overlay.dart';
import 'screens/chat_screen.dart';
import 'screens/contact_profile_screen.dart';
import 'screens/home_screen.dart';
import 'screens/lock_screen.dart';
import 'screens/onboarding_screen.dart';
import 'screens/secondary_screens.dart';
import 'screens/settings_screens.dart';
import 'sotto_theme.dart';

sealed class _SottoRoute {
  const _SottoRoute();
}

class _HomeRoute extends _SottoRoute {
  const _HomeRoute();
}

class _ChatRoute extends _SottoRoute {
  final String peerId;
  const _ChatRoute(this.peerId);
}

class _ContactProfileRoute extends _SottoRoute {
  final String peerId;
  const _ContactProfileRoute(this.peerId);
}

class _MyProfileRoute extends _SottoRoute {
  const _MyProfileRoute();
}

class _StarredRoute extends _SottoRoute {
  const _StarredRoute();
}

class _ArchivedRoute extends _SottoRoute {
  const _ArchivedRoute();
}

class _SelectContactRoute extends _SottoRoute {
  const _SelectContactRoute();
}

class _PrivacyRoute extends _SottoRoute {
  const _PrivacyRoute();
}

class _AppearanceRoute extends _SottoRoute {
  const _AppearanceRoute();
}

class _NetworkRoute extends _SottoRoute {
  const _NetworkRoute();
}

class _AboutRoute extends _SottoRoute {
  const _AboutRoute();
}

class SottoApp extends StatefulWidget {
  final AppController ctrl;

  const SottoApp({super.key, required this.ctrl});

  @override
  State<SottoApp> createState() => _SottoAppState();
}

class _SottoAppState extends State<SottoApp> {
  _SottoRoute _route = const _HomeRoute();

  @override
  void initState() {
    super.initState();
    widget.ctrl.addListener(_onChanged);
  }

  @override
  void dispose() {
    widget.ctrl.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  void _go(_SottoRoute route) => setState(() => _route = route);

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.ctrl;
    final pal = SottoThemes.get(
      ctrl.store.prefs.theme,
      accentHex: ctrl.store.prefs.accentHex,
      isSystemDark:
          MediaQuery.maybePlatformBrightnessOf(context) == Brightness.dark,
    );

    Widget body;
    if (ctrl.store.vaultKeyError != null) {
      body = _VaultErrorScreen(ctrl: ctrl);
    } else if (!ctrl.store.hasIdentity) {
      body = OnboardingScreen(ctrl: ctrl);
    } else if (ctrl.isLocked) {
      body = LockScreen(ctrl: ctrl);
    } else {
      body = switch (_route) {
        _HomeRoute() => HomeScreen(
            ctrl: ctrl,
            onOpenChat: (pid) => _go(_ChatRoute(pid)),
            onOpenArchived: () => _go(const _ArchivedRoute()),
            onOpenSelectContact: () => _go(const _SelectContactRoute()),
            onOpenMyProfile: () => _go(const _MyProfileRoute()),
            onOpenStarred: () => _go(const _StarredRoute()),
            onOpenPrivacy: () => _go(const _PrivacyRoute()),
            onOpenAppearance: () => _go(const _AppearanceRoute()),
            onOpenNetwork: () => _go(const _NetworkRoute()),
            onOpenAbout: () => _go(const _AboutRoute()),
          ),
        _ChatRoute(:final peerId) => ChatScreen(
            ctrl: ctrl,
            peerId: peerId,
            onBack: () => _go(const _HomeRoute()),
            onOpenProfile: () => _go(_ContactProfileRoute(peerId)),
          ),
        _ContactProfileRoute(:final peerId) => ContactProfileScreen(
            ctrl: ctrl,
            peerId: peerId,
            onBack: () => _go(_ChatRoute(peerId)),
            onDeleted: () => _go(const _HomeRoute()),
          ),
        _MyProfileRoute() => MyProfileScreen(
            ctrl: ctrl,
            onBack: () => _go(const _HomeRoute()),
          ),
        _StarredRoute() => StarredMessagesScreen(
            ctrl: ctrl,
            onBack: () => _go(const _HomeRoute()),
            onOpenChat: (pid) => _go(_ChatRoute(pid)),
          ),
        _ArchivedRoute() => ArchivedChatsScreen(
            ctrl: ctrl,
            onBack: () => _go(const _HomeRoute()),
            onOpenChat: (pid) => _go(_ChatRoute(pid)),
          ),
        _SelectContactRoute() => SelectContactScreen(
            ctrl: ctrl,
            onBack: () => _go(const _HomeRoute()),
            onOpenChat: (pid) => _go(_ChatRoute(pid)),
          ),
        _PrivacyRoute() => PrivacySettingsScreen(
            ctrl: ctrl,
            onBack: () => _go(const _HomeRoute()),
          ),
        _AppearanceRoute() => AppearanceSettingsScreen(
            ctrl: ctrl,
            onBack: () => _go(const _HomeRoute()),
          ),
        _NetworkRoute() => NetworkSettingsScreen(
            ctrl: ctrl,
            onBack: () => _go(const _HomeRoute()),
          ),
        _AboutRoute() => AboutScreen(
            ctrl: ctrl,
            onBack: () => _go(const _HomeRoute()),
          ),
      };
    }

    return MaterialApp(
      title: 'Sotto Messenger',
      debugShowCheckedModeBanner: false,
      theme: SottoThemes.buildThemeData(pal),
      home: Directionality(
        textDirection: ctrl.isRtl ? TextDirection.rtl : TextDirection.ltr,
        child: Stack(
          children: [
            body,
            if (ctrl.callState.active) CallOverlay(ctrl: ctrl),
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
