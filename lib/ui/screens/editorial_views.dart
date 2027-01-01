import 'package:material_ui/material_ui.dart';
import '../../data/models.dart';
import '../app_controller.dart';
import '../l10n.dart';
import '../sotto_theme.dart';
import '../widgets/common_widgets.dart';

/* ==================== 1. CHATS LIST PANE ==================== */

class ChatsPane extends StatefulWidget {
  final AppController ctrl;
  final String? selectedPeerId;
  final void Function(String peerId) onSelectChat;
  final VoidCallback onOpenNewChat;
  final void Function(int initialTab) onOpenConnectHub;
  final VoidCallback onOpenStarred;
  final VoidCallback onOpenArchived;
  final VoidCallback onOpenSettings;

  const ChatsPane({
    super.key,
    required this.ctrl,
    required this.selectedPeerId,
    required this.onSelectChat,
    required this.onOpenNewChat,
    required this.onOpenConnectHub,
    required this.onOpenStarred,
    required this.onOpenArchived,
    required this.onOpenSettings,
  });

  @override
  State<ChatsPane> createState() => _ChatsPaneState();
}

class _ChatsPaneState extends State<ChatsPane> {
  final _searchCtrl = TextEditingController();
  String _query = '';
  String _filter = 'all'; // all | unread | fav | pinned

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<ContactRecord> _filteredContacts() {
    final ctrl = widget.ctrl;
    final list = ctrl.store.contacts.where((c) {
      if (c.archived) return false;
      if (c.chatType != 'dm' && c.chatType != 'group') return false;
      if (_filter == 'unread' && c.unread <= 0) return false;
      if (_filter == 'fav' && !c.favourite) return false;
      if (_filter == 'pinned' && !c.pinned) return false;
      if (_query.isNotEmpty) {
        final q = _query.toLowerCase();
        final disp = L10n.contactName(c, ctrl.lang).toLowerCase();
        if (!disp.contains(q) && !c.bio.toLowerCase().contains(q)) {
          return false;
        }
      }
      return true;
    }).toList();

    list.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      if (a.isSelf != b.isSelf) return a.isSelf ? -1 : 1;
      final ta = ctrl.store.getLastMessage(a.id)?.timestamp ?? a.lastSeen;
      final tb = ctrl.store.getLastMessage(b.id)?.timestamp ?? b.lastSeen;
      return tb.compareTo(ta);
    });
    return list;
  }

  void _showContactMenu(ContactRecord c) {
    final ctrl = widget.ctrl;
    final pal = ctrl.paletteFor(context);
    final name = L10n.contactName(c, ctrl.lang);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: pal.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 8),
              child: Row(
                children: [
                  SottoAvatar(
                    pal: pal,
                    name: name,
                    keySeed: c.id,
                    avatarB64: c.avatarB64,
                    radius: 18,
                    isSelf: c.isSelf,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      name,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: pal.text,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const Divider(),
            ListTile(
              leading: Icon(c.pinned ? Icons.push_pin_outlined : Icons.push_pin_rounded),
              title: Text(c.pinned ? ctrl.tr('برداشتن سنجاق', 'Unpin') : ctrl.tr('سنجاق کردن', 'Pin chat')),
              onTap: () {
                ctrl.store.toggleContactPin(c.id);
                ctrl.refresh();
                Navigator.pop(ctx);
              },
            ),
            ListTile(
              leading: Icon(c.favourite ? Icons.favorite_rounded : Icons.favorite_border_rounded),
              title: Text(
                c.favourite
                    ? ctrl.tr('حذف از علاقه‌مندی‌ها', 'Remove from favourites')
                    : ctrl.tr('افزودن به علاقه‌مندی‌ها', 'Add to favourites'),
              ),
              onTap: () {
                ctrl.store.toggleContactFavourite(c.id);
                ctrl.refresh();
                Navigator.pop(ctx);
              },
            ),
            ListTile(
              leading: Icon(c.muted ? Icons.notifications_active_outlined : Icons.notifications_off_outlined),
              title: Text(c.muted ? ctrl.tr('باصدا کردن', 'Unmute') : ctrl.tr('بی‌صدا کردن', 'Mute')),
              onTap: () {
                ctrl.store.toggleContactMute(c.id);
                ctrl.refresh();
                Navigator.pop(ctx);
              },
            ),
            ListTile(
              leading: const Icon(Icons.archive_outlined),
              title: Text(ctrl.tr('بایگانی', 'Archive')),
              onTap: () {
                ctrl.store.toggleContactArchived(c.id);
                ctrl.refresh();
                Navigator.pop(ctx);
              },
            ),
            if (!c.isSelf)
              ListTile(
                leading: Icon(Icons.delete_outline_rounded, color: pal.danger),
                title: Text(
                  ctrl.tr('حذف کامل گفتگو', 'Delete chat'),
                  style: TextStyle(color: pal.danger),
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
    final archivedCount = ctrl.store.contacts.where((c) => c.archived && c.chatType == 'dm').length;
    final nearby = ctrl.node.nearbyPeers;

    return Container(
      color: pal.side,
      child: Column(
        children: [
          // Editorial Header
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 10, 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'S O T T O  ·  D I R E C T',
                        style: TextStyle(
                          fontSize: 9.5,
                          letterSpacing: 1.8,
                          fontWeight: FontWeight.w700,
                          color: pal.muted,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        ctrl.tr('پیام‌ها', 'Sotto'),
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w700,
                          color: pal.text,
                          height: 1.15,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Row(
                        children: [
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              color: pal.ok,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              ctrl.tr('متصل مستقیم · بدون سرور', 'Direct P2P · Serverless'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11.5, color: pal.muted),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                Material(
                  color: pal.accent,
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: widget.onOpenNewChat,
                    child: SizedBox(
                      width: 36,
                      height: 36,
                      child: Icon(Icons.add_rounded, color: pal.onAccent, size: 20),
                    ),
                  ),
                ),
                const SizedBox(width: 2),
                PopupMenuButton<String>(
                  icon: Icon(Icons.more_vert_rounded, color: pal.muted, size: 21),
                  color: pal.surface,
                  onSelected: (v) {
                    switch (v) {
                      case 'new':
                        widget.onOpenNewChat();
                      case 'connect':
                        widget.onOpenConnectHub(0);
                      case 'starred':
                        widget.onOpenStarred();
                      case 'archived':
                        widget.onOpenArchived();
                      case 'settings':
                        widget.onOpenSettings();
                      case 'lock':
                        ctrl.lockAppNow();
                    }
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 'new',
                      child: Text(ctrl.tr('گفتگوی جدید', 'New Chat')),
                    ),
                    PopupMenuItem(
                      value: 'connect',
                      child: Text(ctrl.tr('افزودن مخاطب (QR / شناسه)', 'Add Contact (QR / ID)')),
                    ),
                    PopupMenuItem(
                      value: 'starred',
                      child: Text(ctrl.tr('پیام‌های ستاره‌دار', 'Starred Messages')),
                    ),
                    PopupMenuItem(
                      value: 'archived',
                      child: Text(ctrl.tr('گفتگوهای بایگانی‌شده', 'Archived Chats')),
                    ),
                    PopupMenuItem(
                      value: 'settings',
                      child: Text(ctrl.tr('تنظیمات', 'Settings')),
                    ),
                    if (ctrl.store.hasLockPin)
                      PopupMenuItem(
                        value: 'lock',
                        child: Text(ctrl.tr('قفل برنامه', 'Lock Sotto')),
                      ),
                  ],
                ),
              ],
            ),
          ),

          // Soft 40px Search Pill
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 2, 14, 8),
            child: EditorialSearchPill(
              pal: pal,
              controller: _searchCtrl,
              hint: ctrl.tr('جست و جو', 'Search'),
              onChanged: (v) => setState(() => _query = v.trim()),
            ),
          ),

          // 4 Editorial Filter Chips (NO Groups / Channels)
          SizedBox(
            height: 34,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              children: [
                EditorialFilterChip(
                  pal: pal,
                  label: ctrl.tr('همه', 'All'),
                  selected: _filter == 'all',
                  onTap: () => setState(() => _filter = 'all'),
                ),
                const SizedBox(width: 7),
                EditorialFilterChip(
                  pal: pal,
                  label: ctrl.tr('خوانده‌نشده', 'Unread'),
                  selected: _filter == 'unread',
                  onTap: () => setState(() => _filter = 'unread'),
                ),
                const SizedBox(width: 7),
                EditorialFilterChip(
                  pal: pal,
                  label: ctrl.tr('علاقه‌مندی‌ها', 'Favourites'),
                  selected: _filter == 'fav',
                  onTap: () => setState(() => _filter = 'fav'),
                ),
                const SizedBox(width: 7),
                EditorialFilterChip(
                  pal: pal,
                  label: ctrl.tr('سنجاق‌شده', 'Pinned'),
                  selected: _filter == 'pinned',
                  onTap: () => setState(() => _filter = 'pinned'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Divider(color: pal.border, height: 1),

          // LAN Radar Banner
          if (nearby.isNotEmpty)
            InkWell(
              onTap: () => widget.onOpenConnectHub(1),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                decoration: BoxDecoration(
                  color: pal.accentSoft,
                  border: Border(bottom: BorderSide(color: pal.border)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.radar_rounded, size: 17, color: pal.accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        ctrl.tr(
                          '${nearby.length} دستگاه سوتو در وای‌فای پیدا شد',
                          '${nearby.length} Sotto device(s) found on Wi-Fi',
                        ),
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: pal.accent,
                        ),
                      ),
                    ),
                    Icon(Icons.chevron_right_rounded, size: 18, color: pal.accent),
                  ],
                ),
              ),
            ),

          // Archived Row
          if (archivedCount > 0 && _filter == 'all' && _query.isEmpty)
            InkWell(
              onTap: widget.onOpenArchived,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: pal.border)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.archive_outlined, size: 19, color: pal.muted),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Text(
                        ctrl.tr('بایگانی‌شده‌ها', 'Archived'),
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: pal.text,
                        ),
                      ),
                    ),
                    Text(
                      '$archivedCount',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: pal.accent,
                      ),
                    ),
                  ],
                ),
              ),
            ),

          // Chat List
          Expanded(
            child: contacts.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.chat_bubble_outline_rounded, size: 36, color: pal.muted),
                          const SizedBox(height: 10),
                          Text(
                            ctrl.tr('گفتگویی پیدا نشد', 'No conversations yet'),
                            style: TextStyle(fontSize: 14, color: pal.muted),
                          ),
                          const SizedBox(height: 12),
                          OutlinedButton.icon(
                            onPressed: () => widget.onOpenConnectHub(0),
                            icon: const Icon(Icons.person_add_alt_1_rounded, size: 17),
                            label: Text(ctrl.tr('افزودن مخاطب', 'Add Contact')),
                          ),
                        ],
                      ),
                    ),
                  )
                : ListView.builder(
                    itemCount: contacts.length,
                    itemBuilder: (_, i) {
                      final c = contacts[i];
                      final last = ctrl.store.getLastMessage(c.id);
                      final online = ctrl.node.isPeerOnline(c.id);
                      final typing = ctrl.node.isPeerTyping(c.id);
                      final active = widget.selectedPeerId == c.id;
                      final displayName = L10n.contactName(c, ctrl.lang);

                      final preview = typing
                          ? ctrl.tr('در حال نوشتن...', 'typing...')
                          : last == null
                              ? (c.isSelf
                                  ? ctrl.tr('یادداشت‌های رمزنگاری‌شده', 'Encrypted personal notes')
                                  : ctrl.tr('گفتگوی مستقیم رمزنگاری‌شده', 'Direct encrypted chat'))
                              : (last.body.isNotEmpty
                                  ? last.body
                                  : '[${last.kind}] ${last.fileName}');

                      return Material(
                        color: active ? pal.activeRow : Colors.transparent,
                        child: InkWell(
                          hoverColor: pal.rowHover,
                          onTap: () => widget.onSelectChat(c.id),
                          onLongPress: () => _showContactMenu(c),
                          onSecondaryTap: () => _showContactMenu(c),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                            decoration: BoxDecoration(
                              border: Border(
                                bottom: BorderSide(
                                  color: pal.border.withValues(alpha: 0.55),
                                ),
                              ),
                            ),
                            child: Row(
                              children: [
                                SottoAvatar(
                                  pal: pal,
                                  name: displayName,
                                  keySeed: c.id,
                                  avatarB64: c.avatarB64,
                                  radius: 23,
                                  isSelf: c.isSelf,
                                  online: online,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              displayName,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 14.5,
                                                fontWeight: FontWeight.w700,
                                                color: pal.text,
                                              ),
                                            ),
                                          ),
                                          if (c.muted)
                                            Padding(
                                              padding: const EdgeInsetsDirectional.only(end: 4),
                                              child: Icon(
                                                Icons.notifications_off_outlined,
                                                size: 14,
                                                color: pal.muted,
                                              ),
                                            ),
                                          if (last != null)
                                            Text(
                                              L10n.formatTime(last.timestamp),
                                              style: TextStyle(
                                                fontSize: 11,
                                                color: c.unread > 0 ? pal.accent : pal.muted,
                                                fontWeight: c.unread > 0
                                                    ? FontWeight.w700
                                                    : FontWeight.w400,
                                              ),
                                            ),
                                        ],
                                      ),
                                      const SizedBox(height: 3),
                                      Row(
                                        children: [
                                          if (last != null && last.fromMe && !typing) ...[
                                            TickIndicator(
                                              msg: last,
                                              mutedColor: pal.muted,
                                              readColor: pal.accent,
                                            ),
                                            const SizedBox(width: 4),
                                          ],
                                          Expanded(
                                            child: Text(
                                              preview,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 12.5,
                                                color: typing ? pal.accent : pal.muted,
                                                fontWeight: typing ? FontWeight.w600 : FontWeight.w400,
                                              ),
                                            ),
                                          ),
                                          if (c.pinned)
                                            Padding(
                                              padding: const EdgeInsetsDirectional.only(start: 4),
                                              child: Icon(
                                                Icons.push_pin_rounded,
                                                size: 13,
                                                color: pal.muted,
                                              ),
                                            ),
                                          if (c.unread > 0)
                                            Container(
                                              margin: const EdgeInsetsDirectional.only(start: 6),
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 7,
                                                vertical: 2,
                                              ),
                                              decoration: BoxDecoration(
                                                color: pal.accent,
                                                borderRadius: BorderRadius.circular(11),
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
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

/* ==================== 2. NEW CHAT / CONTACTS PANE ==================== */

class NewChatPane extends StatefulWidget {
  final AppController ctrl;
  final VoidCallback? onBack;
  final void Function(String peerId) onSelectChat;
  final void Function(int initialTab) onOpenConnectHub;

  const NewChatPane({
    super.key,
    required this.ctrl,
    this.onBack,
    required this.onSelectChat,
    required this.onOpenConnectHub,
  });

  @override
  State<NewChatPane> createState() => _NewChatPaneState();
}

class _NewChatPaneState extends State<NewChatPane> {
  final _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _showCreateGroupDialog() {
    final ctrl = widget.ctrl;
    final pal = ctrl.paletteFor(context);
    final nameCtrl = TextEditingController();
    final extraIdCtrl = TextEditingController();
    final dmContacts = ctrl.store.contacts.where((c) => !c.isSelf && c.chatType == 'dm').toList();
    final selectedPubs = <String>{};

    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          backgroundColor: pal.surface,
          title: Text(ctrl.tr('ساخت گروه جدید', 'New Group')),
          content: SizedBox(
            width: 340,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: nameCtrl,
                    autofocus: true,
                    decoration: InputDecoration(
                      labelText: ctrl.tr('نام گروه', 'Group Name'),
                      hintText: ctrl.tr('مثلاً: تیم پروژه', 'e.g. Project Team'),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: extraIdCtrl,
                    decoration: InputDecoration(
                      labelText: ctrl.tr('افزودن عضو با سوتو آی‌دی (اختیاری)', 'Add member by Sotto ID (optional)'),
                      hintText: 'sotto:... / SOT-...',
                    ),
                  ),
                  if (dmContacts.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      ctrl.tr('انتخاب اعضا از مخاطبین:', 'Select members from contacts:'),
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: pal.muted),
                    ),
                    const SizedBox(height: 6),
                    ...dmContacts.map((c) {
                      final checked = selectedPubs.contains(c.pubHex);
                      return CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        value: checked,
                        title: Text(L10n.contactName(c, ctrl.lang)),
                        onChanged: (v) => setDlg(() {
                          if (v == true) {
                            selectedPubs.add(c.pubHex);
                          } else {
                            selectedPubs.remove(c.pubHex);
                          }
                        }),
                      );
                    }),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(ctrl.tr('لغو', 'Cancel')),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: pal.accent,
                foregroundColor: pal.onAccent,
              ),
              onPressed: () {
                final g = ctrl.store.createGroupWithMembers(nameCtrl.text, selectedPubs.toList());
                if (extraIdCtrl.text.trim().isNotEmpty) {
                  ctrl.store.addGroupMemberById(g.id, extraIdCtrl.text.trim());
                }
                ctrl.refresh();
                Navigator.pop(ctx);
                widget.onSelectChat(g.id);
              },
              child: Text(ctrl.tr('ساخت گروه', 'Create Group')),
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
    final meName = ctrl.store.me?.displayName ?? '';
    final selfContact = ctrl.store.contacts.where((c) => c.isSelf).firstOrNull;
    final peers = ctrl.store.contacts.where((c) {
      if (c.isSelf || c.chatType != 'dm') return false;
      if (_query.isEmpty) return true;
      return L10n.contactName(c, ctrl.lang).toLowerCase().contains(_query.toLowerCase());
    }).toList();
    peers.sort((a, b) => L10n.contactName(a, ctrl.lang).compareTo(L10n.contactName(b, ctrl.lang)));
    final onlineCount = peers.where((c) => ctrl.node.isPeerOnline(c.id)).length;
    final nearbyCount = ctrl.node.nearbyPeers.length;

    return Container(
      color: pal.side,
      child: Column(
        children: [
          EditorialSubHeader(
            pal: pal,
            title: ctrl.tr('گفتگوی جدید', 'New Chat'),
            onBack: widget.onBack,
            trailing: IconButton(
              tooltip: ctrl.tr('افزودن مخاطب جدید', 'Add New Contact'),
              onPressed: () => widget.onOpenConnectHub(0),
              icon: Icon(Icons.person_add_alt_1_rounded, color: pal.accent, size: 21),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
            child: EditorialSearchPill(
              pal: pal,
              controller: _searchCtrl,
              hint: ctrl.tr('جستجوی مخاطبین...', 'Search contacts...'),
              accentBorder: true,
              onChanged: (v) => setState(() => _query = v.trim()),
            ),
          ),
          Expanded(
            child: ListView(
              children: [
                EditorialCircleActionRow(
                  pal: pal,
                  icon: Icons.person_add_alt_1_rounded,
                  title: ctrl.tr('اضافه کردن کانتکت', 'New Contact'),
                  subtitle: ctrl.tr('کد QR، شناسهٔ سوتو یا IP مستقیم', 'QR code, Sotto ID or direct IP'),
                  onTap: () => widget.onOpenConnectHub(0),
                ),
                EditorialCircleActionRow(
                  pal: pal,
                  icon: Icons.group_add_rounded,
                  title: ctrl.tr('اضافه کردن گروه', 'New Group'),
                  subtitle: ctrl.tr('گروه رمزنگاری‌شده با مدیریت ادمین', 'Encrypted group with admin roles'),
                  onTap: _showCreateGroupDialog,
                ),
                EditorialCircleActionRow(
                  pal: pal,
                  icon: Icons.wifi_tethering_rounded,
                  title: ctrl.tr('دستگاه‌های نزدیک در وای‌فای', 'Nearby Wi-Fi Devices'),
                  subtitle: nearbyCount > 0
                      ? ctrl.tr('$nearbyCount دستگاه آمادهٔ اتصال', '$nearbyCount device(s) ready')
                      : ctrl.tr('جستجوی مستقیم بدون اینترنت', 'Direct LAN discovery without internet'),
                  onTap: () => widget.onOpenConnectHub(1),
                ),
                EditorialCircleActionRow(
                  pal: pal,
                  icon: Icons.graphic_eq_rounded,
                  title: ctrl.tr('اتصال با نغمهٔ صوتی', 'Connect via Sound Chime'),
                  subtitle: ctrl.tr('تبادل کلید از طریق صدا', 'Acoustic key exchange'),
                  onTap: () => widget.onOpenConnectHub(2),
                ),
                if (selfContact != null) ...[
                  const Divider(),
                  InkWell(
                    onTap: () => widget.onSelectChat(selfContact.id),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                      child: Row(
                        children: [
                          SottoAvatar(
                            pal: pal,
                            name: meName,
                            keySeed: selfContact.id,
                            avatarB64: ctrl.store.prefs.avatarB64,
                            radius: 22,
                            isSelf: true,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  ctrl.lang == 'fa'
                                      ? (meName.isNotEmpty ? '$meName (شما)' : 'پیام‌های من (شما)')
                                      : (meName.isNotEmpty ? '$meName (You)' : 'Saved Notes (You)'),
                                  style: TextStyle(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w700,
                                    color: pal.text,
                                  ),
                                ),
                                Text(
                                  ctrl.tr('پیام به خودتان', 'Message yourself'),
                                  style: TextStyle(fontSize: 12, color: pal.muted),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                const Divider(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: Row(
                    children: [
                      Text(
                        ctrl.tr('مخاطبین روی سوتو', 'CONTACTS ON SOTTO'),
                        style: TextStyle(
                          fontSize: 11,
                          letterSpacing: 0.7,
                          fontWeight: FontWeight.w700,
                          color: pal.muted,
                        ),
                      ),
                      const Spacer(),
                      if (onlineCount > 0)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: pal.okSoft,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            ctrl.tr('$onlineCount آنلاین', '$onlineCount online'),
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: pal.ok,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (peers.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      ctrl.tr('هنوز مخاطبی اضافه نشده است.', 'No contacts added yet.'),
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, color: pal.muted),
                    ),
                  )
                else
                  ...peers.map((c) {
                    final online = ctrl.node.isPeerOnline(c.id);
                    final name = L10n.contactName(c, ctrl.lang);
                    return InkWell(
                      onTap: () => widget.onSelectChat(c.id),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                        child: Row(
                          children: [
                            SottoAvatar(
                              pal: pal,
                              name: name,
                              keySeed: c.id,
                              avatarB64: c.avatarB64,
                              radius: 21,
                              online: online,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    name,
                                    style: TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w600,
                                      color: pal.text,
                                    ),
                                  ),
                                  Text(
                                    online
                                        ? ctrl.tr('آنلاین', 'Online')
                                        : (c.bio.isNotEmpty
                                            ? c.bio
                                            : L10n.formatLastSeen(c.lastSeen, ctrl.lang)),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: online ? pal.ok : pal.muted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/* ==================== 3. CALLS PANE ==================== */

class CallsPane extends StatelessWidget {
  final AppController ctrl;
  final void Function(int initialTab) onOpenConnectHub;

  const CallsPane({
    super.key,
    required this.ctrl,
    required this.onOpenConnectHub,
  });

  @override
  Widget build(BuildContext context) {
    final pal = ctrl.paletteFor(context);
    final peers = ctrl.store.contacts.where((c) => !c.isSelf && c.chatType == 'dm').toList();

    return Container(
      color: pal.side,
      child: Column(
        children: [
          EditorialSubHeader(
            pal: pal,
            title: ctrl.tr('تماس‌ها', 'Calls'),
          ),
          Expanded(
            child: ListView(
              children: [
                EditorialSectionHeader(title: ctrl.tr('علاقه‌مندی‌ها', 'Favourites'), pal: pal),
                EditorialCircleActionRow(
                  pal: pal,
                  icon: Icons.add_call,
                  title: ctrl.tr('افزودن مخاطب برای تماس', 'Add contact for voice call'),
                  subtitle: ctrl.tr('تماس صوتی مستقیم و رمزنگاری‌شده', 'Direct end-to-end encrypted voice call'),
                  onTap: () => onOpenConnectHub(0),
                ),
                const Divider(),
                EditorialSectionHeader(
                  title: ctrl.tr('مخاطبین آمادهٔ تماس صوتی', 'Ready for Voice Call'),
                  pal: pal,
                ),
                if (peers.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(28),
                    child: Column(
                      children: [
                        Icon(Icons.call_outlined, size: 36, color: pal.muted),
                        const SizedBox(height: 10),
                        Text(
                          ctrl.tr(
                            'برای برقراری تماس صوتی، ابتدا مخاطبی اضافه کنید.',
                            'Add a contact to start encrypted P2P voice calls.',
                          ),
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 13, color: pal.muted),
                        ),
                      ],
                    ),
                  )
                else
                  ...peers.map((c) {
                    final online = ctrl.node.isPeerOnline(c.id);
                    final name = L10n.contactName(c, ctrl.lang);
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      child: Row(
                        children: [
                          SottoAvatar(
                            pal: pal,
                            name: name,
                            keySeed: c.id,
                            avatarB64: c.avatarB64,
                            radius: 21,
                            online: online,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  name,
                                  style: TextStyle(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w600,
                                    color: pal.text,
                                  ),
                                ),
                                Text(
                                  online
                                      ? ctrl.tr('آمادهٔ تماس', 'Available')
                                      : L10n.formatLastSeen(c.lastSeen, ctrl.lang),
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: online ? pal.ok : pal.muted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: ctrl.tr('تماس صوتی', 'Voice call'),
                            onPressed: () => ctrl.startOutgoingCall(c),
                            icon: Icon(Icons.call_rounded, color: pal.accent),
                          ),
                        ],
                      ),
                    );
                  }),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/* ==================== 4. SETTINGS HUB PANE ==================== */

class SettingsHubPane extends StatefulWidget {
  final AppController ctrl;
  final VoidCallback onOpenProfile;
  final VoidCallback onOpenNetwork;
  final VoidCallback onOpenPrivacy;
  final VoidCallback onOpenChats;
  final VoidCallback onOpenStarred;
  final VoidCallback onOpenAbout;

  const SettingsHubPane({
    super.key,
    required this.ctrl,
    required this.onOpenProfile,
    required this.onOpenNetwork,
    required this.onOpenPrivacy,
    required this.onOpenChats,
    required this.onOpenStarred,
    required this.onOpenAbout,
  });

  @override
  State<SettingsHubPane> createState() => _SettingsHubPaneState();
}

class _SettingsHubPaneState extends State<SettingsHubPane> {
  final _searchCtrl = TextEditingController();
  String _q = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.ctrl;
    final pal = ctrl.paletteFor(context);
    final me = ctrl.store.me;
    final displayName = me?.displayName ?? ctrl.tr('کاربر سوتو', 'Sotto User');
    final bio = ctrl.store.prefs.bio.trim();

    final items = <({IconData icon, String title, String sub, VoidCallback onTap})>[
      (
        icon: Icons.person_outline_rounded,
        title: ctrl.tr('پروفایل', 'Profile'),
        sub: ctrl.tr('نام نمایشی، بیو و کلمات هویت', 'Display name, bio & identity words'),
        onTap: widget.onOpenProfile,
      ),
      (
        icon: Icons.hub_outlined,
        title: ctrl.tr('شبکه و رله‌ها', 'Network & Relays'),
        sub: ctrl.tr('DHT، رله‌های کور و گرهٔ شخصی', 'DHT, blind relays & personal bridge'),
        onTap: widget.onOpenNetwork,
      ),
      (
        icon: Icons.lock_outline_rounded,
        title: ctrl.tr('حریم خصوصی', 'Privacy'),
        sub: ctrl.tr('رمز ورود، رمز نابودی اضطراری و قفل', 'App lock PIN, duress wipe & security'),
        onTap: widget.onOpenPrivacy,
      ),
      (
        icon: Icons.palette_outlined,
        title: ctrl.tr('گفتگوها و زبان', 'Chats & Language'),
        sub: ctrl.tr('پوسته، رنگ تأکید، زبان و چیدمان', 'Theme, accent color, language & layout'),
        onTap: widget.onOpenChats,
      ),
      (
        icon: Icons.star_outline_rounded,
        title: ctrl.tr('پیام‌های ستاره‌دار', 'Starred Messages'),
        sub: ctrl.tr('پیام‌های نشان‌شده در گفتگوها', 'Bookmarked messages across chats'),
        onTap: widget.onOpenStarred,
      ),
      (
        icon: Icons.info_outline_rounded,
        title: ctrl.tr('دربارهٔ برنامه', 'About App'),
        sub: ctrl.tr('معرفی، گیت‌هاب، حمایت TON و به‌روزرسانی', 'Intro, GitHub, TON donation & updates'),
        onTap: widget.onOpenAbout,
      ),
    ].where((item) {
      if (_q.isEmpty) return true;
      final lq = _q.toLowerCase();
      return item.title.toLowerCase().contains(lq) || item.sub.toLowerCase().contains(lq);
    }).toList();

    return Container(
      color: pal.side,
      child: Column(
        children: [
          EditorialSubHeader(
            pal: pal,
            title: ctrl.tr('تنظیمات', 'Settings'),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
            child: EditorialSearchPill(
              pal: pal,
              controller: _searchCtrl,
              hint: ctrl.tr('جستجو در تنظیمات...', 'Search settings...'),
              accentBorder: true,
              onChanged: (v) => setState(() => _q = v.trim()),
            ),
          ),
          Expanded(
            child: ListView(
              children: [
                if (_q.isEmpty) ...[
                  const SizedBox(height: 12),
                  // Signature Editorial Thought-Bubble Bio above 118px Hero Avatar
                  Center(
                    child: GestureDetector(
                      onTap: widget.onOpenProfile,
                      child: Column(
                        children: [
                          Container(
                            constraints: const BoxConstraints(maxWidth: 240),
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                            decoration: BoxDecoration(
                              color: pal.card,
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(color: pal.border),
                            ),
                            child: Text(
                              bio.isNotEmpty
                                  ? bio
                                  : ctrl.tr('در دسترس در سوتو', 'Available on Sotto'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 12, color: pal.muted),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              color: pal.card,
                              shape: BoxShape.circle,
                              border: Border.all(color: pal.border),
                            ),
                          ),
                          const SizedBox(height: 6),
                          SottoAvatar(
                            pal: pal,
                            name: displayName,
                            keySeed: me?.pubHex ?? 'me',
                            avatarB64: ctrl.store.prefs.avatarB64,
                            radius: 56,
                            isSelf: true,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            displayName,
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              color: pal.text,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            ctrl.tr('هویت پساکوانتومی ML-KEM-768', 'Post-Quantum Identity · ML-KEM-768'),
                            style: TextStyle(fontSize: 11.5, color: pal.muted),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Divider(color: pal.border, height: 1),
                ],
                ...items.map(
                  (it) => EditorialNavRow(
                    pal: pal,
                    icon: it.icon,
                    title: it.title,
                    subtitle: it.sub,
                    onTap: it.onTap,
                  ),
                ),
                const SizedBox(height: 20),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/* ==================== 5. DESKTOP EMPTY DASHBOARD STAGE ==================== */

class EmptyDashboardStage extends StatelessWidget {
  final AppController ctrl;
  final VoidCallback onNewChat;
  final VoidCallback onOpenSavedNotes;
  final void Function(int initialTab) onOpenConnectHub;
  final VoidCallback onOpenCalls;

  const EmptyDashboardStage({
    super.key,
    required this.ctrl,
    required this.onNewChat,
    required this.onOpenSavedNotes,
    required this.onOpenConnectHub,
    required this.onOpenCalls,
  });

  @override
  Widget build(BuildContext context) {
    final pal = ctrl.paletteFor(context);

    return Container(
      color: pal.bg,
      child: Column(
        children: [
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // 370px Editorial Hero Card
                    Container(
                      width: 370,
                      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 30),
                      decoration: BoxDecoration(
                        color: pal.surface,
                        borderRadius: BorderRadius.circular(22),
                        border: Border.all(color: pal.border),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: pal.isDark ? 0.28 : 0.05),
                            blurRadius: 24,
                            offset: const Offset(0, 10),
                          ),
                        ],
                      ),
                      child: Column(
                        children: [
                          SottoBrandMark(pal: pal, size: 74),
                          const SizedBox(height: 18),
                          Text(
                            ctrl.tr('گفتگو و تماس صوتی مستقیم', 'Direct Encrypted Messaging & Calls'),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 18.5,
                              fontWeight: FontWeight.w700,
                              color: pal.text,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            ctrl.tr(
                              'بدون سرور مرکزی، با رمزنگاری هیبریدی پساکوانتومی و ارتباط مستقیم همتا‌به‌همتا.',
                              'Zero central servers. Hybrid post-quantum encryption with direct peer-to-peer delivery.',
                            ),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 13,
                              height: 1.55,
                              color: pal.muted,
                            ),
                          ),
                          const SizedBox(height: 20),
                          Material(
                            color: pal.accentSoft,
                            borderRadius: BorderRadius.circular(22),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(22),
                              onTap: onNewChat,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 10),
                                child: Text(
                                  ctrl.tr('شروع گفتگوی جدید', 'Start New Chat'),
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                    color: pal.accent,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 28),
                    // 4 Circular 56px Quick-Action Buttons
                    Wrap(
                      spacing: 24,
                      runSpacing: 16,
                      alignment: WrapAlignment.center,
                      children: [
                        _QuickCircle(
                          pal: pal,
                          icon: Icons.bookmark_outline_rounded,
                          label: ctrl.tr('پیام‌های من', 'Saved Notes'),
                          onTap: onOpenSavedNotes,
                        ),
                        _QuickCircle(
                          pal: pal,
                          icon: Icons.person_add_alt_1_rounded,
                          label: ctrl.tr('افزودن مخاطب', 'Add Contact'),
                          onTap: () => onOpenConnectHub(0),
                        ),
                        _QuickCircle(
                          pal: pal,
                          icon: Icons.qr_code_2_rounded,
                          label: ctrl.tr('شناسهٔ دعوت من', 'My Invite ID'),
                          onTap: () => onOpenConnectHub(0),
                        ),
                        _QuickCircle(
                          pal: pal,
                          icon: Icons.call_outlined,
                          label: ctrl.tr('تماس جدید', 'New Call'),
                          onTap: onOpenCalls,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
          // Bottom E2EE Lock Line
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.lock_outline_rounded, size: 13, color: pal.muted),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    ctrl.tr(
                      'رمزنگاری سرتاسری پساکوانتومی (ML-KEM-768 + X25519) · بدون سرور مرکزی',
                      'End-to-end post-quantum encrypted (ML-KEM-768 + X25519) · Zero servers',
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 11.5, color: pal.muted),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _QuickCircle extends StatelessWidget {
  final SottoPalette pal;
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _QuickCircle({
    required this.pal,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 54,
              height: 54,
              decoration: BoxDecoration(
                color: pal.surface,
                shape: BoxShape.circle,
                border: Border.all(color: pal.border),
              ),
              child: Icon(icon, size: 22, color: pal.text),
            ),
            const SizedBox(height: 8),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: pal.muted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
