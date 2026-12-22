import 'package:material_ui/material_ui.dart';
import '../../crypto/pc3_engine.dart';
import '../../crypto/pc4_engine.dart';
import '../app_controller.dart';
import '../l10n.dart';
import '../widgets/common_widgets.dart';
import 'connect_hub_sheet.dart';

class MyProfileScreen extends StatefulWidget {
  final AppController ctrl;
  final VoidCallback onBack;

  const MyProfileScreen({super.key, required this.ctrl, required this.onBack});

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

    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        leading: BackButton(onPressed: widget.onBack),
        title: Text(ctrl.tr('پروفایل من', 'My Profile')),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Center(
            child: SottoAvatar(
              pal: pal,
              name: me.displayName,
              keySeed: me.pubHex,
              avatarB64: ctrl.store.prefs.avatarB64,
              radius: 44,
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
              labelText: ctrl.tr('درباره من', 'Bio'),
            ),
          ),
          const SizedBox(height: 14),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: pal.accent,
              foregroundColor: pal.onAccent,
            ),
            onPressed: () {
              ctrl.store.updateProfile(_nameCtrl.text, _bioCtrl.text, null);
              ctrl.node.broadcastProfileUpdate();
              ctrl.refresh();
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(ctrl.tr('پروفایل ذخیره شد', 'Profile saved'))),
              );
            },
            child: Text(ctrl.tr('ذخیره تغییرات', 'Save Changes')),
          ),
          const SizedBox(height: 22),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    ctrl.tr('کلمات هویت من', 'Own Identity Words'),
                    style: TextStyle(fontWeight: FontWeight.w700, color: pal.text),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: ownWords
                        .map(
                          (w) => Chip(
                            label: Text(w),
                            backgroundColor: pal.card,
                          ),
                        )
                        .toList(),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'ML-KEM-768 Fingerprint: $pqFp',
                    style: TextStyle(fontSize: 12, color: pal.muted),
                  ),
                  const SizedBox(height: 4),
                  SelectableText(
                    'X25519 Pub: ${me.pubHex}',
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
    );
  }
}

class StarredMessagesScreen extends StatelessWidget {
  final AppController ctrl;
  final VoidCallback onBack;
  final void Function(String peerId) onOpenChat;

  const StarredMessagesScreen({
    super.key,
    required this.ctrl,
    required this.onBack,
    required this.onOpenChat,
  });

  @override
  Widget build(BuildContext context) {
    final pal = ctrl.paletteFor(context);
    final starred = ctrl.store.messages.where((m) => m.starred).toList().reversed.toList();

    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        leading: BackButton(onPressed: onBack),
        title: Text(ctrl.tr('پیام‌های ستاره‌دار', 'Starred Messages')),
      ),
      body: starred.isEmpty
          ? Center(
              child: Text(
                ctrl.tr('پیام ستاره‌داری وجود ندارد.', 'No starred messages yet.'),
                style: TextStyle(color: pal.muted),
              ),
            )
          : ListView.separated(
              itemCount: starred.length,
              separatorBuilder: (_, _) => const Divider(),
              itemBuilder: (_, i) {
                final m = starred[i];
                final c = ctrl.store.findContact(m.peerId);
                return ListTile(
                  leading: Icon(Icons.star_rounded, color: pal.accent),
                  title: Text(c?.name ?? ''),
                  subtitle: Text(
                    m.body.isNotEmpty ? m.body : m.fileName,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Text(
                    L10n.formatTime(m.timestamp),
                    style: TextStyle(fontSize: 11.5, color: pal.muted),
                  ),
                  onTap: () => onOpenChat(m.peerId),
                );
              },
            ),
    );
  }
}

class ArchivedChatsScreen extends StatelessWidget {
  final AppController ctrl;
  final VoidCallback onBack;
  final void Function(String peerId) onOpenChat;

  const ArchivedChatsScreen({
    super.key,
    required this.ctrl,
    required this.onBack,
    required this.onOpenChat,
  });

  @override
  Widget build(BuildContext context) {
    final pal = ctrl.paletteFor(context);
    final archived = ctrl.store.contacts.where((c) => c.archived).toList();

    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        leading: BackButton(onPressed: onBack),
        title: Text(ctrl.tr('گفتگوهای بایگانی‌شده', 'Archived Chats')),
      ),
      body: archived.isEmpty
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
                return ListTile(
                  leading: SottoAvatar(pal: pal, name: c.name, keySeed: c.id),
                  title: Text(c.name),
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
    );
  }
}

class SelectContactScreen extends StatelessWidget {
  final AppController ctrl;
  final VoidCallback onBack;
  final void Function(String peerId) onOpenChat;

  const SelectContactScreen({
    super.key,
    required this.ctrl,
    required this.onBack,
    required this.onOpenChat,
  });

  void _createGroupDialog(BuildContext context, String type) {
    final nameCtrl = TextEditingController();
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          type == 'channel'
              ? ctrl.tr('ساخت کانال جدید', 'New Channel')
              : ctrl.tr('ساخت گروه جدید', 'New Group'),
        ),
        content: TextField(
          controller: nameCtrl,
          autofocus: true,
          decoration: InputDecoration(hintText: ctrl.tr('نام', 'Name')),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(ctrl.tr('لغو', 'Cancel')),
          ),
          FilledButton(
            onPressed: () {
              final g = ctrl.store.createLocalGroupOrChannel(nameCtrl.text, type);
              ctrl.refresh();
              Navigator.pop(ctx);
              onOpenChat(g.id);
            },
            child: Text(ctrl.tr('ایجاد', 'Create')),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = ctrl.paletteFor(context);
    final contacts = ctrl.store.contacts;

    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        leading: BackButton(onPressed: onBack),
        title: Text(ctrl.tr('گفتگوی جدید', 'New Chat')),
      ),
      body: ListView(
        children: [
          ListTile(
            leading: CircleAvatar(
              backgroundColor: pal.accentSoft,
              child: Icon(Icons.qr_code_2_rounded, color: pal.accent),
            ),
            title: Text(ctrl.tr('افزودن مخاطب با SOT-ID / QR', 'Add Contact via SOT-ID / QR')),
            onTap: () {
              showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                backgroundColor: Colors.transparent,
                builder: (_) => ConnectHubSheet(
                  ctrl: ctrl,
                  onConnected: (c) {
                    ctrl.refresh();
                    onOpenChat(c.id);
                  },
                ),
              );
            },
          ),
          ListTile(
            leading: CircleAvatar(
              backgroundColor: pal.card,
              child: Icon(Icons.group_add_outlined, color: pal.text),
            ),
            title: Text(ctrl.tr('گروه جدید', 'New Group')),
            onTap: () => _createGroupDialog(context, 'group'),
          ),
          ListTile(
            leading: CircleAvatar(
              backgroundColor: pal.card,
              child: Icon(Icons.campaign_outlined, color: pal.text),
            ),
            title: Text(ctrl.tr('کانال جدید', 'New Channel')),
            onTap: () => _createGroupDialog(context, 'channel'),
          ),
          const Divider(),
          ...contacts.map(
            (c) => ListTile(
              leading: SottoAvatar(
                pal: pal,
                name: c.name,
                keySeed: c.id,
                isSelf: c.isSelf,
                isGroup: c.chatType != 'dm',
              ),
              title: Text(c.name),
              subtitle: c.bio.isNotEmpty ? Text(c.bio, maxLines: 1) : null,
              onTap: () => onOpenChat(c.id),
            ),
          ),
        ],
      ),
    );
  }
}
