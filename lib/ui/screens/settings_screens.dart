import 'dart:io';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../../crypto/self_tests.dart';
import '../../net/app_updater.dart';
import '../app_controller.dart';
import '../l10n.dart';
import '../sotto_theme.dart';
import '../widgets/common_widgets.dart';

/* ==================== PRIVACY & LOCK SETTINGS ==================== */

class PrivacySettingsScreen extends StatefulWidget {
  final AppController ctrl;
  final VoidCallback onBack;
  final bool embedded;

  const PrivacySettingsScreen({
    super.key,
    required this.ctrl,
    required this.onBack,
    this.embedded = false,
  });

  @override
  State<PrivacySettingsScreen> createState() => _PrivacySettingsScreenState();
}

class _PrivacySettingsScreenState extends State<PrivacySettingsScreen> {
  void _setPinDialog() {
    final pinCtrl = TextEditingController();
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(widget.ctrl.tr('تنظیم رمز قفل', 'Set App Lock PIN')),
        content: TextField(
          controller: pinCtrl,
          obscureText: true,
          autofocus: true,
          decoration: InputDecoration(
            hintText: widget.ctrl.tr('خالی بگذارید تا حذف شود', 'Leave empty to remove'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(widget.ctrl.tr('لغو', 'Cancel')),
          ),
          FilledButton(
            onPressed: () {
              widget.ctrl.store.setPin(pinCtrl.text);
              widget.ctrl.refresh();
              Navigator.pop(ctx);
              setState(() {});
            },
            child: Text(widget.ctrl.tr('ذخیره', 'Save')),
          ),
        ],
      ),
    );
  }

  void _setWipePinDialog() {
    final normalCtrl = TextEditingController();
    final wipeCtrl = TextEditingController();
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(widget.ctrl.tr('رمز نابودی اضطراری', 'Emergency Wipe / Duress PIN')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.ctrl.tr(
                'وارد کردن این رمز روی صفحهٔ قفل، بدون هیچ پیام تأییدی کل خزانه را صفرنویسی و نابود می‌کند. این عمل برگشت‌ناپذیر است.',
                'Entering this PIN on the lock screen silently zero-wipes the entire vault with zero confirmation. This action is irreversible.',
              ),
              style: const TextStyle(fontSize: 12.5),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: normalCtrl,
              obscureText: true,
              decoration: InputDecoration(
                labelText: widget.ctrl.tr('رمز اصلی فعلی', 'Current Primary PIN'),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: wipeCtrl,
              obscureText: true,
              decoration: InputDecoration(
                labelText: widget.ctrl.tr('رمز نابودی جدید (حداقل ۴ کاراکتر)', 'New Wipe PIN (min 4 chars)'),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(widget.ctrl.tr('لغو', 'Cancel')),
          ),
          FilledButton(
            onPressed: () {
              final err = widget.ctrl.store.setWipePin(normalCtrl.text, wipeCtrl.text);
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    err ?? widget.ctrl.tr('رمز اضطراری تنظیم شد', 'Duress Wipe PIN saved'),
                  ),
                ),
              );
            },
            child: Text(widget.ctrl.tr('ثبت', 'Save')),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.ctrl;
    final pal = ctrl.paletteFor(context);

    final body = Column(
      children: [
        EditorialSubHeader(
          pal: pal,
          title: ctrl.tr('حریم خصوصی و قفل', 'Privacy & Lock'),
          onBack: widget.onBack,
        ),
        Expanded(
          child: ListView(
            children: [
              EditorialSectionHeader(title: ctrl.tr('قفل برنامه', 'App Lock'), pal: pal),
              Card(
                margin: const EdgeInsets.symmetric(horizontal: 14),
                child: Column(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.lock_outline_rounded),
                      title: Text(ctrl.tr('رمز عبور خزانه (PBKDF2)', 'Vault PIN (PBKDF2)')),
                      subtitle: Text(
                        ctrl.store.hasLockPin
                            ? ctrl.tr('فعال است', 'Enabled')
                            : ctrl.tr('تنظیم نشده', 'Not set'),
                      ),
                      trailing: TextButton(
                        onPressed: _setPinDialog,
                        child: Text(
                          ctrl.store.hasLockPin
                              ? ctrl.tr('تغییر', 'Change')
                              : ctrl.tr('تنظیم', 'Set'),
                        ),
                      ),
                    ),
                    const Divider(),
                    ListTile(
                      leading: Icon(Icons.warning_amber_rounded, color: pal.danger),
                      title: Text(ctrl.tr('رمز نابودی اضطراری (Duress PIN)', 'Emergency Wipe / Duress PIN')),
                      subtitle: Text(
                        ctrl.tr(
                          'غیرقابل تشخیص روی دیسک (فیلد ثابت ۶۴ بایتی)',
                          'Undetectable on disk (fixed 64-byte opaque field)',
                        ),
                      ),
                      onTap: _setWipePinDialog,
                    ),
                    const Divider(),
                    SwitchListTile(
                      value: ctrl.store.prefs.biometricUnlockEnabled,
                      title: Text(ctrl.tr('باز کردن با بیومتریک', 'Biometric unlock')),
                      onChanged: (v) {
                        ctrl.store.prefs.biometricUnlockEnabled = v;
                        ctrl.store.save();
                        ctrl.refresh();
                      },
                    ),
                  ],
                ),
              ),
              EditorialSectionHeader(title: ctrl.tr('پاکسازی فوری', 'Danger Zone'), pal: pal),
              Card(
                margin: const EdgeInsets.symmetric(horizontal: 14),
                child: ListTile(
                  leading: Icon(Icons.delete_sweep_outlined, color: pal.danger),
                  title: Text(
                    ctrl.tr('صفرنویسی و نابودی کامل خزانه', 'Zero-Wipe & Destroy Vault'),
                    style: TextStyle(color: pal.danger, fontWeight: FontWeight.w600),
                  ),
                  onTap: () {
                    showDialog<void>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: Text(ctrl.tr('نابودی کامل؟', 'Destroy entire vault?')),
                        content: Text(
                          ctrl.tr(
                            'تمام کلیدها، مخاطبین، پیام‌ها و فایل‌ها به‌طور برگشت‌ناپذیر پاک می‌شوند.',
                            'All keys, contacts, messages, and media files will be permanently zero-wiped.',
                          ),
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx),
                            child: Text(ctrl.tr('لغو', 'Cancel')),
                          ),
                          FilledButton(
                            style: FilledButton.styleFrom(backgroundColor: pal.danger),
                            onPressed: () {
                              Navigator.pop(ctx);
                              ctrl.node.stop();
                              ctrl.store.executeEmergencyWipe();
                              ctrl.refresh();
                            },
                            child: Text(ctrl.tr('نابودی', 'Wipe Now')),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ],
    );

    if (widget.embedded) return Container(color: pal.side, child: body);
    return Scaffold(backgroundColor: pal.bg, body: SafeArea(child: body));
  }
}

/* ==================== APPEARANCE & LANGUAGE SETTINGS ==================== */

class AppearanceSettingsScreen extends StatelessWidget {
  final AppController ctrl;
  final VoidCallback onBack;
  final bool embedded;

  const AppearanceSettingsScreen({
    super.key,
    required this.ctrl,
    required this.onBack,
    this.embedded = false,
  });

  @override
  Widget build(BuildContext context) {
    final pal = ctrl.paletteFor(context);
    final prefs = ctrl.store.prefs;

    final body = Column(
      children: [
        EditorialSubHeader(
          pal: pal,
          title: ctrl.tr('گفتگوها و زبان', 'Chats & Language'),
          onBack: onBack,
        ),
        Expanded(
          child: ListView(
            children: [
              EditorialSectionHeader(title: ctrl.tr('زبان', 'Language'), pal: pal),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Row(
                  children: [
                    Expanded(
                      child: _LangCard(
                        pal: pal,
                        label: 'فارسی (RTL)',
                        selected: prefs.language == 'fa',
                        onTap: () {
                          prefs.language = 'fa';
                          ctrl.store.save();
                          ctrl.refresh();
                        },
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _LangCard(
                        pal: pal,
                        label: 'English (LTR)',
                        selected: prefs.language == 'en',
                        onTap: () {
                          prefs.language = 'en';
                          ctrl.store.save();
                          ctrl.refresh();
                        },
                      ),
                    ),
                  ],
                ),
              ),
              EditorialSectionHeader(title: ctrl.tr('پوسته', 'Theme'), pal: pal),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: GridView.count(
                  crossAxisCount: 2,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                  childAspectRatio: 1.55,
                  children: SottoThemes.allThemeIds.map((id) {
                    final preview = SottoThemes.get(
                      id == 'auto' ? 'light' : id,
                      accentHex: prefs.accentHex,
                    );
                    final selected = prefs.theme == id;
                    return InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () {
                        prefs.theme = id;
                        ctrl.store.save();
                        ctrl.refresh();
                      },
                      child: Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: preview.bg,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: selected ? pal.accent : pal.border,
                            width: selected ? 2 : 1,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // Mini bubble preview
                            Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: Container(
                                width: 46,
                                height: 11,
                                decoration: BoxDecoration(
                                  color: preview.bubbleOut,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                              ),
                            ),
                            const SizedBox(height: 5),
                            Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: Container(
                                width: 58,
                                height: 11,
                                decoration: BoxDecoration(
                                  color: preview.bubbleIn,
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(color: preview.border),
                                ),
                              ),
                            ),
                            const Spacer(),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    L10n.themeTitle(id, ctrl.lang),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: preview.text,
                                    ),
                                  ),
                                ),
                                if (selected)
                                  Icon(Icons.check_circle_rounded, size: 16, color: pal.accent),
                              ],
                            ),
                          ],
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ),
              EditorialSectionHeader(title: ctrl.tr('رنگ تأکید', 'Editorial Accent'), pal: pal),
              Card(
                margin: const EdgeInsets.symmetric(horizontal: 14),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: SottoThemes.accentHexes.map((hex) {
                      final color = Color(int.parse('FF${hex.substring(1)}', radix: 16));
                      final selected = prefs.accentHex.toUpperCase() == hex.toUpperCase();
                      return GestureDetector(
                        onTap: () {
                          prefs.accentHex = hex;
                          ctrl.store.save();
                          ctrl.refresh();
                        },
                        child: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: color,
                            shape: BoxShape.circle,
                            border: selected
                                ? Border.all(color: pal.text, width: 3)
                                : Border.all(color: pal.border),
                          ),
                          child: selected
                              ? const Icon(Icons.check, color: Colors.white, size: 17)
                              : null,
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ),
              EditorialSectionHeader(title: ctrl.tr('چیدمان', 'Layout'), pal: pal),
              Card(
                margin: const EdgeInsets.symmetric(horizontal: 14),
                child: Column(
                  children: [
                    ListTile(
                      title: Text(
                        ctrl.tr(
                          'گردی حباب پیام (${prefs.bubbleRadius})',
                          'Bubble corner radius (${prefs.bubbleRadius})',
                        ),
                        style: const TextStyle(fontSize: 13.5),
                      ),
                      subtitle: Slider(
                        min: 6,
                        max: 24,
                        value: prefs.bubbleRadius.toDouble().clamp(6, 24),
                        onChanged: (v) {
                          prefs.bubbleRadius = v.round();
                          ctrl.store.save();
                          ctrl.refresh();
                        },
                      ),
                    ),
                    const Divider(),
                    SwitchListTile(
                      value: prefs.compactMode,
                      title: Text(
                        ctrl.tr('حالت فشرده', 'Compact message spacing'),
                        style: const TextStyle(fontSize: 13.5),
                      ),
                      onChanged: (v) {
                        prefs.compactMode = v;
                        ctrl.store.save();
                        ctrl.refresh();
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ],
    );

    if (embedded) return Container(color: pal.side, child: body);
    return Scaffold(backgroundColor: pal.bg, body: SafeArea(child: body));
  }
}

class _LangCard extends StatelessWidget {
  final SottoPalette pal;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _LangCard({
    required this.pal,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: selected ? pal.accentSoft : pal.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? pal.accent : pal.border,
            width: selected ? 1.6 : 1,
          ),
        ),
        alignment: Alignment.center,
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: selected ? pal.accent : pal.text,
          ),
        ),
      ),
    );
  }
}

/* ==================== NETWORK & RELAYS SETTINGS ==================== */

class NetworkSettingsScreen extends StatefulWidget {
  final AppController ctrl;
  final VoidCallback onBack;
  final bool embedded;

  const NetworkSettingsScreen({
    super.key,
    required this.ctrl,
    required this.onBack,
    this.embedded = false,
  });

  @override
  State<NetworkSettingsScreen> createState() => _NetworkSettingsScreenState();
}

class _NetworkSettingsScreenState extends State<NetworkSettingsScreen> {
  late final TextEditingController _bridgeCtrl;
  late final TextEditingController _secretCtrl;
  late final TextEditingController _relaysCtrl;
  late final TextEditingController _manualCtrl;

  @override
  void initState() {
    super.initState();
    final p = widget.ctrl.store.prefs;
    _bridgeCtrl = TextEditingController(text: p.bridgeHost);
    _secretCtrl = TextEditingController(text: p.bridgeSecret);
    _relaysCtrl = TextEditingController(text: p.customRelays);
    _manualCtrl = TextEditingController(text: p.manualPublicAddress);
  }

  @override
  void dispose() {
    _bridgeCtrl.dispose();
    _secretCtrl.dispose();
    _relaysCtrl.dispose();
    _manualCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.ctrl;
    final pal = ctrl.paletteFor(context);
    final prefs = ctrl.store.prefs;
    final probe = ctrl.node.lastProbe;

    final body = Column(
      children: [
        EditorialSubHeader(
          pal: pal,
          title: ctrl.tr('شبکه و رله‌ها', 'Network & Relays'),
          onBack: widget.onBack,
          trailing: IconButton(
            onPressed: () async {
              await ctrl.node.refreshProbe();
              if (mounted) setState(() {});
            },
            icon: Icon(Icons.refresh_rounded, color: pal.text, size: 20),
          ),
        ),
        Expanded(
          child: ListView(
            children: [
              EditorialSectionHeader(title: ctrl.tr('وضعیت فعلی', 'Live Status'), pal: pal),
              Card(
                margin: const EdgeInsets.symmetric(horizontal: 14),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('TCP Port: ${ctrl.node.listenPort}  •  UDP Port: ${ctrl.node.dht.localUdpPort}',
                          style: const TextStyle(fontSize: 12.5)),
                      const SizedBox(height: 4),
                      Text('LAN: ${probe.lanIPv4.isEmpty ? "-" : probe.lanIPv4.join(", ")}',
                          style: const TextStyle(fontSize: 12.5)),
                      const SizedBox(height: 4),
                      Text(
                        'DHT Nodes: ${ctrl.node.dht.dhtNodeCount} (swarm: ${ctrl.node.dht.sottoSwarmCount}, punches: ${ctrl.node.dht.punchesFired})',
                        style: const TextStyle(fontSize: 12.5),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'External UDP: ${ctrl.node.dht.externalIp.isEmpty ? "-" : "${ctrl.node.dht.externalIp}:${ctrl.node.dht.externalPort}"} • ${ctrl.node.dht.natTypeLabel}',
                        style: const TextStyle(fontSize: 12.5),
                      ),
                      const SizedBox(height: 4),
                      Text('Blind Relays: ${ctrl.node.relay.connectedCount} / ${ctrl.node.relay.totalCount}',
                          style: const TextStyle(fontSize: 12.5)),
                      const SizedBox(height: 4),
                      Text('Personal Bridge: ${ctrl.node.bridgeStatus}',
                          style: const TextStyle(fontSize: 12.5)),
                    ],
                  ),
                ),
              ),
              EditorialSectionHeader(title: ctrl.tr('مسیرهای پشتیبان', 'Fallback Paths'), pal: pal),
              Card(
                margin: const EdgeInsets.symmetric(horizontal: 14),
                child: Column(
                  children: [
                    SwitchListTile(
                      value: prefs.blindRelaysEnabled,
                      title: Text(ctrl.tr('رله‌های کور غیرمتمرکز (WSS 443)', 'Zero-Knowledge Blind Relays'),
                          style: const TextStyle(fontSize: 13.5)),
                      onChanged: (v) {
                        prefs.blindRelaysEnabled = v;
                        ctrl.store.save();
                        ctrl.node.reconfigureRelays();
                        ctrl.refresh();
                      },
                    ),
                    const Divider(),
                    SwitchListTile(
                      value: prefs.dhtEnabled,
                      title: Text(ctrl.tr('شبکه DHT غیرمتمرکز', 'Mainline DHT P2P Discovery'),
                          style: const TextStyle(fontSize: 13.5)),
                      onChanged: (v) {
                        prefs.dhtEnabled = v;
                        ctrl.store.save();
                        ctrl.node.reconfigureDht();
                        ctrl.refresh();
                      },
                    ),
                    const Divider(),
                    SwitchListTile(
                      value: prefs.friendMeshEnabled,
                      title: Text(ctrl.tr('مش کور با کمک دوستان', 'Friend-Assisted Blind Mesh'),
                          style: const TextStyle(fontSize: 13.5)),
                      onChanged: (v) {
                        prefs.friendMeshEnabled = v;
                        ctrl.store.save();
                        ctrl.refresh();
                      },
                    ),
                    const Divider(),
                    SwitchListTile(
                      value: prefs.allowPrivateTunnel,
                      title: Text(ctrl.tr('اجازه تونل خصوصی (Tailscale / WG)', 'Allow private VPN/Tailscale'),
                          style: const TextStyle(fontSize: 13.5)),
                      onChanged: (v) {
                        prefs.allowPrivateTunnel = v;
                        ctrl.store.save();
                        ctrl.node.refreshProbe();
                        ctrl.refresh();
                      },
                    ),
                  ],
                ),
              ),
              EditorialSectionHeader(title: ctrl.tr('گره شخصی (SottoBridge)', 'Personal Bridge'), pal: pal),
              Card(
                margin: const EdgeInsets.symmetric(horizontal: 14),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    children: [
                      TextField(
                        controller: _bridgeCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Bridge Host:Port',
                          hintText: 'my-node.example.com:48295',
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _secretCtrl,
                        obscureText: true,
                        decoration: InputDecoration(
                          labelText: ctrl.tr('رمز مشترک (اختیاری)', 'Shared Secret (optional)'),
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _relaysCtrl,
                        decoration: InputDecoration(
                          labelText: ctrl.tr('رله‌های WSS دلخواه (CSV)', 'Custom WSS Relays (CSV)'),
                          hintText: 'wss://relay.example.com',
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _manualCtrl,
                        decoration: InputDecoration(
                          labelText: ctrl.tr('آدرس عمومی دستی', 'Manual Public Address'),
                        ),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: pal.accent,
                            foregroundColor: pal.onAccent,
                          ),
                          onPressed: () {
                            prefs.bridgeHost = _bridgeCtrl.text.trim();
                            prefs.bridgeSecret = _secretCtrl.text.trim();
                            prefs.customRelays = _relaysCtrl.text.trim();
                            prefs.manualPublicAddress = _manualCtrl.text.trim();
                            ctrl.store.save();
                            ctrl.node.reconfigureRelays();
                            ctrl.node.reconnectBridge();
                            ctrl.refresh();
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(ctrl.tr('تنظیمات شبکه اعمال شد', 'Network settings saved'))),
                            );
                          },
                          child: Text(ctrl.tr('ذخیره و اتصال مجدد', 'Save & Reconnect')),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ],
    );

    if (widget.embedded) return Container(color: pal.side, child: body);
    return Scaffold(backgroundColor: pal.bg, body: SafeArea(child: body));
  }
}

/* ==================== ABOUT & SELF-TESTS ==================== */

class AboutScreen extends StatefulWidget {
  final AppController ctrl;
  final VoidCallback onBack;
  final bool embedded;

  const AboutScreen({
    super.key,
    required this.ctrl,
    required this.onBack,
    this.embedded = false,
  });

  @override
  State<AboutScreen> createState() => _AboutScreenState();
}

class _AboutScreenState extends State<AboutScreen> {
  static const String _repoUrl = 'https://github.com/ParshanRa/Sotto-Messenger';
  static const String _tonAddr = 'UQCRbvpLHdzU-xRklhdr8LOozGod1-9svUFxP2TRK5rElRJN';
  static const String _currentVer = AppUpdater.currentVersion;

  List<SelfTestItem>? _results;
  bool _running = false;
  bool _checkingUpd = false;
  bool _downloadingUpd = false;
  double _downloadProgress = 0;
  String? _updStatus;
  bool _updErr = false;
  ReleaseInfo? _availableRelease;

  Future<void> _runTests() async {
    setState(() => _running = true);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final res = SottoSelfTests.runAll();
    if (!mounted) return;
    setState(() {
      _results = res;
      _running = false;
    });
  }

  Future<void> _checkUpdates() async {
    final ctrl = widget.ctrl;
    setState(() {
      _checkingUpd = true;
      _updErr = false;
      _availableRelease = null;
      _updStatus = ctrl.tr('در حال بررسی گیت‌هاب...', 'Checking GitHub...');
    });
    try {
      final rel = await AppUpdater.checkForUpdate(
        currentVer: _currentVer,
        manual: true,
      );
      if (!mounted) return;
      if (rel != null) {
        setState(() {
          _checkingUpd = false;
          _availableRelease = rel;
          _updStatus = ctrl.tr(
            'نسخهٔ جدید ${rel.tagName} موجود است!',
            'New version ${rel.tagName} is available!',
          );
        });
      } else {
        setState(() {
          _checkingUpd = false;
          _updStatus = ctrl.tr(
            'برنامه به‌روز است (نسخهٔ $_currentVer) ✓',
            'You are on the latest version (v$_currentVer) ✓',
          );
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _checkingUpd = false;
        _updErr = true;
        _updStatus = ctrl.tr('خطا در اتصال به گیت‌هاب.', 'Could not reach GitHub.');
      });
    }
  }

  Future<void> _downloadAndInstallUpdate() async {
    final rel = _availableRelease;
    if (rel == null || _downloadingUpd) return;
    final ctrl = widget.ctrl;
    setState(() {
      _downloadingUpd = true;
      _downloadProgress = 0;
      _updErr = false;
      _updStatus = ctrl.tr(
        'در حال دانلود و بررسی اصالت SHA256SUMS...',
        'Downloading & verifying SHA256SUMS...',
      );
    });
    try {
      final saveDir = Directory('${Directory.systemTemp.path}${Platform.pathSeparator}sotto_updates');
      final verified = await AppUpdater.downloadAndVerify(
        release: rel,
        saveDir: saveDir,
        onProgress: (p) {
          if (mounted) setState(() => _downloadProgress = p);
        },
      );
      final msg = await AppUpdater.launchVerifiedInstaller(
        verified,
        isFa: ctrl.lang == 'fa',
      );
      if (!mounted) return;
      setState(() {
        _downloadingUpd = false;
        _updErr = false;
        _updStatus = msg;
      });
    } on UpdateIntegrityException catch (e) {
      if (!mounted) return;
      setState(() {
        _downloadingUpd = false;
        _updErr = true;
        _updStatus = ctrl.tr(
          'هشدار امنیتی: هش SHA-256 فایل مطابقت ندارد! نصب متوقف شد.\n$e',
          'Security warning: SHA-256 mismatch! Installation aborted.\n$e',
        );
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloadingUpd = false;
        _updErr = true;
        _updStatus = ctrl.tr('خطا در دانلود به‌روزرسانی: $e', 'Update download failed: $e');
      });
    }
  }

  void _copy(String text, String msg) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.ctrl;
    final pal = ctrl.paletteFor(context);

    final body = Column(
      children: [
        EditorialSubHeader(
          pal: pal,
          title: ctrl.tr('دربارهٔ برنامه', 'About App'),
          onBack: widget.onBack,
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Center(child: SottoBrandMark(pal: pal, size: 74)),
              const SizedBox(height: 12),
              Text(
                ctrl.tr('سوتو', 'Sotto Messenger'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: pal.text),
              ),
              const SizedBox(height: 3),
              Text(
                ctrl.tr('نسخهٔ $_currentVer', 'Version $_currentVer'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: pal.muted),
              ),
              const SizedBox(height: 10),
              Text(
                ctrl.tr(
                  'پیام‌رسان مستقیم، بدون سرور مرکزی و رمزنگاری‌شدهٔ سرتاسری برای ارسال امن پیام، تصویر، صدا و تماس.',
                  'Direct, serverless, end-to-end encrypted messenger for private messages, photos, voice notes, and calls.',
                ),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, height: 1.6, color: pal.muted),
              ),
              const SizedBox(height: 16),

              // GitHub Repository Card
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(13),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        ctrl.tr('مخزن گیت‌هاب', 'GitHub Repository'),
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: pal.text),
                      ),
                      const SizedBox(height: 4),
                      Directionality(
                        textDirection: TextDirection.ltr,
                        child: SelectableText(
                          _repoUrl,
                          style: TextStyle(fontSize: 11.5, color: pal.accent),
                        ),
                      ),
                      const SizedBox(height: 8),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: pal.accent,
                          foregroundColor: pal.onAccent,
                        ),
                        onPressed: () => _copy(
                          _repoUrl,
                          ctrl.tr('لینک گیت‌هاب کپی شد ✓', 'GitHub link copied ✓'),
                        ),
                        icon: const Icon(Icons.copy_rounded, size: 15),
                        label: Text(ctrl.tr('کپی لینک', 'Copy Link')),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),

              // TON Donation Card
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(13),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        ctrl.tr('حمایت از توسعه (شبکهٔ TON)', 'Support Development (TON Network)'),
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: pal.text),
                      ),
                      const SizedBox(height: 4),
                      Directionality(
                        textDirection: TextDirection.ltr,
                        child: SelectableText(
                          _tonAddr,
                          style: TextStyle(fontSize: 11, color: pal.muted),
                        ),
                      ),
                      const SizedBox(height: 8),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: pal.accent,
                          foregroundColor: pal.onAccent,
                        ),
                        onPressed: () => _copy(
                          _tonAddr,
                          ctrl.tr('آدرس ولت TON کپی شد ✓', 'TON wallet address copied ✓'),
                        ),
                        icon: const Icon(Icons.account_balance_wallet_outlined, size: 15),
                        label: Text(ctrl.tr('کپی آدرس ولت', 'Copy Wallet Address')),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),

              // In-App GitHub Updater Card
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(13),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        ctrl.tr('به‌روزرسانی برنامه', 'App Updates'),
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: pal.text),
                      ),
                      const SizedBox(height: 6),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        value: ctrl.store.prefs.autoUpdateEnabled,
                        title: Text(
                          ctrl.tr('آپدیت خودکار', 'Auto-Update'),
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: pal.text),
                        ),
                        subtitle: Text(
                          ctrl.tr(
                            'بررسی، دانلود، تأیید SHA256SUMS و اجرای نصاب داخلی به‌صورت خودکار',
                            'Automatically check, download, verify SHA256SUMS, and launch in-app installer',
                          ),
                          style: TextStyle(fontSize: 11.5, color: pal.muted),
                        ),
                        onChanged: (v) {
                          ctrl.store.prefs.autoUpdateEnabled = v;
                          ctrl.store.save();
                          ctrl.refresh();
                        },
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _updStatus ??
                            ctrl.tr(
                              'نسخهٔ فعلی: $_currentVer — بررسی مستقیم از گیت‌هاب',
                              'Current version: $_currentVer — check directly from GitHub',
                            ),
                        style: TextStyle(
                          fontSize: 12,
                          color: _updErr ? pal.danger : pal.muted,
                        ),
                      ),
                      if (_availableRelease != null && _availableRelease!.releaseNotes.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: pal.card,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: pal.border),
                          ),
                          child: Text(
                            _availableRelease!.releaseNotes,
                            maxLines: 6,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11.5, color: pal.text, height: 1.5),
                          ),
                        ),
                      ],
                      if (_downloadingUpd) ...[
                        const SizedBox(height: 8),
                        LinearProgressIndicator(
                          value: _downloadProgress > 0 ? _downloadProgress : null,
                          color: pal.accent,
                        ),
                      ],
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OutlinedButton.icon(
                            onPressed: (_checkingUpd || _downloadingUpd) ? null : _checkUpdates,
                            icon: _checkingUpd
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  )
                                : const Icon(Icons.refresh_rounded, size: 15),
                            label: Text(ctrl.tr('بررسی به‌روزرسانی', 'Check for Updates')),
                          ),
                          if (_availableRelease != null) ...[
                            FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: pal.accent,
                                foregroundColor: pal.onAccent,
                              ),
                              onPressed: _downloadingUpd ? null : _downloadAndInstallUpdate,
                              icon: const Icon(Icons.verified_user_outlined, size: 15),
                              label: Text(
                                ctrl.tr('دانلود و نصب (با تأیید SHA-256)', 'Download & Install (SHA-256)'),
                              ),
                            ),
                            TextButton(
                              onPressed: _downloadingUpd
                                  ? null
                                  : () {
                                      ctrl.store.prefs.remindUpdateAfterSec =
                                          (DateTime.now().millisecondsSinceEpoch ~/ 1000) + 86400;
                                      ctrl.store.save();
                                      setState(() => _availableRelease = null);
                                    },
                              child: Text(ctrl.tr('بعداً یادآوری کن', 'Remind Later')),
                            ),
                            TextButton(
                              onPressed: _downloadingUpd
                                  ? null
                                  : () {
                                      ctrl.store.prefs.dismissedUpdateTag =
                                          _availableRelease!.tagName;
                                      ctrl.store.save();
                                      setState(() => _availableRelease = null);
                                    },
                              child: Text(ctrl.tr('رد کردن این نسخه', 'Skip Version')),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),

              // Cryptographic Self-Tests
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 13),
                ),
                onPressed: _running ? null : _runTests,
                icon: _running
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.verified_outlined, size: 18),
                label: Text(
                  ctrl.tr(
                    'خودآزمایی رمزنگاری (RFC / NIST)',
                    'Run Cryptographic Self-Tests',
                  ),
                ),
              ),
              if (_results != null) ...[
                const SizedBox(height: 12),
                Card(
                  child: Column(
                    children: _results!.map((item) {
                      return ListTile(
                        dense: true,
                        leading: Icon(
                          item.passed ? Icons.check_circle_rounded : Icons.error_rounded,
                          color: item.passed ? pal.accent : pal.danger,
                          size: 18,
                        ),
                        title: Text(item.name, style: const TextStyle(fontSize: 12.5)),
                        trailing: Text(
                          item.detail,
                          style: TextStyle(
                            fontSize: 11,
                            color: item.passed ? pal.accent : pal.danger,
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );

    if (widget.embedded) return Container(color: pal.side, child: body);
    return Scaffold(backgroundColor: pal.bg, body: SafeArea(child: body));
  }
}
