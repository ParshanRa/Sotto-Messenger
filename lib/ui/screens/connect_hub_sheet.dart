import 'dart:io';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../../crypto/acoustic_chime.dart';
import '../../data/models.dart';
import '../../platform/native_bridge.dart';
import '../app_controller.dart';
import '../sotto_theme.dart';
import '../widgets/common_widgets.dart';

/// Editorial Connect Hub — opens as a 520px Dialog on Desktop or Bottom Sheet on Mobile.
/// Exact 3-tab pill bar: `کد QR و شناسه` | `اطراف من` | `نغمهٔ صوتی`.
class ConnectHubSheet extends StatefulWidget {
  final AppController ctrl;
  final int initialTab;
  final bool asDialog;
  final void Function(ContactRecord contact) onConnected;

  const ConnectHubSheet({
    super.key,
    required this.ctrl,
    this.initialTab = 0,
    this.asDialog = false,
    required this.onConnected,
  });

  static Future<void> show(
    BuildContext context, {
    required AppController ctrl,
    int initialTab = 0,
    required void Function(ContactRecord contact) onConnected,
  }) {
    final isDesktop = MediaQuery.sizeOf(context).width >= 780;
    if (isDesktop) {
      return showDialog<void>(
        context: context,
        builder: (_) => Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520, maxHeight: 680),
            child: ConnectHubSheet(
              ctrl: ctrl,
              initialTab: initialTab,
              asDialog: true,
              onConnected: onConnected,
            ),
          ),
        ),
      );
    }
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ConnectHubSheet(
        ctrl: ctrl,
        initialTab: initialTab,
        asDialog: false,
        onConnected: onConnected,
      ),
    );
  }

  @override
  State<ConnectHubSheet> createState() => _ConnectHubSheetState();
}

class _ConnectHubSheetState extends State<ConnectHubSheet> {
  final _addrCtrl = TextEditingController();
  late int _tab;
  late String _myInviteId;
  bool _busy = false;
  String _status = '';
  int _chimeBytes = 0;

  @override
  void initState() {
    super.initState();
    _tab = widget.initialTab.clamp(0, 2);
    _regenerate();
    widget.ctrl.node.triggerDiscoveryBurst();
  }

  void _regenerate() {
    _myInviteId = widget.ctrl.node.generateOneTimeInviteId();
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
    _addrCtrl.dispose();
    super.dispose();
  }

  Future<void> _connect(String raw) async {
    if (raw.trim().isEmpty) return;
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

  Future<void> _scanQr() async {
    final scanned = await SottoNativeBridge.scanQrCode(
      prompt: widget.ctrl.tr('کد QR سوتو را اسکن کنید', 'Scan Sotto QR Code'),
    );
    if (!mounted || scanned == null || scanned.isEmpty) return;
    _addrCtrl.text = scanned;
    await _connect(scanned);
  }

  void _copy(String value, String label) {
    Clipboard.setData(ClipboardData(text: value));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(widget.ctrl.tr('$label کپی شد ✓', '$label copied ✓')),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.ctrl;
    final pal = ctrl.paletteFor(context);
    final nearby = ctrl.node.nearbyPeers;

    return Container(
      height: widget.asDialog ? null : MediaQuery.sizeOf(context).height * 0.86,
      decoration: BoxDecoration(
        color: pal.surface,
        borderRadius: widget.asDialog
            ? BorderRadius.circular(20)
            : const BorderRadius.vertical(top: Radius.circular(22)),
        border: Border.all(color: pal.border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!widget.asDialog) ...[
            const SizedBox(height: 10),
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: pal.border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ],
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 10, 10),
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
                  icon: Icon(Icons.close_rounded, color: pal.muted),
                ),
              ],
            ),
          ),

          // 3-Tab Editorial Pill Bar
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: pal.card,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: pal.border),
              ),
              child: Row(
                children: [
                  _TabPill(
                    pal: pal,
                    label: ctrl.tr('کد QR و شناسه', 'QR & ID'),
                    selected: _tab == 0,
                    onTap: () => setState(() => _tab = 0),
                  ),
                  _TabPill(
                    pal: pal,
                    label: ctrl.tr('اطراف من', 'Nearby'),
                    selected: _tab == 1,
                    onTap: () => setState(() => _tab = 1),
                  ),
                  _TabPill(
                    pal: pal,
                    label: ctrl.tr('نغمهٔ صوتی', 'Sound Chime'),
                    selected: _tab == 2,
                    onTap: () => setState(() => _tab = 2),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Divider(color: pal.border, height: 1),

          Flexible(
            child: _tab == 0
                ? SingleChildScrollView(
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // My QR & One-Time SOT-ID
                        Center(
                          child: SottoQrWidget(
                            data: _myInviteId,
                            size: 176,
                            foreground: const Color(0xFF171512),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(11),
                          decoration: BoxDecoration(
                            color: pal.card,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: pal.border),
                          ),
                          child: Directionality(
                            textDirection: TextDirection.ltr,
                            child: SelectableText(
                              _myInviteId,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                fontFamily: 'monospace',
                                color: pal.text,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          alignment: WrapAlignment.center,
                          children: [
                            FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: pal.accent,
                                foregroundColor: pal.onAccent,
                              ),
                              onPressed: () => _copy(_myInviteId, 'SOT-ID'),
                              icon: const Icon(Icons.copy_rounded, size: 16),
                              label: Text(ctrl.tr('کپی شناسه', 'Copy SOT-ID')),
                            ),
                            if (Platform.isAndroid)
                              FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  backgroundColor: pal.card,
                                  foregroundColor: pal.text,
                                ),
                                onPressed: _busy ? null : _scanQr,
                                icon: Icon(Icons.qr_code_scanner_rounded, size: 17, color: pal.accent),
                                label: Text(ctrl.tr('اسکن QR', 'Scan QR')),
                              ),
                            OutlinedButton.icon(
                              onPressed: () => setState(_regenerate),
                              icon: const Icon(Icons.refresh_rounded, size: 16),
                              label: Text(ctrl.tr('جدید', 'New')),
                            ),
                          ],
                        ),
                        const SizedBox(height: 18),
                        Divider(color: pal.border),
                        const SizedBox(height: 14),

                        // Connect Input (SOT-ID or IP:Port — Signed Card removed)
                        Text(
                          ctrl.tr(
                            'شناسهٔ مخاطب (SOT-...) یا آدرس مستقیم (IP:Port):',
                            'Peer SOT-ID (SOT-...) or direct IP:Port:',
                          ),
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: pal.muted,
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: _addrCtrl,
                          minLines: 1,
                          maxLines: 3,
                          decoration: InputDecoration(
                            hintText: 'SOT-... / 192.168.1.25:48291',
                            suffixIcon: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (Platform.isAndroid)
                                  IconButton(
                                    tooltip: ctrl.tr('اسکن با دوربین', 'Scan QR'),
                                    onPressed: _busy ? null : _scanQr,
                                    icon: Icon(Icons.qr_code_scanner_rounded, size: 20, color: pal.accent),
                                  ),
                                IconButton(
                                  tooltip: ctrl.tr('جای‌گذاری', 'Paste'),
                                  onPressed: () async {
                                    final data = await Clipboard.getData('text/plain');
                                    if (data?.text != null) {
                                      _addrCtrl.text = data!.text!;
                                    }
                                  },
                                  icon: const Icon(Icons.content_paste_rounded, size: 19),
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (_status.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Text(
                            _status,
                            style: TextStyle(fontSize: 12, color: pal.danger),
                          ),
                        ],
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: pal.accent,
                            foregroundColor: pal.onAccent,
                            padding: const EdgeInsets.symmetric(vertical: 13),
                          ),
                          onPressed: _busy ? null : () => _connect(_addrCtrl.text),
                          icon: _busy
                              ? const SizedBox(
                                  width: 15,
                                  height: 15,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.link_rounded, size: 18),
                          label: Text(ctrl.tr('اتصال و افزودن', 'Connect & Add')),
                        ),
                      ],
                    ),
                  )
                : _tab == 1
                    ? Column(
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
                            child: Row(
                              children: [
                                Icon(Icons.radar_rounded, color: pal.accent, size: 20),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    ctrl.tr(
                                      'دستگاه‌های سوتو در همین شبکهٔ وای‌فای',
                                      'Sotto devices on this Wi-Fi network',
                                    ),
                                    style: TextStyle(fontSize: 13, color: pal.muted),
                                  ),
                                ),
                                IconButton(
                                  onPressed: () {
                                    ctrl.node.triggerDiscoveryBurst();
                                    setState(() {});
                                  },
                                  icon: const Icon(Icons.refresh_rounded, size: 19),
                                ),
                              ],
                            ),
                          ),
                          Expanded(
                            child: nearby.isEmpty
                                ? Center(
                                    child: Text(
                                      ctrl.tr(
                                        'در حال جستجوی دستگاه‌های نزدیک...',
                                        'Scanning for nearby devices...',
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
                                          child: Text(ctrl.tr('افزودن', 'Add')),
                                        ),
                                      );
                                    },
                                  ),
                          ),
                        ],
                      )
                    : SingleChildScrollView(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          children: [
                            Container(
                              width: 72,
                              height: 72,
                              decoration: BoxDecoration(
                                color: pal.accentSoft,
                                shape: BoxShape.circle,
                              ),
                              child: Icon(Icons.graphic_eq_rounded, size: 36, color: pal.accent),
                            ),
                            const SizedBox(height: 16),
                            Text(
                              ctrl.tr('نغمهٔ صوتی (Acoustic Chime)', 'Acoustic Sound Chime'),
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                                color: pal.text,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              ctrl.tr(
                                'شناسهٔ یک‌بارمصرف شما به‌صورت سیگنال صوتی BFSK آماده شده است تا بدون اینترنت و حتی بدون دوربین با دستگاه مجاور تبادل شود.',
                                'Your one-time SOT-ID is encoded as a BFSK acoustic chime for offline air-gapped pairing.',
                              ),
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 13, height: 1.55, color: pal.muted),
                            ),
                            const SizedBox(height: 14),
                            Text(
                              _chimeBytes > 0
                                  ? ctrl.tr(
                                      'بستهٔ صوتی WAV آماده است ($_chimeBytes بایت)',
                                      'Acoustic WAV packet ready ($_chimeBytes bytes)',
                                    )
                                  : ctrl.tr(
                                      'برای نغمهٔ صوتی از شناسهٔ کوتاه استفاده کنید.',
                                      'Use a short invite ID for acoustic transmission.',
                                    ),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: pal.accent,
                              ),
                            ),
                          ],
                        ),
                      ),
          ),
        ],
      ),
    );
  }
}

class _TabPill extends StatelessWidget {
  final SottoPalette pal;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _TabPill({
    required this.pal,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: selected ? pal.surface : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: selected ? Border.all(color: pal.border) : null,
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? pal.text : pal.muted,
            ),
          ),
        ),
      ),
    );
  }
}
