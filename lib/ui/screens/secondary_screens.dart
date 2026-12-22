import 'package:material_ui/material_ui.dart';
import '../../crypto/pc3_engine.dart';
import '../../crypto/pc4_engine.dart';
import '../app_controller.dart';
import '../l10n.dart';
import '../widgets/common_widgets.dart';

class MyProfileScreen extends StatefulWidget {
  final AppController ctrl;
  final VoidCallback onBack;
  final bool embedded;

  const MyProfileScreen({
    super.key,
    required this.ctrl,
    required this.onBack,
    this.embedded = false,
  });

  @override
  State<MyProfileScreen> createState() => _MyProfileScreenState();
}

class _MyProfileScreenState extends State<MyProfileScreen> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _bioCtrl;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.ctrl.store.me?.displayName ?? '');
    _bioCtrl = TextEditingController(text: widget.ctrl.store.prefs.bio);
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _bioCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.ctrl;
    final pal = ctrl.paletteFor(context);
    final me = ctrl.store.me;
    if (me == null) return const SizedBox.shrink();
    final ownWords = Pc3Engine.computeOwnWords(me.pubKey);
    final pqFp = Pc4Engine.pqKeyFingerprint(me.pqEk);

    final body = Column(
      children: [
        EditorialSubHeader(
          pal: pal,
          title: ctrl.tr('پروفایل من', 'My Profile'),
          onBack: widget.onBack,
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Center(
                child: SottoAvatar(
                  pal: pal,
                  name: me.displayName,
                  keySeed: me.pubHex,
                  avatarB64: ctrl.store.prefs.avatarB64,
                  radius: 48,
                  isSelf: true,
                ),
              ),
              const SizedBox(height: 18),
              TextField(
                controller: _nameCtrl,
                decoration: InputDecoration(
                  labelText: ctrl.tr('نام نمایشی', 'Display Name'),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _bioCtrl,
                maxLines: 2,
                decoration: InputDecoration(
                  labelText: ctrl.tr('دربارهٔ من (بیو)', 'Bio'),
                  hintText: ctrl.tr('در دسترس در سوتو', 'Available on Sotto'),
                ),
              ),
              const SizedBox(height: 14),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: pal.accent,
                  foregroundColor: pal.onAccent,
                  padding: const EdgeInsets.symmetric(vertical: 13),
                ),
                onPressed: () {
                  ctrl.store.updateProfile(_nameCtrl.text, _bioCtrl.text, null);
                  ctrl.node.broadcastProfileUpdate();
                  ctrl.refresh();
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(ctrl.tr('پروفایل ذخیره شد', 'Profile saved'))),
                  );
                },
                child: Text(ctrl.tr('ذخیرهٔ تغییرات', 'Save Changes')),
              ),
              const SizedBox(height: 20),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(15),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        ctrl.tr('۴ کلمهٔ هویت من', 'Own Identity Words'),
                        style: TextStyle(fontWeight: FontWeight.w700, color: pal.text),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 7,
                        runSpacing: 7,
                        children: ownWords
                            .map(
                              (w) => Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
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
                        'ML-KEM-768 Fingerprint: $pqFp',
                        style: TextStyle(fontSize: 11.5, color: pal.muted),
                      ),
                      const SizedBox(height: 4),
                      SelectableText(
                        'X25519: ${me.pubHex}',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontFamily: 'monospace',
                          color: pal.muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );

    if (widget.embedded) return Container(color: pal.side, child: body);
    return Scaffold(backgroundColor: pal.bg, body: SafeArea(child: body));
  }
}

class StarredMessagesScreen extends StatelessWidget {
  final AppController ctrl;
  final VoidCallback onBack;
  final void Function(String peerId) onOpenChat;
  final bool embedded;

  const StarredMessagesScreen({
    super.key,
    required this.ctrl,
    required this.onBack,
    required this.onOpenChat,
    this.embedded = false,
  });

  @override
  Widget build(BuildContext context) {
    final pal = ctrl.paletteFor(context);
    final starred = ctrl.store.messages.where((m) => m.starred).toList().reversed.toList();

    final body = Column(
      children: [
        EditorialSubHeader(
          pal: pal,
          title: ctrl.tr('پیام‌های ستاره‌دار', 'Starred Messages'),
          onBack: onBack,
        ),
        Expanded(
          child: starred.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.star_outline_rounded, size: 36, color: pal.muted),
                      const SizedBox(height: 10),
                      Text(
                        ctrl.tr('پیام ستاره‌داری وجود ندارد.', 'No starred messages yet.'),
                        style: TextStyle(color: pal.muted, fontSize: 13.5),
                      ),
                    ],
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(12),
                  itemCount: starred.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (_, i) {
                    final m = starred[i];
                    final c = ctrl.store.findContact(m.peerId);
                    final name = c != null ? L10n.contactName(c, ctrl.lang) : '';
                    return InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => onOpenChat(m.peerId),
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: pal.surface,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: pal.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(Icons.star_rounded, size: 15, color: pal.accent),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    name,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                      color: pal.accent,
                                    ),
                                  ),
                                ),
                                Text(
                                  L10n.formatTime(m.timestamp),
                                  style: TextStyle(fontSize: 11, color: pal.muted),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              m.body.isNotEmpty ? m.body : m.fileName,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 13.5, color: pal.text),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );

    if (embedded) return Container(color: pal.side, child: body);
    return Scaffold(backgroundColor: pal.bg, body: SafeArea(child: body));
  }
}

class ArchivedChatsScreen extends StatelessWidget {
  final AppController ctrl;
  final VoidCallback onBack;
  final void Function(String peerId) onOpenChat;
  final bool embedded;

  const ArchivedChatsScreen({
    super.key,
    required this.ctrl,
    required this.onBack,
    required this.onOpenChat,
    this.embedded = false,
  });

  @override
  Widget build(BuildContext context) {
    final pal = ctrl.paletteFor(context);
    final archived = ctrl.store.contacts.where((c) => c.archived && c.chatType == 'dm').toList();

    final body = Column(
      children: [
        EditorialSubHeader(
          pal: pal,
          title: ctrl.tr('گفتگوهای بایگانی‌شده', 'Archived Chats'),
          onBack: onBack,
        ),
        Expanded(
          child: archived.isEmpty
              ? Center(
                  child: Text(
                    ctrl.tr('گفتگوی بایگانی‌شده‌ای نیست.', 'No archived chats.'),
                    style: TextStyle(color: pal.muted),
                  ),
                )
              : ListView.builder(
                  itemCount: archived.length,
                  itemBuilder: (_, i) {
                    final c = archived[i];
                    final name = L10n.contactName(c, ctrl.lang);
                    return ListTile(
                      leading: SottoAvatar(
                        pal: pal,
                        name: name,
                        keySeed: c.id,
                        avatarB64: c.avatarB64,
                        isSelf: c.isSelf,
                      ),
                      title: Text(name, style: TextStyle(fontWeight: FontWeight.w600, color: pal.text)),
                      trailing: IconButton(
                        tooltip: ctrl.tr('خروج از بایگانی', 'Unarchive'),
                        onPressed: () {
                          ctrl.store.toggleContactArchived(c.id);
                          ctrl.refresh();
                        },
                        icon: const Icon(Icons.unarchive_outlined),
                      ),
                      onTap: () => onOpenChat(c.id),
                    );
                  },
                ),
        ),
      ],
    );

    if (embedded) return Container(color: pal.side, child: body);
    return Scaffold(backgroundColor: pal.bg, body: SafeArea(child: body));
  }
}
