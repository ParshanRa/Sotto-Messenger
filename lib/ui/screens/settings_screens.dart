import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../../crypto/self_tests.dart';
import '../app_controller.dart';
import '../l10n.dart';
import '../sotto_theme.dart';
import '../widgets/common_widgets.dart';

/* ==================== PRIVACY & LOCK SETTINGS ==================== */

class PrivacySettingsScreen extends StatefulWidget {
  final AppController ctrl;
  final VoidCallback onBack;

  const PrivacySettingsScreen({
    super.key,
    required this.ctrl,
    required this.onBack,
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
                'وارد کردن این رمز روی صفحه قفل، بدون هیچ پیام تأییدی کل خزانه را صفرنویسی و نابود می‌کند.',
                'Entering this PIN on the lock screen silently zero-wipes the entire vault with zero confirmation. On disk it is indistinguishable from random bytes.',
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
                labelText: widget.ctrl.tr('رمز نابودی جدید (حداقل ۴ رقم)', 'New Wipe PIN (min 4 chars)'),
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

    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        leading: BackButton(onPressed: widget.onBack),
        title: Text(ctrl.tr('حریم خصوصی و قفل', 'Privacy & Lock')),
      ),
      body: ListView(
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
        ],
      ),
    );
  }
}

/* ==================== APPEARANCE & LANGUAGE SETTINGS ==================== */

class AppearanceSettingsScreen extends StatelessWidget {
  final AppController ctrl;
  final VoidCallback onBack;

  const AppearanceSettingsScreen({
    super.key,
    required this.ctrl,
    required this.onBack,
  });

  @override
  Widget build(BuildContext context) {
    final pal = ctrl.paletteFor(context);
    final prefs = ctrl.store.prefs;

    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        leading: BackButton(onPressed: onBack),
        title: Text(ctrl.tr('ظاهر و زبان', 'Appearance & Language')),
      ),
      body: ListView(
        children: [
          EditorialSectionHeader(title: ctrl.tr('زبان', 'Language'), pal: pal),
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 14),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Expanded(
                    child: ChoiceChip(
                      label: const Center(child: Text('English (LTR)')),
                      selected: prefs.language == 'en',
                      onSelected: (_) {
                        prefs.language = 'en';
                        ctrl.store.save();
                        ctrl.refresh();
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ChoiceChip(
                      label: const Center(child: Text('فارسی (RTL)')),
                      selected: prefs.language == 'fa',
                      onSelected: (_) {
                        prefs.language = 'fa';
                        ctrl.store.save();
                        ctrl.refresh();
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
          EditorialSectionHeader(title: ctrl.tr('پوسته', 'Theme'), pal: pal),
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 14),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: SottoThemes.allThemeIds.map((id) {
                  return ChoiceChip(
                    label: Text(L10n.themeTitle(id, ctrl.lang)),
                    selected: prefs.theme == id,
                    onSelected: (_) {
                      prefs.theme = id;
                      ctrl.store.save();
                      ctrl.refresh();
                    },
                  );
                }).toList(),
              ),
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
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                        border: selected
                            ? Border.all(color: pal.text, width: 3)
                            : Border.all(color: pal.border),
                      ),
                      child: selected
                          ? const Icon(Icons.check, color: Colors.white, size: 18)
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
                  ),
                  subtitle: Slider(
                    min: 4,
                    max: 24,
                    value: prefs.bubbleRadius.toDouble().clamp(4, 24),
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
                  title: Text(ctrl.tr('حالت فشرده', 'Compact message spacing')),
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
    );
  }
}

/* ==================== NETWORK & RELAYS SETTINGS ==================== */

class NetworkSettingsScreen extends StatefulWidget {
  final AppController ctrl;
  final VoidCallback onBack;

  const NetworkSettingsScreen({
    super.key,
    required this.ctrl,
    required this.onBack,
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

    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        leading: BackButton(onPressed: widget.onBack),
        title: Text(ctrl.tr('شبکه و رله‌ها', 'Network & Relays')),
        actions: [
          IconButton(
            onPressed: () async {
              await ctrl.node.refreshProbe();
              setState(() {});
            },
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: ListView(
        children: [
          EditorialSectionHeader(title: ctrl.tr('وضعیت فعلی', 'Live Status'), pal: pal),
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 14),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('TCP Port: ${ctrl.node.listenPort}  •  UDP Port: ${ctrl.node.dht.localUdpPort}'),
                  const SizedBox(height: 4),
                  Text('LAN: ${probe.lanIPv4.isEmpty ? "-" : probe.lanIPv4.join(", ")}'),
                  const SizedBox(height: 4),
                  Text(
                    'DHT Nodes: ${ctrl.node.dht.dhtNodeCount} (swarm: ${ctrl.node.dht.sottoSwarmCount}, punches: ${ctrl.node.dht.punchesFired})',
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'External UDP: ${ctrl.node.dht.externalIp.isEmpty ? "-" : "${ctrl.node.dht.externalIp}:${ctrl.node.dht.externalPort}"} • ${ctrl.node.dht.natTypeLabel}',
                  ),
                  const SizedBox(height: 4),
                  Text('Blind Relays: ${ctrl.node.relay.connectedCount} / ${ctrl.node.relay.totalCount}'),
                  const SizedBox(height: 4),
                  Text('Personal Bridge: ${ctrl.node.bridgeStatus}'),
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
                  title: Text(ctrl.tr('رله‌های کور غیرمتمرکز (WSS 443)', 'Zero-Knowledge Blind Relays')),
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
                  title: Text(ctrl.tr('شبکه DHT غیرمتمرکز', 'Mainline DHT P2P Discovery')),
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
                  title: Text(ctrl.tr('مش کور با کمک دوستان', 'Friend-Assisted Blind Mesh')),
                  onChanged: (v) {
                    prefs.friendMeshEnabled = v;
                    ctrl.store.save();
                    ctrl.refresh();
                  },
                ),
                const Divider(),
                SwitchListTile(
                  value: prefs.allowPrivateTunnel,
                  title: Text(ctrl.tr('اجازه تونل خصوصی (Tailscale / WG)', 'Allow private VPN/Tailscale')),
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
    );
  }
}

/* ==================== ABOUT & SELF-TESTS ==================== */

class AboutScreen extends StatefulWidget {
  final AppController ctrl;
  final VoidCallback onBack;

  const AboutScreen({super.key, required this.ctrl, required this.onBack});

  @override
  State<AboutScreen> createState() => _AboutScreenState();
}

class _AboutScreenState extends State<AboutScreen> {
  static const String _repoUrl = 'https://github.com/ParshanRa/Sotto-Messenger';
  static const String _tonAddr = 'UQCRbvpLHdzU-xRklhdr8LOozGod1-9svUFxP2TRK5rElRJN';
  static const String _currentVer = '1.0.0';

  List<SelfTestItem>? _results;
  bool _running = false;
  bool _checkingUpd = false;
  String? _updStatus;
  bool _updErr = false;
  String? _updDownloadUrl;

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

  static int _cmpSemver(String a, String b) {
    final pa = a.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final pb = b.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final n = pa.length > pb.length ? pa.length : pb.length;
    for (var i = 0; i < n; i++) {
      final va = i < pa.length ? pa[i] : 0;
      final vb = i < pb.length ? pb[i] : 0;
      if (va != vb) return va > vb ? 1 : -1;
    }
    return 0;
  }

  Future<void> _checkUpdates() async {
    final ctrl = widget.ctrl;
    setState(() {
      _checkingUpd = true;
      _updErr = false;
      _updDownloadUrl = null;
      _updStatus = ctrl.tr('در حال بررسی گیت‌هاب...', 'Checking GitHub...');
    });
    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.getUrl(
        Uri.parse('https://api.github.com/repos/ParshanRa/Sotto-Messenger/releases/latest'),
      );
      req.headers.set('User-Agent', 'Sotto-Messenger/$_currentVer');
      req.headers.set('Accept', 'application/vnd.github+json');
      final resp = await req.close().timeout(const Duration(seconds: 10));
      final body = await resp.transform(utf8.decoder).join();
      if (resp.statusCode != 200) throw Exception('HTTP ${resp.statusCode}');
      final obj = jsonDecode(body) as Map<String, dynamic>;
      final tag = ((obj['tag_name'] as String?) ?? '').trim();
      final clean = tag.replaceFirst(RegExp(r'^[vV]'), '');
      final htmlUrl = (obj['html_url'] as String?) ?? '$_repoUrl/releases/latest';
      String dlUrl = htmlUrl;
      final assets = (obj['assets'] as List?) ?? const [];
      for (final a in assets) {
        if (a is Map) {
          final name = (a['name'] as String?) ?? '';
          final url = (a['browser_download_url'] as String?) ?? '';
          if (Platform.isAndroid && name == 'Sotto-arm64-v8a.apk' && url.isNotEmpty) {
            dlUrl = url;
            break;
          } else if (Platform.isWindows && (name == 'Sotto-windows-x64.zip' || name == 'Sotto-win-x64.exe') && url.isNotEmpty) {
            dlUrl = url;
            break;
          } else if (Platform.isLinux && (name == 'Sotto-linux-x64.tar.gz' || name == 'Sotto-linux.tar.gz') && url.isNotEmpty) {
            dlUrl = url;
            break;
          }
        }
      }
      if (!mounted) return;
      if (_cmpSemver(clean, _currentVer) > 0) {
        setState(() {
          _checkingUpd = false;
          _updStatus = ctrl.tr('نسخهٔ جدید $tag موجود است!', 'New version $tag is available!');
          _updDownloadUrl = dlUrl;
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
    } finally {
      client.close(force: true);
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

    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        leading: BackButton(onPressed: widget.onBack),
        title: Text(ctrl.tr('دربارهٔ برنامه', 'About App')),
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Center(child: SottoBrandMark(pal: pal, size: 78)),
          const SizedBox(height: 14),
          Text(
            ctrl.tr('سوتو', 'Sotto Messenger'),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700, color: pal.text),
          ),
          const SizedBox(height: 4),
          Text(
            ctrl.tr('نسخهٔ $_currentVer', 'Version $_currentVer'),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12.5, color: pal.muted),
          ),
          const SizedBox(height: 12),
          Text(
            ctrl.tr(
              'پیام‌رسان مستقیم، بدون سرور مرکزی و رمزنگاری‌شدهٔ سرتاسری برای ارسال امن پیام، تصویر، صدا و تماس.',
              'Direct, serverless, end-to-end encrypted messenger for private messages, photos, voice notes, and calls.',
            ),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13.5, height: 1.65, color: pal.muted),
          ),
          const SizedBox(height: 20),

          // GitHub Repository Card
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    ctrl.tr('مخزن گیت‌هاب', 'GitHub Repository'),
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: pal.text),
                  ),
                  const SizedBox(height: 4),
                  Directionality(
                    textDirection: TextDirection.ltr,
                    child: SelectableText(
                      _repoUrl,
                      style: TextStyle(fontSize: 12, color: pal.accent),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    children: [
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: pal.accent,
                          foregroundColor: pal.onAccent,
                        ),
                        onPressed: () => _copy(
                          _repoUrl,
                          ctrl.tr('لینک گیت‌هاب کپی شد ✓', 'GitHub link copied ✓'),
                        ),
                        icon: const Icon(Icons.copy_rounded, size: 16),
                        label: Text(ctrl.tr('کپی لینک', 'Copy Link')),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),

          // TON Donation Card
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    ctrl.tr('حمایت از توسعه (شبکهٔ TON)', 'Support Development (TON Network)'),
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: pal.text),
                  ),
                  const SizedBox(height: 4),
                  Directionality(
                    textDirection: TextDirection.ltr,
                    child: SelectableText(
                      _tonAddr,
                      style: TextStyle(fontSize: 11.5, color: pal.muted),
                    ),
                  ),
                  const SizedBox(height: 10),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: pal.accent,
                      foregroundColor: pal.onAccent,
                    ),
                    onPressed: () => _copy(
                      _tonAddr,
                      ctrl.tr('آدرس ولت TON کپی شد ✓', 'TON wallet address copied ✓'),
                    ),
                    icon: const Icon(Icons.account_balance_wallet_outlined, size: 16),
                    label: Text(ctrl.tr('کپی آدرس ولت', 'Copy Wallet Address')),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),

          // In-App GitHub Updater Card
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    ctrl.tr('به‌روزرسانی برنامه', 'App Updates'),
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: pal.text),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _updStatus ??
                        ctrl.tr(
                          'نسخهٔ فعلی: $_currentVer — بررسی مستقیم از گیت‌هاب',
                          'Current version: $_currentVer — check directly from GitHub',
                        ),
                    style: TextStyle(
                      fontSize: 12.5,
                      color: _updErr ? pal.danger : pal.muted,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: _checkingUpd ? null : _checkUpdates,
                        icon: _checkingUpd
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.refresh_rounded, size: 16),
                        label: Text(ctrl.tr('بررسی به‌روزرسانی', 'Check for Updates')),
                      ),
                      if (_updDownloadUrl != null)
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: pal.accent,
                            foregroundColor: pal.onAccent,
                          ),
                          onPressed: () => _copy(
                            _updDownloadUrl!,
                            ctrl.tr('لینک دانلود کپی شد ✓', 'Download link copied ✓'),
                          ),
                          icon: const Icon(Icons.download_rounded, size: 16),
                          label: Text(ctrl.tr('کپی لینک دانلود', 'Copy Download Link')),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),

          // Cryptographic Self-Tests
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
            onPressed: _running ? null : _runTests,
            icon: _running
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.verified_outlined),
            label: Text(
              ctrl.tr(
                'اجرای خودآزمایی رمزنگاری (RFC / NIST)',
                'Run Cryptographic Self-Tests (RFC / NIST)',
              ),
            ),
          ),
          if (_results != null) ...[
            const SizedBox(height: 16),
            Card(
              child: Column(
                children: _results!.map((item) {
                  return ListTile(
                    dense: true,
                    leading: Icon(
                      item.passed ? Icons.check_circle_rounded : Icons.error_rounded,
                      color: item.passed ? pal.accent : pal.danger,
                      size: 20,
                    ),
                    title: Text(item.name, style: const TextStyle(fontSize: 13)),
                    trailing: Text(
                      item.detail,
                      style: TextStyle(
                        fontSize: 11.5,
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
    );
  }
}
