import 'package:material_ui/material_ui.dart';
import '../app_controller.dart';
import '../widgets/common_widgets.dart';

class OnboardingScreen extends StatefulWidget {
  final AppController ctrl;

  const OnboardingScreen({super.key, required this.ctrl});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _nameCtrl = TextEditingController();

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _nameCtrl.text.trim();
    widget.ctrl.completeOnboarding(
      name.isEmpty ? widget.ctrl.tr('کاربر سوتو', 'Sotto User') : name,
    );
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
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          side: BorderSide(color: pal.border),
                          foregroundColor: pal.text,
                        ),
                        onPressed: () {
                          ctrl.store.prefs.language =
                              ctrl.lang == 'fa' ? 'en' : 'fa';
                          ctrl.refresh();
                        },
                        icon: const Icon(Icons.translate_rounded, size: 16),
                        label: Text(ctrl.lang == 'fa' ? 'English' : 'فارسی'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  Center(child: SottoBrandMark(pal: pal, size: 96)),
                  const SizedBox(height: 24),
                  Text(
                    ctrl.tr('پیام‌رسان سوتو', 'Sotto Messenger'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w700,
                      color: pal.text,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    ctrl.tr(
                      'بدون سرور، پساکوانتومی و کاملاً محلی.\nبدون شماره تلفن، ایمیل یا ثبت‌نام.',
                      'Zero-server, post-quantum P2P messaging.\nNo phone number, email, or account required.',
                    ),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.55,
                      color: pal.muted,
                    ),
                  ),
                  const SizedBox(height: 28),
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: pal.surface,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: pal.border),
                    ),
                    child: Column(
                      children: [
                        _FeatureRow(
                          icon: Icons.verified_user_outlined,
                          text: ctrl.tr(
                            'رمزنگاری هیبریدی پساکوانتومی ML-KEM-768 + X25519',
                            'Hybrid post-quantum ML-KEM-768 + X25519 + Double Ratchet',
                          ),
                          pal: pal,
                        ),
                        const SizedBox(height: 10),
                        _FeatureRow(
                          icon: Icons.hub_outlined,
                          text: ctrl.tr(
                            'ارتباط مستقیم LAN، رله‌های کور و گرهٔ شخصی',
                            'Direct LAN, blind relays & optional personal bridge',
                          ),
                          pal: pal,
                        ),
                        const SizedBox(height: 10),
                        _FeatureRow(
                          icon: Icons.key_off_outlined,
                          text: ctrl.tr(
                            'کلیدها فقط روی دستگاه شما نگهداری می‌شوند',
                            'Keys and vault stay strictly on your device',
                          ),
                          pal: pal,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                  TextField(
                    controller: _nameCtrl,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _submit(),
                    decoration: InputDecoration(
                      labelText: ctrl.tr('نام نمایشی شما', 'Your Display Name'),
                      hintText: ctrl.tr('مثلاً: سارا', 'e.g. Alex'),
                      prefixIcon: const Icon(Icons.person_outline_rounded),
                    ),
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: pal.accent,
                      foregroundColor: pal.onAccent,
                      padding: const EdgeInsets.symmetric(vertical: 15),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: _submit,
                    child: Text(
                      ctrl.tr(
                        'ساخت هویت پساکوانتومی',
                        'Create Post-Quantum Identity',
                      ),
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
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

class _FeatureRow extends StatelessWidget {
  final IconData icon;
  final String text;
  final dynamic pal;

  const _FeatureRow({
    required this.icon,
    required this.text,
    required this.pal,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 18, color: pal.accent),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: TextStyle(fontSize: 12.5, color: pal.text),
          ),
        ),
      ],
    );
  }
}
