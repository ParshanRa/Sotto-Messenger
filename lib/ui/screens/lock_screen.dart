import 'package:material_ui/material_ui.dart';
import '../app_controller.dart';
import '../widgets/common_widgets.dart';

/// Salted PBKDF2 App Lock Screen with silent zero-confirmation Emergency Wipe / Duress PIN.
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
          child: Padding(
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
                    autofocus: true,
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
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
