import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../../crypto/acoustic_chime.dart';
import '../../crypto/sotto_id.dart';
import '../../data/models.dart';
import '../app_controller.dart';
import '../widgets/common_widgets.dart';

class ConnectHubSheet extends StatefulWidget {
  final AppController ctrl;
  final void Function(ContactRecord contact) onConnected;

  const ConnectHubSheet({
    super.key,
    required this.ctrl,
    required this.onConnected,
  });

  @override
  State<ConnectHubSheet> createState() => _ConnectHubSheetState();
}

class _ConnectHubSheetState extends State<ConnectHubSheet>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  final _addrCtrl = TextEditingController();
  late String _myInviteId;
  late String _myCardWire;
  bool _busy = false;
  String _status = '';
  int _chimeBytes = 0;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 4, vsync: this);
    _regenerate();
    widget.ctrl.node.triggerDiscoveryBurst();
  }

  void _regenerate() {
    _myInviteId = widget.ctrl.node.generateOneTimeInviteId();
    _myCardWire = widget.ctrl.node.exportMyContactCard();
    try {
      if (_myInviteId.length <= 120) {
        _chimeBytes = AcousticChime.encodeToWav(_myInviteId).length;
      } else {
        _chimeBytes = 0;
      }
    } catch (_) {
      _chimeBytes = 0;
    }
  }

  @override
  void dispose() {
    _tabs.dispose();
    _addrCtrl.dispose();
    super.dispose();
  }

  Future<void> _connect(String raw) async {
    setState(() {
      _busy = true;
      _status = widget.ctrl.tr('در حال اتصال...', 'Connecting...');
    });
    try {
      final c = await widget.ctrl.node.connectByAddress(raw);
      if (!mounted) return;
      Navigator.of(context).pop();
      widget.onConnected(c);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = '$e';
      });
    }
  }

  void _copy(String value, String label) {
    Clipboard.setData(ClipboardData(text: value));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(widget.ctrl.tr('$label کپی شد', '$label copied')),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.ctrl;
    final pal = ctrl.paletteFor(context);
    final nearby = ctrl.node.nearbyPeers;

    return Container(
      height: MediaQuery.sizeOf(context).height * 0.82,
      decoration: BoxDecoration(
        color: pal.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Column(
        children: [
          const SizedBox(height: 10),
          Container(
            width: 38,
            height: 4,
            decoration: BoxDecoration(
              color: pal.border,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 12, 6),
            child: Row(
              children: [
                Text(
                  ctrl.tr('افزودن مخاطب', 'Add Contact'),
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: pal.text,
                  ),
                ),
                const Spacer(),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
          ),
          TabBar(
            controller: _tabs,
            labelColor: pal.accent,
            unselectedLabelColor: pal.muted,
            indicatorColor: pal.accent,
            isScrollable: true,
            tabs: [
              Tab(text: ctrl.tr('کد من', 'My Invite')),
              Tab(text: ctrl.tr('اتصال', 'Connect')),
              Tab(text: ctrl.tr('رادار محلی', 'Nearby')),
              Tab(text: ctrl.tr('نغمه صوتی', 'Sound Chime')),
            ],
          ),
          const Divider(),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                // Tab 1: Share My One-Time Invite & QR
                SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    children: [
                      SottoQrWidget(
                        data: _myInviteId,
                        size: 200,
                        foreground: const Color(0xFF171512),
                      ),
                      const SizedBox(height: 16),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: pal.card,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: pal.border),
                        ),
                        child: SelectableText(
                          _myInviteId,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontFamily: 'monospace',
                            color: pal.text,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        ctrl.tr(
                          'شناسه یک‌بارمصرف ۱۲۸ بیتی متصل به کلید عمومی (ضد MITM)',
                          '128-bit one-time burn token bound to your public key (anti-MITM)',
                        ),
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 11.5, color: pal.muted),
                      ),
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        alignment: WrapAlignment.center,
                        children: [
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: pal.accent,
                              foregroundColor: pal.onAccent,
                            ),
                            onPressed: () => _copy(_myInviteId, 'SOT-ID'),
                            icon: const Icon(Icons.copy_rounded, size: 17),
                            label: Text(ctrl.tr('کپی SOT-ID', 'Copy SOT-ID')),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => _copy(
                              _myCardWire,
                              ctrl.tr('کارت تماس', 'Contact Card'),
                            ),
                            icon: const Icon(Icons.badge_outlined, size: 17),
                            label: Text(
                              ctrl.tr('کپی کارت امضاشده', 'Copy Signed Card'),
                            ),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => setState(_regenerate),
                            icon: const Icon(Icons.refresh_rounded, size: 17),
                            label: Text(ctrl.tr('تولید جدید', 'Regenerate')),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),

                // Tab 2: Connect by SOT-ID / Contact Card / IP
                SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        ctrl.tr(
                          'شناسه SOT-ID، کارت امضاشده (~L4:...) یا آدرس مستقیم IP:Port را وارد کنید:',
                          'Paste a SOT-ID, signed contact card (~L4:...), or direct IP:Port address:',
                        ),
                        style: TextStyle(fontSize: 13, color: pal.muted),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _addrCtrl,
                        minLines: 2,
                        maxLines: 5,
                        decoration: InputDecoration(
                          hintText: 'SOT-... / ~L4:... / 192.168.1.25:48291',
                          suffixIcon: IconButton(
                            onPressed: () async {
                              final data = await Clipboard.getData('text/plain');
                              if (data?.text != null) {
                                _addrCtrl.text = data!.text!;
                              }
                            },
                            icon: const Icon(Icons.content_paste_rounded),
                          ),
                        ),
                      ),
                      if (_status.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Text(
                          _status,
                          style: TextStyle(fontSize: 12.5, color: pal.danger),
                        ),
                      ],
                      const SizedBox(height: 14),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: pal.accent,
                          foregroundColor: pal.onAccent,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                        ),
                        onPressed: _busy ? null : () => _connect(_addrCtrl.text),
                        icon: _busy
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.link_rounded),
                        label: Text(ctrl.tr('اتصال و افزودن', 'Connect & Add')),
                      ),
                      const SizedBox(height: 14),
                      if (SottoId.looksLike(_addrCtrl.text))
                        Text(
                          'Detected SOT-ID format',
                          style: TextStyle(fontSize: 12, color: pal.accent),
                        ),
                    ],
                  ),
                ),

                // Tab 3: Nearby Wi-Fi / LAN Radar
                Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                      child: Row(
                        children: [
                          Icon(Icons.radar_rounded, color: pal.accent, size: 20),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              ctrl.tr(
                                'دستگاه‌های سوتو روی شبکه محلی (UDP 48292)',
                                'Nearby Sotto devices on LAN (UDP 48292)',
                              ),
                              style: TextStyle(fontSize: 12.5, color: pal.muted),
                            ),
                          ),
                          IconButton(
                            onPressed: () {
                              ctrl.node.triggerDiscoveryBurst();
                              setState(() {});
                            },
                            icon: const Icon(Icons.refresh_rounded),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: nearby.isEmpty
                          ? Center(
                              child: Text(
                                ctrl.tr(
                                  'هنوز دستگاهی در شبکه محلی شناسایی نشد.',
                                  'No nearby Sotto peers discovered yet.',
                                ),
                                style: TextStyle(color: pal.muted),
                              ),
                            )
                          : ListView.builder(
                              itemCount: nearby.length,
                              itemBuilder: (_, i) {
                                final p = nearby[i];
                                return ListTile(
                                  leading: SottoAvatar(
                                    pal: pal,
                                    name: p.name,
                                    keySeed: p.pubHex,
                                    online: true,
                                  ),
                                  title: Text(p.name),
                                  subtitle: Text('${p.ip}:${p.port}'),
                                  trailing: FilledButton(
                                    style: FilledButton.styleFrom(
                                      backgroundColor: pal.accent,
                                      foregroundColor: pal.onAccent,
                                    ),
                                    onPressed: () => _connect('${p.ip}:${p.port}'),
                                    child: Text(ctrl.tr('اتصال', 'Connect')),
                                  ),
                                );
                              },
                            ),
                    ),
                  ],
                ),

                // Tab 4: Acoustic Crystal Chime
                SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    children: [
                      Icon(Icons.graphic_eq_rounded, size: 54, color: pal.accent),
                      const SizedBox(height: 12),
                      Text(
                        ctrl.tr(
                          'نغمهٔ صوتی سوتو (16-FSK @ 16 kHz)',
                          'Acoustic Sound Chime (16-FSK @ 16 kHz)',
                        ),
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: pal.text,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        ctrl.tr(
                          'شناسهٔ دعوت با ۱۶ فرکانس بین ۱۴۰۰ تا ۳۰۵۰ هرتز رمزگذاری می‌شود و حتی بدون اینترنت از طریق اسپیکر و میکروفون منتقل می‌گردد.',
                          'Encodes your invite across 16 speaker/mic-safe tones (1400–3050 Hz) for offline acoustic pairing.',
                        ),
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 13, color: pal.muted),
                      ),
                      const SizedBox(height: 16),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: pal.card,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: pal.border),
                        ),
                        child: Text(
                          _chimeBytes > 0
                              ? ctrl.tr(
                                  'بسته صوتی WAV آماده است (${(_chimeBytes / 1024).toStringAsFixed(1)} کیلوبایت، 16kHz مونو).',
                                  'Ready to modulate invite into WAV (${(_chimeBytes / 1024).toStringAsFixed(1)} KB, 16kHz mono PCM).',
                                )
                              : ctrl.tr(
                                  'شناسه فعلی برای نغمه صوتی طولانی‌تر از ۱۲۰ بایت است.',
                                  'Current invite exceeds the 120-byte acoustic payload limit.',
                                ),
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 12.5, color: pal.text),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
