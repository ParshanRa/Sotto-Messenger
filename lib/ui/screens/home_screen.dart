import 'package:material_ui/material_ui.dart';
import '../../data/models.dart';
import '../app_controller.dart';
import '../l10n.dart';
import '../sotto_theme.dart';
import '../widgets/common_widgets.dart';
import 'connect_hub_sheet.dart';

class HomeScreen extends StatefulWidget {
  final AppController ctrl;
  final void Function(String peerId) onOpenChat;
  final VoidCallback onOpenArchived;
  final VoidCallback onOpenSelectContact;
  final VoidCallback onOpenMyProfile;
  final VoidCallback onOpenStarred;
  final VoidCallback onOpenPrivacy;
  final VoidCallback onOpenAppearance;
  final VoidCallback onOpenNetwork;
  final VoidCallback onOpenAbout;

  const HomeScreen({
    super.key,
    required this.ctrl,
    required this.onOpenChat,
    required this.onOpenArchived,
    required this.onOpenSelectContact,
    required this.onOpenMyProfile,
    required this.onOpenStarred,
    required this.onOpenPrivacy,
    required this.onOpenAppearance,
    required this.onOpenNetwork,
    required this.onOpenAbout,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _searchCtrl = TextEditingController();
  String _filter = 'all'; // all, unread, fav, groups
  bool _searching = false;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<ContactRecord> _filteredContacts() {
    final q = _searchCtrl.text.trim().toLowerCase();
    final list = widget.ctrl.store.contacts.where((c) {
      if (c.archived) return false;
      if (_filter == 'unread' && c.unread == 0) return false;
      if (_filter == 'fav' && !c.favourite) return false;
      if (_filter == 'groups' && c.chatType == 'dm') return false;
      if (q.isNotEmpty) {
        final last = widget.ctrl.store.getLastMessage(c.id)?.body ?? '';
        if (!c.name.toLowerCase().contains(q) && !last.toLowerCase().contains(q)) {
          return false;
        }
      }
      return true;
    }).toList();

    list.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      final ta = widget.ctrl.store.getLastMessage(a.id)?.timestamp ?? a.lastSeen;
      final tb = widget.ctrl.store.getLastMessage(b.id)?.timestamp ?? b.lastSeen;
      return tb.compareTo(ta);
    });
    return list;
  }

  void _openConnectHub() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ConnectHubSheet(
        ctrl: widget.ctrl,
        onConnected: (c) {
          widget.ctrl.refresh();
          widget.onOpenChat(c.id);
        },
      ),
    );
  }

  void _showChatActions(ContactRecord c) {
    final ctrl = widget.ctrl;
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(c.pinned ? Icons.push_pin_outlined : Icons.push_pin),
              title: Text(
                c.pinned
                    ? ctrl.tr('برداشتن سنجاق', 'Unpin chat')
                    : ctrl.tr('سنجاق گفتگو', 'Pin chat'),
              ),
              onTap: () {
                ctrl.store.toggleContactPin(c.id);
                ctrl.refresh();
                Navigator.pop(ctx);
              },
            ),
            ListTile(
              leading: Icon(
                c.muted
                    ? Icons.notifications_active_outlined
                    : Icons.notifications_off_outlined,
              ),
              title: Text(
                c.muted
                    ? ctrl.tr('لغو بی‌صدا', 'Unmute')
                    : ctrl.tr('بی‌صدا کردن', 'Mute'),
              ),
              onTap: () {
                ctrl.store.toggleContactMute(c.id);
                ctrl.refresh();
                Navigator.pop(ctx);
              },
            ),
            ListTile(
              leading: Icon(
                c.favourite ? Icons.favorite_border : Icons.favorite_outlined,
              ),
              title: Text(
                c.favourite
                    ? ctrl.tr('حذف از برگزیده‌ها', 'Remove from Favourites')
                    : ctrl.tr('افزودن به برگزیده‌ها', 'Add to Favourites'),
              ),
              onTap: () {
                ctrl.store.toggleContactFavourite(c.id);
                ctrl.refresh();
                Navigator.pop(ctx);
              },
            ),
            ListTile(
              leading: const Icon(Icons.archive_outlined),
              title: Text(ctrl.tr('بایگانی کردن', 'Archive chat')),
              onTap: () {
                ctrl.store.toggleContactArchived(c.id);
                ctrl.refresh();
                Navigator.pop(ctx);
              },
            ),
            ListTile(
              leading: const Icon(Icons.mark_chat_read_outlined),
              title: Text(
                c.unread > 0
                    ? ctrl.tr('علامت به‌عنوان خوانده‌شده', 'Mark as read')
                    : ctrl.tr('علامت به‌عنوان خوانده‌نشده', 'Mark as unread'),
              ),
              onTap: () {
                ctrl.store.toggleContactUnread(c.id);
                ctrl.refresh();
                Navigator.pop(ctx);
              },
            ),
            if (!c.isSelf)
              ListTile(
                leading: Icon(
                  Icons.delete_outline_rounded,
                  color: ctrl.paletteFor(context).danger,
                ),
                title: Text(
                  ctrl.tr('حذف کامل مخاطب', 'Hard delete contact'),
                  style: TextStyle(color: ctrl.paletteFor(context).danger),
                ),
                onTap: () {
                  ctrl.store.deleteContact(c.id);
                  ctrl.refresh();
                  Navigator.pop(ctx);
                },
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.ctrl;
    final pal = ctrl.paletteFor(context);
    final contacts = _filteredContacts();
    final archivedCount = ctrl.store.contacts.where((c) => c.archived).length;
    final relayCount = ctrl.node.relay.connectedCount;

    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        titleSpacing: 16,
        title: _searching
            ? TextField(
                controller: _searchCtrl,
                autofocus: true,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  hintText: ctrl.tr('جستجوی گفتگو...', 'Search chats...'),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  fillColor: Colors.transparent,
                  contentPadding: EdgeInsets.zero,
                ),
              )
            : Row(
                children: [
                  SottoBrandMark(pal: pal, size: 30),
                  const SizedBox(width: 10),
                  Text(ctrl.tr('سوتو', 'Sotto')),
                  const SizedBox(width: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: pal.accentSoft,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                            color: relayCount > 0 || ctrl.node.isBridgeConnected
                                ? pal.accent
                                : pal.muted,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 5),
                        Text(
                          ctrl.node.isBridgeConnected
                              ? ctrl.tr('پل', 'Bridge')
                              : relayCount > 0
                                  ? '$relayCount ${ctrl.tr("رله", "relays")}'
                                  : ctrl.tr('محلی', 'LAN'),
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: pal.accent,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
        actions: [
          IconButton(
            tooltip: ctrl.tr('جستجو', 'Search'),
            onPressed: () {
              setState(() {
                _searching = !_searching;
                if (!_searching) _searchCtrl.clear();
              });
            },
            icon: Icon(_searching ? Icons.close_rounded : Icons.search_rounded),
          ),
          IconButton(
            tooltip: ctrl.tr('افزودن مخاطب', 'Add contact'),
            onPressed: _openConnectHub,
            icon: const Icon(Icons.qr_code_2_rounded),
          ),
          PopupMenuButton<String>(
            onSelected: (v) {
              switch (v) {
                case 'profile':
                  widget.onOpenMyProfile();
                case 'starred':
                  widget.onOpenStarred();
                case 'privacy':
                  widget.onOpenPrivacy();
                case 'appearance':
                  widget.onOpenAppearance();
                case 'network':
                  widget.onOpenNetwork();
                case 'about':
                  widget.onOpenAbout();
                case 'lock':
                  ctrl.lockAppNow();
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'profile',
                child: Text(ctrl.tr('پروفایل من', 'My Profile')),
              ),
              PopupMenuItem(
                value: 'starred',
                child: Text(ctrl.tr('پیام‌های ستاره‌دار', 'Starred Messages')),
              ),
              const PopupMenuDivider(),
              PopupMenuItem(
                value: 'privacy',
                child: Text(ctrl.tr('حریم خصوصی و قفل', 'Privacy & Lock')),
              ),
              PopupMenuItem(
                value: 'appearance',
                child: Text(ctrl.tr('ظاهر و زبان', 'Appearance & Language')),
              ),
              PopupMenuItem(
                value: 'network',
                child: Text(ctrl.tr('شبکه و رله‌ها', 'Network & Relays')),
              ),
              PopupMenuItem(
                value: 'about',
                child: Text(ctrl.tr('درباره و خودآزمایی', 'About & Self-Tests')),
              ),
              if (ctrl.store.hasLockPin) ...[
                const PopupMenuDivider(),
                PopupMenuItem(
                  value: 'lock',
                  child: Text(ctrl.tr('قفل برنامه', 'Lock App')),
                ),
              ],
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          Divider(color: pal.border, height: 1),
          // Filter chips row
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                _FilterChipPill(
                  label: ctrl.tr('همه', 'All'),
                  selected: _filter == 'all',
                  pal: pal,
                  onTap: () => setState(() => _filter = 'all'),
                ),
                const SizedBox(width: 8),
                _FilterChipPill(
                  label: ctrl.tr('خوانده‌نشده', 'Unread'),
                  selected: _filter == 'unread',
                  pal: pal,
                  onTap: () => setState(() => _filter = 'unread'),
                ),
                const SizedBox(width: 8),
                _FilterChipPill(
                  label: ctrl.tr('برگزیده‌ها', 'Favourites'),
                  selected: _filter == 'fav',
                  pal: pal,
                  onTap: () => setState(() => _filter = 'fav'),
                ),
                const SizedBox(width: 8),
                _FilterChipPill(
                  label: ctrl.tr('گروه‌ها', 'Groups'),
                  selected: _filter == 'groups',
                  pal: pal,
                  onTap: () => setState(() => _filter = 'groups'),
                ),
              ],
            ),
          ),
          if (archivedCount > 0 && _filter == 'all' && !_searching)
            ListTile(
              dense: true,
              leading: Icon(Icons.archive_outlined, color: pal.accent, size: 20),
              title: Text(
                ctrl.tr('گفتگوهای بایگانی‌شده', 'Archived chats'),
                style: TextStyle(fontWeight: FontWeight.w600, color: pal.text),
              ),
              trailing: Text(
                '$archivedCount',
                style: TextStyle(color: pal.muted, fontWeight: FontWeight.w600),
              ),
              onTap: widget.onOpenArchived,
            ),
          Expanded(
            child: contacts.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.forum_outlined,
                            size: 46,
                            color: pal.muted.withValues(alpha: 0.6),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            ctrl.tr(
                              'هنوز گفتگویی در این بخش نیست.',
                              'No conversations match this filter.',
                            ),
                            style: TextStyle(color: pal.muted),
                          ),
                          const SizedBox(height: 12),
                          OutlinedButton.icon(
                            onPressed: _openConnectHub,
                            icon: const Icon(Icons.person_add_outlined, size: 18),
                            label: Text(ctrl.tr('افزودن مخاطب', 'Add Contact')),
                          ),
                        ],
                      ),
                    ),
                  )
                : ListView.separated(
                    itemCount: contacts.length,
                    separatorBuilder: (_, _) => Divider(
                      color: pal.border.withValues(alpha: 0.6),
                      indent: 76,
                    ),
                    itemBuilder: (_, i) {
                      final c = contacts[i];
                      final last = ctrl.store.getLastMessage(c.id);
                      final online = ctrl.node.isPeerOnline(c.id);
                      final typing = ctrl.node.isPeerTyping(c.id);
                      final subtitle = typing
                          ? ctrl.tr('در حال نوشتن...', 'typing...')
                          : (last == null
                              ? (c.isSelf
                                  ? ctrl.tr('یادداشت‌های رمزنگاری‌شده', 'Encrypted self-notes')
                                  : ctrl.tr('گفتگو را آغاز کنید', 'Start chatting'))
                              : (last.body.isNotEmpty
                                  ? last.body
                                  : (last.kind == 'image'
                                      ? ctrl.tr('تصویر', 'Photo')
                                      : last.kind == 'voice'
                                          ? ctrl.tr('پیام صوتی', 'Voice message')
                                          : last.fileName)));
                      return ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 4,
                        ),
                        leading: SottoAvatar(
                          pal: pal,
                          name: c.name,
                          keySeed: c.id,
                          avatarB64: c.avatarB64,
                          isSelf: c.isSelf,
                          isGroup: c.chatType != 'dm',
                          online: online,
                        ),
                        title: Row(
                          children: [
                            Expanded(
                              child: Text(
                                c.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 15,
                                  color: pal.text,
                                ),
                              ),
                            ),
                            if (c.pc4.isPostQuantumActive)
                              Padding(
                                padding: const EdgeInsetsDirectional.only(end: 4),
                                child: Icon(
                                  Icons.shield_outlined,
                                  size: 13,
                                  color: pal.accent,
                                ),
                              ),
                            if (c.muted)
                              Padding(
                                padding: const EdgeInsetsDirectional.only(end: 4),
                                child: Icon(
                                  Icons.volume_off_outlined,
                                  size: 14,
                                  color: pal.muted,
                                ),
                              ),
                            if (c.pinned)
                              Padding(
                                padding: const EdgeInsetsDirectional.only(end: 4),
                                child: Icon(
                                  Icons.push_pin_rounded,
                                  size: 13,
                                  color: pal.muted,
                                ),
                              ),
                            Text(
                              last != null ? L10n.formatTime(last.timestamp) : '',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: c.unread > 0 ? pal.accent : pal.muted,
                              ),
                            ),
                          ],
                        ),
                        subtitle: Row(
                          children: [
                            if (last != null && last.fromMe) ...[
                              TickIndicator(
                                msg: last,
                                mutedColor: pal.muted,
                                readColor: pal.accent,
                              ),
                              const SizedBox(width: 4),
                            ],
                            Expanded(
                              child: Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: typing ? pal.accent : pal.muted,
                                  fontStyle: typing ? FontStyle.italic : FontStyle.normal,
                                ),
                              ),
                            ),
                            if (c.unread > 0)
                              Container(
                                margin: const EdgeInsetsDirectional.only(start: 8),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: pal.accent,
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Text(
                                  '${c.unread}',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: pal.onAccent,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        onTap: () => widget.onOpenChat(c.id),
                        onLongPress: () => _showChatActions(c),
                      );
                    },
                  ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        backgroundColor: pal.accent,
        foregroundColor: pal.onAccent,
        onPressed: widget.onOpenSelectContact,
        child: const Icon(Icons.edit_outlined),
      ),
    );
  }
}

class _FilterChipPill extends StatelessWidget {
  final String label;
  final bool selected;
  final SottoPalette pal;
  final VoidCallback onTap;

  const _FilterChipPill({
    required this.label,
    required this.selected,
    required this.pal,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? pal.accent : pal.card,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: selected ? pal.accent : pal.border),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: selected ? pal.onAccent : pal.text,
          ),
        ),
      ),
    );
  }
}
