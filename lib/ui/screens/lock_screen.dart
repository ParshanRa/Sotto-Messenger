import 'package:material_ui/material_ui.dart';
import '../../platform/native_bridge.dart';
import '../app_controller.dart';
import '../widgets/common_widgets.dart';

/// Salted PBKDF2 App Lock Screen with real Android BiometricPrompt
/// and silent zero-confirmation Emergency Wipe / Duress PIN.
class LockScreen extends StatefulWidget {
  final AppController ctrl;

  const LockScreen({super.key, required this.ctrl});

  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> {
  final _pinCtrl = TextEditingController();
  String _error = '';
  int _attempts = 0;
  bool _bioAvailable = false;
  bool _bioBusy = false;

  @override
  void initState() {
    super.initState();
    _initBiometric();
  }

  Future<void> _initBiometric() async {
    if (!widget.ctrl.store.prefs.biometricUnlockEnabled) return;
    final can = await SottoNativeBridge.canUseBiometric();
    if (!mounted) return;
    setState(() => _bioAvailable = can);
    if (can) {
      await Future<void>.delayed(const Duration(milliseconds: 220));
      if (mounted && widget.ctrl.isLocked) {
        await _tryBiometric();
      }
    }
  }

  Future<void> _tryBiometric() async {
    if (_bioBusy) return;
    setState(() => _bioBusy = true);
    final ok = await SottoNativeBridge.authenticateBiometric(
      title: widget.ctrl.tr('باز کردن قفل سوتو', 'Unlock Sotto'),
      subtitle: widget.ctrl.tr(
        'اثر انگشت یا چهرهٔ خود را تأیید کنید',
        'Verify your fingerprint or biometric',
      ),
      cancel: widget.ctrl.tr('استفاده از رمز', 'Use PIN'),
    );
    if (!mounted) return;
    setState(() => _bioBusy = false);
    if (ok) {
      widget.ctrl.unlockWithBiometric();
    }
  }

  @override
  void dispose() {
    _pinCtrl.dispose();
    super.dispose();
  }

  void _unlock() {
    final pin = _pinCtrl.text;
    if (pin.isEmpty) return;
    final res = widget.ctrl.submitLockPin(pin);
    if (res == 0) {
      setState(() {
        _attempts++;
        _pinCtrl.clear();
        _error = widget.ctrl.tr(
          'رمز نادرست است (تلاش $_attempts)',
          'Incorrect PIN (attempt $_attempts)',
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.ctrl;
    final pal = ctrl.paletteFor(context);

    return Scaffold(
      backgroundColor: pal.bg,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 340),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SottoBrandMark(pal: pal, size: 72),
                  const SizedBox(height: 18),
                  Text(
                    ctrl.tr('سوتو قفل است', 'Sotto is Locked'),
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      color: pal.text,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    ctrl.tr(
                      'رمز عبور خزانه را وارد کنید',
                      'Enter your vault PIN to unlock',
                    ),
                    style: TextStyle(fontSize: 13.5, color: pal.muted),
                  ),
                  const SizedBox(height: 22),
                  TextField(
                    controller: _pinCtrl,
                    obscureText: true,
                    autofocus: !_bioAvailable,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 20, letterSpacing: 6),
                    onSubmitted: (_) => _unlock(),
                    decoration: InputDecoration(
                      hintText: '••••',
                      errorText: _error.isEmpty ? null : _error,
                    ),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: pal.accent,
                        foregroundColor: pal.onAccent,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                      onPressed: _unlock,
                      child: Text(ctrl.tr('باز کردن قفل', 'Unlock')),
                    ),
                  ),
                  if (_bioAvailable && ctrl.store.prefs.biometricUnlockEnabled) ...[
                    const SizedBox(height: 14),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                        side: BorderSide(color: pal.border),
                      ),
                      onPressed: _bioBusy ? null : _tryBiometric,
                      icon: Icon(Icons.fingerprint_rounded, color: pal.accent, size: 22),
                      label: Text(
                        ctrl.tr('ورود با اثر انگشت', 'Unlock with Fingerprint'),
                        style: TextStyle(color: pal.text, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
