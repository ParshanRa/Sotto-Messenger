import 'package:material_ui/material_ui.dart';
import '../app_controller.dart';
import '../widgets/common_widgets.dart';

class CallOverlay extends StatelessWidget {
  final AppController ctrl;

  const CallOverlay({super.key, required this.ctrl});

  String _fmtDuration(int secs) {
    final m = (secs ~/ 60).toString().padLeft(2, '0');
    final s = (secs % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final st = ctrl.callState;
    if (!st.active) return const SizedBox.shrink();
    final pal = ctrl.paletteFor(context);

    return Material(
      color: const Color(0xFF131210),
      child: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  children: [
                    const SizedBox(height: 24),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.shield_outlined, size: 15, color: pal.accent),
                        const SizedBox(width: 6),
                        Text(
                          ctrl.tr(
                            'تماس رمزنگاری‌شده پساکوانتومی',
                            'Post-Quantum Encrypted Call',
                          ),
                          style: const TextStyle(
                            color: Color(0xFF9B9588),
                            fontSize: 12.5,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 40),
                    SottoAvatar(
                      pal: pal,
                      name: st.peerName,
                      keySeed: st.peerId,
                      radius: 56,
                    ),
                    const SizedBox(height: 20),
                    Text(
                      st.peerName,
                      style: const TextStyle(
                        color: Color(0xFFF0ECE2),
                        fontSize: 24,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      st.connected
                          ? _fmtDuration(ctrl.callElapsedSec)
                          : (st.incoming
                              ? ctrl.tr('تماس ورودی...', 'Incoming call...')
                              : ctrl.tr('در حال زنگ خوردن...', 'Calling...')),
                      style: const TextStyle(
                        color: Color(0xFF9B9588),
                        fontSize: 15,
                      ),
                    ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 24),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      if (st.incoming) ...[
                        _CallBtn(
                          icon: Icons.call_end_rounded,
                          bg: const Color(0xFF9C3B32),
                          onTap: () => ctrl.endCall(),
                        ),
                        _CallBtn(
                          icon: Icons.call_rounded,
                          bg: const Color(0xFF1F4D3A),
                          onTap: ctrl.acceptIncomingCall,
                        ),
                      ] else ...[
                        _CallBtn(
                          icon: st.muted
                              ? Icons.mic_off_rounded
                              : Icons.mic_rounded,
                          bg: st.muted
                              ? const Color(0xFFF0ECE2)
                              : const Color(0xFF2C2A25),
                          fg: st.muted
                              ? const Color(0xFF171512)
                              : const Color(0xFFF0ECE2),
                          onTap: ctrl.toggleCallMute,
                        ),
                        _CallBtn(
                          icon: Icons.call_end_rounded,
                          bg: const Color(0xFF9C3B32),
                          onTap: () => ctrl.endCall(),
                        ),
                        _CallBtn(
                          icon: st.speaker
                              ? Icons.volume_up_rounded
                              : Icons.volume_down_rounded,
                          bg: st.speaker
                              ? const Color(0xFFF0ECE2)
                              : const Color(0xFF2C2A25),
                          fg: st.speaker
                              ? const Color(0xFF171512)
                              : const Color(0xFFF0ECE2),
                          onTap: ctrl.toggleCallSpeaker,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CallBtn extends StatelessWidget {
  final IconData icon;
  final Color bg;
  final Color fg;
  final VoidCallback onTap;

  const _CallBtn({
    required this.icon,
    required this.bg,
    this.fg = Colors.white,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkResponse(
      onTap: onTap,
      radius: 38,
      child: Container(
        width: 64,
        height: 64,
        decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
        child: Icon(icon, color: fg, size: 28),
      ),
    );
  }
}
