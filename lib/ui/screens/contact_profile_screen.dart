import 'package:material_ui/material_ui.dart';
import '../../crypto/pc3_engine.dart';
import '../../crypto/pc4_engine.dart';
import '../app_controller.dart';
import '../widgets/common_widgets.dart';

class ContactProfileScreen extends StatelessWidget {
  final AppController ctrl;
  final String peerId;
  final VoidCallback onBack;
  final VoidCallback onDeleted;

  const ContactProfileScreen({
    super.key,
    required this.ctrl,
    required this.peerId,
    required this.onBack,
    required this.onDeleted,
  });

  @override
  Widget build(BuildContext context) {
    final pal = ctrl.paletteFor(context);
    final c = ctrl.store.findContact(peerId);
    final me = ctrl.store.me;
    if (c == null || me == null) {
      return Scaffold(
        appBar: AppBar(leading: BackButton(onPressed: onBack)),
        body: const SizedBox.shrink(),
      );
    }

    final words = c.isSelf
        ? Pc3Engine.computeOwnWords(me.pubKey)
        : Pc3Engine.computeSafetyWords(me.pubKey, Pc3Engine.fromHex(c.pubHex));
    final pqFp = c.pc4.hasPeerPqEk
        ? Pc4Engine.pqKeyFingerprint(Pc3Engine.fromHex(c.pc4.peerPqEkHex))
        : '';

    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        leading: BackButton(onPressed: onBack),
        title: Text(ctrl.tr('اطلاعات مخاطب', 'Contact Info')),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Center(
            child: SottoAvatar(
              pal: pal,
              name: c.name,
              keySeed: c.id,
              avatarB64: c.avatarB64,
              radius: 44,
              isSelf: c.isSelf,
              isGroup: c.chatType != 'dm',
            ),
          ),
          const SizedBox(height: 12),
          Text(
            c.name,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 21,
              fontWeight: FontWeight.w700,
              color: pal.text,
            ),
          ),
          if (c.bio.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              c.bio,
              textAlign: TextAlign.center,
              style: TextStyle(color: pal.muted),
            ),
          ],
          const SizedBox(height: 20),
          // Security Verification Card
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: pal.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: c.keyChangedWarning ? pal.danger : pal.border,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      c.keyChangedWarning
                          ? Icons.gpp_maybe_outlined
                          : (c.verified
                              ? Icons.verified_user_rounded
                              : Icons.shield_outlined),
                      color: c.keyChangedWarning ? pal.danger : pal.accent,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      ctrl.tr('۴ کلمه ایمنی (تأیید هویت)', '4-Word Safety Words'),
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: pal.text,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: words
                      .map(
                        (w) => Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: pal.card,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: pal.border),
                          ),
                          child: Text(
                            w,
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: pal.text,
                            ),
                          ),
                        ),
                      )
                      .toList(),
                ),
                const SizedBox(height: 12),
                Text(
                  pqFp.isNotEmpty
                      ? 'ML-KEM-768 Fingerprint: $pqFp (epoch ${c.pc4.pqEpoch})'
                      : ctrl.tr(
                          'کلید پساکوانتومی پس از اولین تبادل همگام می‌شود.',
                          'Post-quantum key syncs on first live exchange.',
                        ),
                  style: TextStyle(fontSize: 11.5, color: pal.muted),
                ),
                const SizedBox(height: 10),
                if (c.keyChangedWarning)
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: pal.danger,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: () {
                      ctrl.store.acknowledgeKeyChange(c.id);
                      ctrl.refresh();
                    },
                    icon: const Icon(Icons.check_rounded, size: 18),
                    label: Text(
                      ctrl.tr(
                        'تأیید کلید جدید و رفع مسدودیت',
                        'Acknowledge Key Change & Unlock Sends',
                      ),
                    ),
                  )
                else if (!c.isSelf)
                  OutlinedButton.icon(
                    onPressed: () {
                      ctrl.store.toggleContactVerified(c.id);
                      ctrl.refresh();
                    },
                    icon: Icon(
                      c.verified ? Icons.verified_rounded : Icons.check_circle_outline,
                      size: 18,
                    ),
                    label: Text(
                      c.verified
                          ? ctrl.tr('تأیید شده', 'Marked Verified')
                          : ctrl.tr('علامت به‌عنوان تأیید‌شده', 'Mark Verified'),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Card(
            child: Column(
              children: [
                SwitchListTile(
                  value: c.muted,
                  title: Text(ctrl.tr('بی‌صدا', 'Mute notifications')),
                  onChanged: (_) {
                    ctrl.store.toggleContactMute(c.id);
                    ctrl.refresh();
                  },
                ),
                const Divider(),
                SwitchListTile(
                  value: c.pinned,
                  title: Text(ctrl.tr('سنجاق در بالای لیست', 'Pin chat')),
                  onChanged: (_) {
                    ctrl.store.toggleContactPin(c.id);
                    ctrl.refresh();
                  },
                ),
                const Divider(),
                SwitchListTile(
                  value: c.favourite,
                  title: Text(ctrl.tr('برگزیده', 'Favourite')),
                  onChanged: (_) {
                    ctrl.store.toggleContactFavourite(c.id);
                    ctrl.refresh();
                  },
                ),
                const Divider(),
                SwitchListTile(
                  value: c.archived,
                  title: Text(ctrl.tr('بایگانی‌شده', 'Archived')),
                  onChanged: (_) {
                    ctrl.store.toggleContactArchived(c.id);
                    ctrl.refresh();
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.cleaning_services_outlined),
                  title: Text(ctrl.tr('پاکسازی تاریخچه پیام‌ها', 'Clear chat history')),
                  onTap: () {
                    ctrl.store.clearChatMessages(c.id);
                    ctrl.refresh();
                  },
                ),
                if (!c.isSelf) ...[
                  const Divider(),
                  ListTile(
                    leading: Icon(Icons.delete_forever_outlined, color: pal.danger),
                    title: Text(
                      ctrl.tr('حذف کامل مخاطب (صفرنویسی)', 'Hard delete contact'),
                      style: TextStyle(color: pal.danger),
                    ),
                    onTap: () {
                      ctrl.store.deleteContact(c.id);
                      ctrl.refresh();
                      onDeleted();
                    },
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
