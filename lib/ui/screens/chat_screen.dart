import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../../data/models.dart';
import '../app_controller.dart';
import '../l10n.dart';
import '../sotto_theme.dart';
import '../widgets/common_widgets.dart';

class ChatScreen extends StatefulWidget {
  final AppController ctrl;
  final String peerId;
  final VoidCallback onBack;
  final VoidCallback onOpenProfile;
  final bool embedded;

  const ChatScreen({
    super.key,
    required this.ctrl,
    required this.peerId,
    required this.onBack,
    required this.onOpenProfile,
    this.embedded = false,
  });

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _inputCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  final _searchCtrl = TextEditingController();
  MessageRecord? _replyTo;
  MessageRecord? _editing;
  final Set<String> _selectedIds = {};
  bool _showScrollDown = false;
  bool _searchOpen = false;
  bool _emojiOpen = false;
  String _searchQuery = '';
  String? _highlightedMsgId;
  int _lastMsgCount = 0;

  static const _quickEmojis = [
    '😀', '😂', '❤️', '👍', '🙏', '🔥', '👏',
    '😍', '🤔', '😮', '😢', '🎉', '✨', '🤝',
  ];

  @override
  void initState() {
    super.initState();
    widget.ctrl.setActiveChat(widget.peerId);
    _lastMsgCount = widget.ctrl.store.getMessages(widget.peerId).length;
    _scrollCtrl.addListener(_onScroll);
    _inputCtrl.addListener(_onInputChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom(jump: true));
  }

  @override
  void didUpdateWidget(covariant ChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.peerId != widget.peerId) {
      widget.ctrl.setActiveChat(widget.peerId);
      _selectedIds.clear();
      _replyTo = null;
      _editing = null;
      _searchOpen = false;
      _searchQuery = '';
      _searchCtrl.clear();
      _emojiOpen = false;
      _lastMsgCount = widget.ctrl.store.getMessages(widget.peerId).length;
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom(jump: true));
    } else {
      final newCount = widget.ctrl.store.getMessages(widget.peerId).length;
      if (newCount > _lastMsgCount) {
        _lastMsgCount = newCount;
        // Telegram-style auto-scroll: only pull down if user is already near bottom
        if (!_showScrollDown) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
        }
      }
    }
  }

  @override
  void dispose() {
    if (widget.ctrl.node.activeChatPeerId == widget.peerId) {
      widget.ctrl.setActiveChat(null);
    }
    _scrollCtrl.dispose();
    _inputCtrl.removeListener(_onInputChanged);
    _inputCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onInputChanged() {
    if (mounted) setState(() {});
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    final dist = _scrollCtrl.position.maxScrollExtent - _scrollCtrl.offset;
    final show = dist > 160;
    if (show != _showScrollDown) setState(() => _showScrollDown = show);
  }

  void _scrollToBottom({bool jump = false}) {
    if (!_scrollCtrl.hasClients) return;
    final target = _scrollCtrl.position.maxScrollExtent;
    if (jump) {
      _scrollCtrl.jumpTo(target);
    } else {
      _scrollCtrl.animateTo(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    }
  }

  void _highlightMessage(String msgId) {
    setState(() => _highlightedMsgId = msgId);
    Future.delayed(const Duration(milliseconds: 1400), () {
      if (mounted && _highlightedMsgId == msgId) {
        setState(() => _highlightedMsgId = null);
      }
    });
  }

  void _send() {
    final c = widget.ctrl.store.findContact(widget.peerId);
    if (c == null) return;
    final text = _inputCtrl.text.trim();
    if (text.isEmpty) return;

    if (_editing != null) {
      widget.ctrl.node.editSentMessage(c, _editing!.id, text);
      setState(() {
        _editing = null;
        _inputCtrl.clear();
      });
      return;
    }

    if (c.keyChangedWarning) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            widget.ctrl.tr(
              'ابتدا تغییر کلید امنیتی را در اطلاعات مخاطب تأیید کنید.',
              'Verify the changed security key before sending.',
            ),
          ),
        ),
      );
      return;
    }

    widget.ctrl.node.sendTextFast(c, text, replyTo: _replyTo);
    setState(() {
      _replyTo = null;
      _emojiOpen = false;
      _inputCtrl.clear();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
  }

  void _showMessageActions(ContactRecord c, MessageRecord m) {
    final ctrl = widget.ctrl;
    final pal = ctrl.paletteFor(context);
    const emojis = ['👍', '❤️', '😂', '😮', '😢', '🙏'];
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
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: emojis.map((em) {
                  final picked = m.reaction == em;
                  return InkWell(
                    borderRadius: BorderRadius.circular(24),
                    onTap: () {
                      ctrl.node.sendReaction(c, m.id, picked ? '' : em);
                      Navigator.pop(ctx);
                    },
                    child: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: picked ? pal.accentSoft : Colors.transparent,
                        shape: BoxShape.circle,
                      ),
                      child: Text(em, style: const TextStyle(fontSize: 22)),
                    ),
                  );
                }).toList(),
              ),
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.reply_rounded),
              title: Text(ctrl.tr('پاسخ', 'Reply')),
              onTap: () {
                Navigator.pop(ctx);
                setState(() {
                  _editing = null;
                  _replyTo = m;
                });
              },
            ),
            if (m.body.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.copy_rounded),
                title: Text(ctrl.tr('کپی متن', 'Copy text')),
                onTap: () {
                  Clipboard.setData(ClipboardData(text: m.body));
                  Navigator.pop(ctx);
                },
              ),
            if (m.fromMe && m.kind == 'text')
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: Text(ctrl.tr('ویرایش', 'Edit')),
                onTap: () {
                  Navigator.pop(ctx);
                  setState(() {
                    _replyTo = null;
                    _editing = m;
                    _inputCtrl.text = m.body;
                  });
                },
              ),
            ListTile(
              leading: Icon(m.starred ? Icons.star : Icons.star_border_rounded),
              title: Text(
                m.starred
                    ? ctrl.tr('برداشتن ستاره', 'Unstar')
                    : ctrl.tr('ستاره‌دار کردن', 'Star message'),
              ),
              onTap: () {
                ctrl.store.toggleMessageStar(m.id);
                ctrl.refresh();
                Navigator.pop(ctx);
              },
            ),
            ListTile(
              leading: Icon(m.pinned ? Icons.push_pin_outlined : Icons.push_pin),
              title: Text(
                m.pinned
                    ? ctrl.tr('برداشتن سنجاق', 'Unpin')
                    : ctrl.tr('سنجاق پیام', 'Pin message'),
              ),
              onTap: () {
                ctrl.store.toggleMessagePin(m.id);
                ctrl.refresh();
                Navigator.pop(ctx);
              },
            ),
            ListTile(
              leading: const Icon(Icons.forward_rounded),
              title: Text(ctrl.tr('فوروارد', 'Forward')),
              onTap: () {
                Navigator.pop(ctx);
                _showForwardDialog(m);
              },
            ),
            ListTile(
              leading: const Icon(Icons.checklist_rounded),
              title: Text(ctrl.tr('انتخاب چندتایی', 'Select')),
              onTap: () {
                Navigator.pop(ctx);
                setState(() => _selectedIds.add(m.id));
              },
            ),
            ListTile(
              leading: Icon(Icons.delete_outline_rounded, color: pal.danger),
              title: Text(
                ctrl.tr('حذف برای من', 'Delete for me'),
                style: TextStyle(color: pal.danger),
              ),
              onTap: () {
                ctrl.store.removeMessage(m.id);
                ctrl.refresh();
                Navigator.pop(ctx);
              },
            ),
            if (m.fromMe && !c.isSelf)
              ListTile(
                leading: Icon(Icons.delete_forever_outlined, color: pal.danger),
                title: Text(
                  ctrl.tr('حذف برای همه (بدون ردپا)', 'Delete for everyone'),
                  style: TextStyle(color: pal.danger),
                ),
                onTap: () {
                  ctrl.node.deleteMessageForEveryone(c, m.id);
                  Navigator.pop(ctx);
                },
              ),
          ],
        ),
      ),
    );
  }

  void _showForwardDialog(MessageRecord m) {
    final ctrl = widget.ctrl;
    final targets = ctrl.store.contacts.where((x) => !x.archived && x.chatType == 'dm').toList();
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctrl.tr('فوروارد به...', 'Forward to...')),
        content: SizedBox(
          width: 300,
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: targets.length,
            itemBuilder: (_, i) {
              final t = targets[i];
              final name = L10n.contactName(t, ctrl.lang);
              return ListTile(
                title: Text(name),
                onTap: () {
                  ctrl.node.sendTextFast(
                    t,
                    m.body.isNotEmpty ? m.body : m.fileName,
                  );
                  Navigator.pop(ctx);
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(ctrl.tr('فوروارد شد به $name', 'Forwarded to $name')),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }

  void _showAttachSheet(ContactRecord c) {
    final ctrl = widget.ctrl;
    final pal = ctrl.paletteFor(context);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: pal.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: Icon(Icons.contact_page_outlined, color: pal.accent),
                title: Text(ctrl.tr('معرفی یک مخاطب', 'Introduce a contact')),
                onTap: () {
                  Navigator.pop(ctx);
                  final others = ctrl.store.contacts
                      .where((x) => !x.isSelf && x.id != c.id && x.chatType == 'dm')
                      .toList();
                  if (others.isEmpty) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(ctrl.tr('مخاطب دیگری موجود نیست', 'No other contacts yet')),
                      ),
                    );
                    return;
                  }
                  showDialog<void>(
                    context: context,
                    builder: (dctx) => AlertDialog(
                      title: Text(ctrl.tr('انتخاب مخاطب', 'Pick contact to share')),
                      content: SizedBox(
                        width: 280,
                        child: ListView.builder(
                          shrinkWrap: true,
                          itemCount: others.length,
                          itemBuilder: (_, i) => ListTile(
                            title: Text(L10n.contactName(others[i], ctrl.lang)),
                            onTap: () {
                              ctrl.node.sendIntro(c, others[i]);
                              Navigator.pop(dctx);
                            },
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
              ListTile(
                leading: Icon(Icons.mic_none_rounded, color: pal.accent),
                title: Text(ctrl.tr('ارسال یادداشت صوتی', 'Send voice note')),
                onTap: () {
                  Navigator.pop(ctx);
                  ctrl.node.sendBytesAsFileFast(
                    c,
                    'voice_${DateTime.now().millisecondsSinceEpoch}.wav',
                    'audio/wav',
                    'voice',
                    Uint8List(160),
                    durSec: 3,
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.ctrl;
    final pal = ctrl.paletteFor(context);
    final c = ctrl.store.findContact(widget.peerId);
    if (c == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => widget.onBack());
      return const SizedBox.shrink();
    }

    final displayName = L10n.contactName(c, ctrl.lang);
    final allMsgs = ctrl.store.getMessages(c.id);
    final msgs = _searchQuery.isEmpty
        ? allMsgs
        : allMsgs
            .where((m) =>
                m.body.toLowerCase().contains(_searchQuery.toLowerCase()) ||
                m.fileName.toLowerCase().contains(_searchQuery.toLowerCase()))
            .toList();
    final online = ctrl.node.isPeerOnline(c.id);
    final typing = ctrl.node.isPeerTyping(c.id);
    MessageRecord? pinnedMsg;
    for (final m in allMsgs) {
      if (m.pinned) pinnedMsg = m;
    }

    final subText = c.isSelf
        ? ctrl.tr('یادداشت‌های رمزنگاری‌شدهٔ محلی', 'Encrypted local notes')
        : typing
            ? ctrl.tr('در حال نوشتن...', 'typing...')
            : online
                ? ctrl.tr('آنلاین', 'Online')
                : L10n.formatLastSeen(c.lastSeen, ctrl.lang);

    final hasText = _inputCtrl.text.trim().isNotEmpty;

    final content = Column(
      children: [
        // 64px Editorial Chat Header (or Multi-Select Bar)
        Container(
          height: 62,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: pal.header,
            border: Border(bottom: BorderSide(color: pal.border)),
          ),
          child: _selectedIds.isNotEmpty
              ? Row(
                  children: [
                    IconButton(
                      onPressed: () => setState(() => _selectedIds.clear()),
                      icon: Icon(Icons.close_rounded, color: pal.text),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '${_selectedIds.length} ${ctrl.tr("انتخاب‌شده", "selected")}',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        color: pal.text,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: ctrl.tr('کپی', 'Copy'),
                      onPressed: () {
                        final selected = allMsgs.where((m) => _selectedIds.contains(m.id));
                        final joined = selected
                            .map((m) => m.body)
                            .where((b) => b.isNotEmpty)
                            .join('\n');
                        if (joined.isNotEmpty) {
                          Clipboard.setData(ClipboardData(text: joined));
                        }
                        setState(() => _selectedIds.clear());
                      },
                      icon: Icon(Icons.copy_rounded, color: pal.text, size: 20),
                    ),
                    IconButton(
                      tooltip: ctrl.tr('حذف', 'Delete'),
                      onPressed: () {
                        for (final id in _selectedIds) {
                          ctrl.store.removeMessage(id);
                        }
                        ctrl.refresh();
                        setState(() => _selectedIds.clear());
                      },
                      icon: Icon(Icons.delete_outline_rounded, color: pal.danger, size: 21),
                    ),
                  ],
                )
              : Row(
                  children: [
                    if (!widget.embedded)
                      IconButton(
                        onPressed: widget.onBack,
                        icon: Icon(Icons.arrow_back_rounded, color: pal.text),
                      ),
                    Expanded(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: widget.onOpenProfile,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                          child: Row(
                            children: [
                              SottoAvatar(
                                pal: pal,
                                name: displayName,
                                keySeed: c.id,
                                avatarB64: c.avatarB64,
                                radius: 19,
                                isSelf: c.isSelf,
                                online: online,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Flexible(
                                          child: Text(
                                            displayName,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 15,
                                              fontWeight: FontWeight.w700,
                                              color: pal.headerText,
                                            ),
                                          ),
                                        ),
                                        if (c.pc4.isPostQuantumActive) ...[
                                          const SizedBox(width: 5),
                                          Icon(
                                            Icons.shield_outlined,
                                            size: 14,
                                            color: pal.accent,
                                          ),
                                        ],
                                      ],
                                    ),
                                    Text(
                                      subText,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: typing || online ? pal.ok : pal.headerSub,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (!c.isSelf)
                      IconButton(
                        tooltip: ctrl.tr('تماس صوتی', 'Voice call'),
                        onPressed: () => ctrl.startOutgoingCall(c),
                        icon: Icon(Icons.call_outlined, color: pal.muted, size: 21),
                      ),
                    IconButton(
                      tooltip: ctrl.tr('جستجو در گفتگو', 'Search in chat'),
                      onPressed: () {
                        setState(() {
                          _searchOpen = !_searchOpen;
                          if (!_searchOpen) {
                            _searchQuery = '';
                            _searchCtrl.clear();
                          }
                        });
                      },
                      icon: Icon(
                        _searchOpen ? Icons.search_off_rounded : Icons.search_rounded,
                        color: _searchOpen ? pal.accent : pal.muted,
                        size: 21,
                      ),
                    ),
                    PopupMenuButton<String>(
                      icon: Icon(Icons.more_vert_rounded, color: pal.muted, size: 21),
                      color: pal.surface,
                      onSelected: (v) {
                        if (v == 'profile') widget.onOpenProfile();
                        if (v == 'clear') {
                          ctrl.store.clearChatMessages(c.id);
                          ctrl.refresh();
                        }
                      },
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          value: 'profile',
                          child: Text(ctrl.tr('اطلاعات مخاطب', 'Contact info')),
                        ),
                        PopupMenuItem(
                          value: 'clear',
                          child: Text(ctrl.tr('پاک کردن تاریخچه', 'Clear history')),
                        ),
                      ],
                    ),
                  ],
                ),
        ),

        // In-Chat Search Bar
        if (_searchOpen)
          Container(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
            decoration: BoxDecoration(
              color: pal.surface,
              border: Border(bottom: BorderSide(color: pal.border)),
            ),
            child: EditorialSearchPill(
              pal: pal,
              controller: _searchCtrl,
              hint: ctrl.tr('جستجو در پیام‌ها...', 'Search messages...'),
              accentBorder: true,
              onChanged: (v) => setState(() => _searchQuery = v.trim()),
            ),
          ),

        // Key Changed Warning Banner
        if (c.keyChangedWarning)
          KeyChangedBanner(
            pal: pal,
            text: ctrl.tr(
              'کلید امنیتی این مخاطب تغییر کرده است. ارسال پیام تا تأیید مسدود است.',
              'Security key changed. Sending is blocked until you verify Safety Words.',
            ),
            actionLabel: ctrl.tr('بررسی', 'Verify'),
            onVerify: widget.onOpenProfile,
          ),

        // Pinned Message Bar
        if (pinnedMsg != null)
          InkWell(
            onTap: () => _highlightMessage(pinnedMsg!.id),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: pal.surface,
                border: Border(bottom: BorderSide(color: pal.border)),
              ),
              child: Row(
                children: [
                  Icon(Icons.push_pin_rounded, size: 15, color: pal.accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      pinnedMsg.body,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5, color: pal.text),
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: () {
                      ctrl.store.toggleMessagePin(pinnedMsg!.id);
                      ctrl.refresh();
                    },
                    icon: const Icon(Icons.close_rounded, size: 16),
                  ),
                ],
              ),
            ),
          ),

        // Messages Stage
        Expanded(
          child: Stack(
            children: [
              msgs.isEmpty
                  ? Center(
                      child: Container(
                        margin: const EdgeInsets.all(24),
                        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                        decoration: BoxDecoration(
                          color: pal.card,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: pal.border),
                        ),
                        child: Text(
                          _searchQuery.isNotEmpty
                              ? ctrl.tr('پیامی با این عبارت پیدا نشد.', 'No matching messages.')
                              : c.pc4.hasPeerPqEk
                                  ? ctrl.tr(
                                      'امنیت پساکوانتومی ML-KEM-768 + X25519 فعال است.',
                                      'Post-Quantum ML-KEM-768 + X25519 encryption ready.',
                                    )
                                  : ctrl.tr(
                                      'پیام‌ها به‌صورت سرتاسری روی دستگاه شما رمزگذاری می‌شوند.',
                                      'Messages are end-to-end encrypted directly between peers.',
                                    ),
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 12.5, color: pal.muted),
                        ),
                      ),
                    )
                  : ListView.builder(
                      controller: _scrollCtrl,
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 16),
                      itemCount: msgs.length,
                      itemBuilder: (_, i) {
                        final m = msgs[i];
                        final prev = i > 0 ? msgs[i - 1] : null;
                        final showDate = prev == null ||
                            L10n.formatDateLabel(prev.timestamp, ctrl.lang) !=
                                L10n.formatDateLabel(m.timestamp, ctrl.lang);
                        final selected = _selectedIds.contains(m.id);
                        final highlighted = _highlightedMsgId == m.id;
                        return Column(
                          children: [
                            if (showDate)
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 10),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: pal.datePillBg,
                                    borderRadius: BorderRadius.circular(20),
                                    border: Border.all(color: pal.border.withValues(alpha: 0.6)),
                                  ),
                                  child: Text(
                                    L10n.formatDateLabel(m.timestamp, ctrl.lang),
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: pal.muted,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                            _EditorialMessageBubble(
                              msg: m,
                              pal: pal,
                              ctrl: ctrl,
                              radius: ctrl.store.prefs.bubbleRadius.toDouble(),
                              compact: ctrl.store.prefs.compactMode,
                              selected: selected,
                              highlighted: highlighted,
                              onReplyTap: m.replyToId.isNotEmpty
                                  ? () => _highlightMessage(m.replyToId)
                                  : null,
                              onTap: () {
                                if (_selectedIds.isNotEmpty) {
                                  setState(() {
                                    if (selected) {
                                      _selectedIds.remove(m.id);
                                    } else {
                                      _selectedIds.add(m.id);
                                    }
                                  });
                                }
                              },
                              onLongPress: () => _showMessageActions(c, m),
                            ),
                          ],
                        );
                      },
                    ),
              if (_showScrollDown)
                PositionedDirectional(
                  end: 16,
                  bottom: 10,
                  child: Material(
                    color: pal.surface,
                    elevation: 3,
                    shape: CircleBorder(side: BorderSide(color: pal.border)),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => _scrollToBottom(),
                      child: SizedBox(
                        width: 40,
                        height: 40,
                        child: Icon(Icons.keyboard_arrow_down_rounded, color: pal.text),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),

        // Reply / Edit Strip
        if (_replyTo != null || _editing != null)
          Container(
            margin: const EdgeInsets.fromLTRB(14, 0, 14, 6),
            padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
            decoration: BoxDecoration(
              color: pal.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: pal.border),
            ),
            child: Row(
              children: [
                Container(width: 3, height: 28, color: pal.accent),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _editing != null
                            ? ctrl.tr('ویرایش پیام', 'Editing message')
                            : (_replyTo!.fromMe
                                ? ctrl.tr('پاسخ به خودتان', 'Replying to you')
                                : displayName),
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: pal.accent,
                        ),
                      ),
                      Text(
                        (_editing ?? _replyTo)!.body,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: pal.muted),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: () => setState(() {
                    _replyTo = null;
                    _editing = null;
                  }),
                  icon: const Icon(Icons.close_rounded, size: 17),
                ),
              ],
            ),
          ),

        // Quick 14-Emoji Popover Bar
        if (_emojiOpen)
          Container(
            margin: const EdgeInsets.fromLTRB(14, 0, 14, 6),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: pal.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: pal.border),
            ),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: _quickEmojis.map((em) {
                  return InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () {
                      _inputCtrl.text = '${_inputCtrl.text}$em';
                      _inputCtrl.selection = TextSelection.collapsed(
                        offset: _inputCtrl.text.length,
                      );
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                      child: Text(em, style: const TextStyle(fontSize: 20)),
                    ),
                  );
                }).toList(),
              ),
            ),
          ),

        // Signature Editorial Floating Single-Pill Composer (NO solid bottom bar!)
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
            child: Container(
              constraints: const BoxConstraints(minHeight: 50),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              decoration: BoxDecoration(
                color: pal.surface,
                borderRadius: BorderRadius.circular(26),
                border: Border.all(color: pal.border),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: pal.isDark ? 0.25 : 0.06),
                    blurRadius: 14,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _showAttachSheet(c),
                    icon: Icon(Icons.add_rounded, color: pal.muted, size: 22),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() => _emojiOpen = !_emojiOpen),
                    icon: Icon(
                      _emojiOpen
                          ? Icons.keyboard_outlined
                          : Icons.sentiment_satisfied_alt_outlined,
                      color: _emojiOpen ? pal.accent : pal.muted,
                      size: 21,
                    ),
                  ),
                  Expanded(
                    child: TextField(
                      controller: _inputCtrl,
                      minLines: 1,
                      maxLines: 5,
                      onChanged: (v) {
                        if (v.isNotEmpty) ctrl.node.sendTypingPulse(c);
                      },
                      onSubmitted: (_) => _send(),
                      style: TextStyle(fontSize: 14, color: pal.text),
                      decoration: InputDecoration(
                        hintText: ctrl.tr('پیامی بنویسید...', 'Write a message...'),
                        hintStyle: TextStyle(fontSize: 14, color: pal.muted),
                        filled: false,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Material(
                    color: hasText || _editing != null ? pal.accent : pal.card,
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: hasText || _editing != null
                          ? _send
                          : () => _showAttachSheet(c),
                      child: SizedBox(
                        width: 40,
                        height: 40,
                        child: Icon(
                          _editing != null
                              ? Icons.check_rounded
                              : (hasText ? Icons.send_rounded : Icons.mic_none_rounded),
                          color: hasText || _editing != null ? pal.onAccent : pal.muted,
                          size: 19,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );

    if (widget.embedded) {
      return Container(color: pal.chatBg, child: content);
    }
    return Scaffold(backgroundColor: pal.chatBg, body: SafeArea(child: content));
  }
}

class _EditorialMessageBubble extends StatelessWidget {
  final MessageRecord msg;
  final SottoPalette pal;
  final AppController ctrl;
  final double radius;
  final bool compact;
  final bool selected;
  final bool highlighted;
  final VoidCallback? onReplyTap;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  const _EditorialMessageBubble({
    required this.msg,
    required this.pal,
    required this.ctrl,
    required this.radius,
    required this.compact,
    required this.selected,
    required this.highlighted,
    this.onReplyTap,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final isMe = msg.fromMe;
    final bg = isMe ? pal.bubbleOut : pal.bubbleIn;
    final fg = isMe ? pal.bubbleOutText : pal.text;
    final subFg = isMe ? pal.bubbleOutText.withValues(alpha: 0.65) : pal.muted;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 240),
      color: highlighted
          ? pal.accent.withValues(alpha: 0.22)
          : (selected ? pal.accentSoft : Colors.transparent),
      padding: EdgeInsets.symmetric(vertical: compact ? 2 : 4),
      child: Align(
        alignment: isMe ? AlignmentDirectional.centerEnd : AlignmentDirectional.centerStart,
        child: GestureDetector(
          onTap: onTap,
          onLongPress: onLongPress,
          onSecondaryTap: onLongPress,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: (MediaQuery.sizeOf(context).width * 0.72).clamp(240, 520),
            ),
            child: Container(
              padding: const EdgeInsets.fromLTRB(13, 9, 13, 7),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadiusDirectional.only(
                  topStart: Radius.circular(radius),
                  topEnd: Radius.circular(radius),
                  bottomStart: Radius.circular(isMe ? radius : 4),
                  bottomEnd: Radius.circular(isMe ? 4 : radius),
                ),
                border: isMe ? null : Border.all(color: pal.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (msg.replyToBody.isNotEmpty)
                    GestureDetector(
                      onTap: onReplyTap,
                      child: Container(
                        margin: const EdgeInsets.only(bottom: 6),
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                        decoration: BoxDecoration(
                          color: (isMe ? pal.bubbleOutText : pal.accent).withValues(alpha: 0.11),
                          borderRadius: BorderRadius.circular(8),
                          border: BorderDirectional(
                            start: BorderSide(
                              color: isMe ? pal.bubbleOutText : pal.accent,
                              width: 2.5,
                            ),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (msg.replyToSender.isNotEmpty)
                              Text(
                                msg.replyToSender,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: isMe ? pal.bubbleOutText : pal.accent,
                                ),
                              ),
                            Text(
                              msg.replyToBody,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11.5, color: subFg),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (msg.kind == 'intro')
                    _IntroCard(msg: msg, ctrl: ctrl, pal: pal, fg: fg)
                  else if (msg.kind == 'voice')
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.play_circle_outline_rounded, color: fg, size: 26),
                        const SizedBox(width: 8),
                        Text(
                          '${ctrl.tr("یادداشت صوتی", "Voice note")} (${msg.durationSec}s)',
                          style: TextStyle(color: fg, fontSize: 13.5),
                        ),
                      ],
                    )
                  else
                    SelectableText(
                      msg.body.isNotEmpty ? msg.body : msg.fileName,
                      style: TextStyle(color: fg, fontSize: 14, height: 1.45),
                    ),
                  const SizedBox(height: 4),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (msg.starred)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(end: 4),
                          child: Icon(Icons.star_rounded, size: 11, color: subFg),
                        ),
                      if (msg.edited)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(end: 4),
                          child: Text(
                            ctrl.tr('ویرایش‌شده', 'edited'),
                            style: TextStyle(fontSize: 10, color: subFg),
                          ),
                        ),
                      Text(
                        L10n.formatTime(msg.timestamp),
                        style: TextStyle(fontSize: 10.5, color: subFg),
                      ),
                      if (isMe) ...[
                        const SizedBox(width: 4),
                        TickIndicator(
                          msg: msg,
                          mutedColor: subFg,
                          readColor: pal.accent,
                        ),
                      ],
                      if (msg.reaction.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                          decoration: BoxDecoration(
                            color: pal.surface,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: pal.border),
                          ),
                          child: Text(msg.reaction, style: const TextStyle(fontSize: 12)),
                        ),
                      ],
                    ],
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

class _IntroCard extends StatelessWidget {
  final MessageRecord msg;
  final AppController ctrl;
  final SottoPalette pal;
  final Color fg;

  const _IntroCard({
    required this.msg,
    required this.ctrl,
    required this.pal,
    required this.fg,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.contact_page_outlined, color: fg),
        const SizedBox(width: 8),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                msg.introName.isNotEmpty ? msg.introName : ctrl.tr('مخاطب معرفی‌شده', 'Shared Contact'),
                style: TextStyle(color: fg, fontWeight: FontWeight.w700, fontSize: 13.5),
              ),
              Text(
                ctrl.tr('کارت تماس رمزنگاری‌شده', 'Encrypted contact card'),
                style: TextStyle(color: fg.withValues(alpha: 0.7), fontSize: 11.5),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
