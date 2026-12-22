import 'package:material_ui/material_ui.dart';
import '../../crypto/pc3_engine.dart';
import '../../crypto/pc4_engine.dart';
import '../app_controller.dart';
import '../l10n.dart';
import '../widgets/common_widgets.dart';

/// Works both as Desktop's 365px Contact Info Drawer (`isDrawer: true`)
/// and Mobile's full-screen Contact Profile (`isDrawer: false`).
class ContactProfileScreen extends StatelessWidget {
  final AppController ctrl;
  final String peerId;
  final VoidCallback onBack;
  final VoidCallback onDeleted;
  final bool isDrawer;

  const ContactProfileScreen({
    super.key,
    required this.ctrl,
    required this.peerId,
    required this.onBack,
    required this.onDeleted,
    this.isDrawer = false,
  });

  @override
  Widget build(BuildContext context) {
    final pal = ctrl.paletteFor(context);
    final c = ctrl.store.findContact(peerId);
    final me = ctrl.store.me;
    if (c == null || me == null) return const SizedBox.shrink();

    final displayName = L10n.contactName(c, ctrl.lang);
    final online = ctrl.node.isPeerOnline(c.id);
    final words = c.isSelf
        ? Pc3Engine.computeOwnWords(me.pubKey)
        : Pc3Engine.computeSafetyWords(me.pubKey, Pc3Engine.fromHex(c.pubHex));
    final pqFp = c.pc4.hasPeerPqEk
        ? Pc4Engine.pqKeyFingerprint(Pc3Engine.fromHex(c.pc4.peerPqEkHex))
        : '';
    final starredCount = ctrl.store.messages.where((m) => m.peerId == c.id && m.starred).length;

    final content = Column(
      children: [
        Container(
          height: 60,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: pal.header,
            border: Border(bottom: BorderSide(color: pal.border)),
          ),
          child: Row(
            children: [
              IconButton(
                onPressed: onBack,
                icon: Icon(
                  isDrawer ? Icons.close_rounded : Icons.arrow_back_rounded,
                  color: pal.text,
                  size: 21,
                ),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  ctrl.tr('اطلاعات مخاطب', 'Contact Info'),
                  style: TextStyle(
                    fontSize: 16.5,
                    fontWeight: FontWeight.w700,
                    color: pal.text,
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(vertical: 18),
            children: [
              Center(
                child: SottoAvatar(
                  pal: pal,
                  name: displayName,
                  keySeed: c.id,
                  avatarB64: c.avatarB64,
                  radius: 56,
                  isSelf: c.isSelf,
                  online: online,
                ),
              ),
              const SizedBox(height: 14),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  displayName,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                    color: pal.text,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                c.isSelf
                    ? ctrl.tr('فضای شخصی رمزنگاری‌شده', 'Encrypted personal space')
                    : online
                        ? ctrl.tr('آنلاین', 'Online')
                        : L10n.formatLastSeen(c.lastSeen, ctrl.lang),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  color: online ? pal.ok : pal.muted,
                ),
              ),
              if (c.bio.isNotEmpty) ...[
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Text(
                    c.bio,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13, color: pal.muted),
                  ),
                ),
              ],
              const SizedBox(height: 20),

              // 4-Word Safety Words & PQ Fingerprint Card
              Container(
                margin: const EdgeInsets.symmetric(horizontal: 16),
                padding: const EdgeInsets.all(15),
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
                          size: 19,
                          color: c.keyChangedWarning ? pal.danger : pal.accent,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            ctrl.tr('۴ کلمهٔ ایمنی (تأیید هویت)', '4-Word Safety Words'),
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: pal.text,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 7,
                      runSpacing: 7,
                      children: words
                          .map(
                            (w) => Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: pal.card,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: pal.border),
                              ),
                              child: Text(
                                w,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: pal.text,
                                ),
                              ),
                            ),
                          )
                          .toList(),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      pqFp.isNotEmpty
                          ? 'ML-KEM-768: $pqFp (epoch ${c.pc4.pqEpoch})'
                          : ctrl.tr(
                              'کلید پساکوانتومی در اولین تبادل همگام می‌شود.',
                              'Post-quantum key syncs on first live exchange.',
                            ),
                      style: TextStyle(fontSize: 11.5, color: pal.muted),
                    ),
                    const SizedBox(height: 10),
                    if (c.keyChangedWarning)
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: pal.danger,
                            foregroundColor: Colors.white,
                          ),
                          onPressed: () {
                            ctrl.store.acknowledgeKeyChange(c.id);
                            ctrl.refresh();
                          },
                          icon: const Icon(Icons.check_rounded, size: 17),
                          label: Text(
                            ctrl.tr(
                              'تأیید کلید جدید و رفع مسدودیت',
                              'Acknowledge Key Change',
                            ),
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
                          size: 17,
                        ),
                        label: Text(
                          c.verified
                              ? ctrl.tr('تأیید شده', 'Verified')
                              : ctrl.tr('تأیید هویت مخاطب', 'Mark Verified'),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Divider(color: pal.border, height: 1),

              // Editorial Toggle & Action Rows
              EditorialNavRow(
                pal: pal,
                icon: Icons.star_outline_rounded,
                title: ctrl.tr('پیام‌های ستاره‌دار', 'Starred Messages'),
                trailing: Text(
                  '$starredCount',
                  style: TextStyle(fontSize: 13, color: pal.muted, fontWeight: FontWeight.w600),
                ),
              ),
              EditorialNavRow(
                pal: pal,
                icon: Icons.notifications_off_outlined,
                title: ctrl.tr('بی‌صدا کردن اعلان‌ها', 'Mute notifications'),
                trailing: Switch(
                  value: c.muted,
                  onChanged: (_) {
                    ctrl.store.toggleContactMute(c.id);
                    ctrl.refresh();
                  },
                ),
              ),
              EditorialNavRow(
                pal: pal,
                icon: Icons.push_pin_outlined,
                title: ctrl.tr('سنجاق در بالای لیست', 'Pin chat'),
                trailing: Switch(
                  value: c.pinned,
                  onChanged: (_) {
                    ctrl.store.toggleContactPin(c.id);
                    ctrl.refresh();
                  },
                ),
              ),
              EditorialNavRow(
                pal: pal,
                icon: Icons.favorite_border_rounded,
                title: ctrl.tr('افزودن به علاقه‌مندی‌ها', 'Favourite'),
                trailing: Switch(
                  value: c.favourite,
                  onChanged: (_) {
                    ctrl.store.toggleContactFavourite(c.id);
                    ctrl.refresh();
                  },
                ),
              ),
              EditorialNavRow(
                pal: pal,
                icon: Icons.archive_outlined,
                title: ctrl.tr('بایگانی گفتگو', 'Archived'),
                trailing: Switch(
                  value: c.archived,
                  onChanged: (_) {
                    ctrl.store.toggleContactArchived(c.id);
                    ctrl.refresh();
                  },
                ),
              ),
              Divider(color: pal.border, height: 1),
              EditorialNavRow(
                pal: pal,
                icon: Icons.cleaning_services_outlined,
                title: ctrl.tr('پاک کردن گفتگو', 'Clear chat history'),
                iconColor: pal.danger,
                titleColor: pal.danger,
                onTap: () {
                  ctrl.store.clearChatMessages(c.id);
                  ctrl.refresh();
                },
              ),
              if (!c.isSelf)
                EditorialNavRow(
                  pal: pal,
                  icon: Icons.delete_forever_outlined,
                  title: ctrl.tr('حذف گفتگو (صفرنویسی)', 'Delete contact'),
                  iconColor: pal.danger,
                  titleColor: pal.danger,
                  onTap: () {
                    ctrl.store.deleteContact(c.id);
                    ctrl.refresh();
                    onDeleted();
                  },
                ),
            ],
          ),
        ),
      ],
    );

    if (isDrawer) {
      return Container(
        width: 365,
        decoration: BoxDecoration(
          color: pal.side,
          border: BorderDirectional(start: BorderSide(color: pal.border)),
        ),
        child: content,
      );
    }

    return Scaffold(
      backgroundColor: pal.bg,
      body: SafeArea(child: content),
    );
  }
}
