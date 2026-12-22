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

  const ChatScreen({
    super.key,
    required this.ctrl,
    required this.peerId,
    required this.onBack,
    required this.onOpenProfile,
  });

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _inputCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  MessageRecord? _replyTo;
  MessageRecord? _editing;
  final Set<String> _selectedIds = {};
  bool _showScrollDown = false;

  @override
  void initState() {
    super.initState();
    widget.ctrl.setActiveChat(widget.peerId);
    _scrollCtrl.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom(jump: true));
  }

  @override
  void dispose() {
    widget.ctrl.setActiveChat(null);
    _scrollCtrl.dispose();
    _inputCtrl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    final dist = _scrollCtrl.position.maxScrollExtent - _scrollCtrl.offset;
    final show = dist > 180;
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
              'ابتدا تغییر کلید امنیتی را در پروفایل مخاطب تأیید کنید.',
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
      _inputCtrl.clear();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
  }

  void _showMessageActions(ContactRecord c, MessageRecord m) {
    final ctrl = widget.ctrl;
    const emojis = ['👍', '❤️', '😂', '😮', '😢', '🙏'];
    showModalBottomSheet<void>(
      context: context,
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
                        color: picked
                            ? ctrl.paletteFor(context).accentSoft
                            : Colors.transparent,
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
              leading: Icon(
                Icons.delete_outline_rounded,
                color: ctrl.paletteFor(context).danger,
              ),
              title: Text(
                ctrl.tr('حذف برای من', 'Delete for me'),
                style: TextStyle(color: ctrl.paletteFor(context).danger),
              ),
              onTap: () {
                ctrl.store.removeMessage(m.id);
                ctrl.refresh();
                Navigator.pop(ctx);
              },
            ),
            if (m.fromMe && !c.isSelf)
              ListTile(
                leading: Icon(
                  Icons.delete_forever_outlined,
                  color: ctrl.paletteFor(context).danger,
                ),
                title: Text(
                  ctrl.tr('حذف برای همه (بدون ردپا)', 'Delete for everyone'),
                  style: TextStyle(color: ctrl.paletteFor(context).danger),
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
    final targets = ctrl.store.contacts.where((x) => !x.archived).toList();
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
              return ListTile(
                title: Text(t.name),
                onTap: () {
                  ctrl.node.sendTextFast(
                    t,
                    m.body.isNotEmpty ? m.body : m.fileName,
                  );
                  Navigator.pop(ctx);
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        ctrl.tr('فوروارد شد به ${t.name}', 'Forwarded to ${t.name}'),
                      ),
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
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.contact_page_outlined),
              title: Text(ctrl.tr('معرفی یک مخاطب', 'Introduce a contact')),
              onTap: () {
                Navigator.pop(ctx);
                final others = ctrl.store.contacts
                    .where((x) => !x.isSelf && x.id != c.id && x.chatType == 'dm')
                    .toList();
                if (others.isEmpty) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        ctrl.tr('مخاطب دیگری موجود نیست', 'No other contacts yet'),
                      ),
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
                          title: Text(others[i].name),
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
              leading: const Icon(Icons.mic_none_rounded),
              title: Text(ctrl.tr('ارسال یادداشت صوتی نمونه', 'Send voice note placeholder')),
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

    final msgs = ctrl.store.getMessages(c.id);
    final online = ctrl.node.isPeerOnline(c.id);
    final typing = ctrl.node.isPeerTyping(c.id);
    MessageRecord? pinnedMsg;
    for (final m in msgs) {
      if (m.pinned) pinnedMsg = m;
    }

    final subText = c.isSelf
        ? ctrl.tr('ذخیره‌سازی رمزنگاری‌شده محلی', 'Encrypted local notes')
        : typing
            ? ctrl.tr('در حال نوشتن...', 'typing...')
            : online
                ? ctrl.tr('آنلاین', 'Online')
                : L10n.formatLastSeen(c.lastSeen, ctrl.lang);

    return Scaffold(
      backgroundColor: pal.chatBg,
      appBar: _selectedIds.isNotEmpty
          ? AppBar(
              leading: IconButton(
                onPressed: () => setState(() => _selectedIds.clear()),
                icon: const Icon(Icons.close_rounded),
              ),
              title: Text('${_selectedIds.length}'),
              actions: [
                IconButton(
                  onPressed: () {
                    final selected = msgs.where((m) => _selectedIds.contains(m.id));
                    final joined = selected.map((m) => m.body).where((b) => b.isNotEmpty).join('\n');
                    if (joined.isNotEmpty) {
                      Clipboard.setData(ClipboardData(text: joined));
                    }
                    setState(() => _selectedIds.clear());
                  },
                  icon: const Icon(Icons.copy_rounded),
                ),
                IconButton(
                  onPressed: () {
                    for (final id in _selectedIds) {
                      ctrl.store.removeMessage(id);
                    }
                    ctrl.refresh();
                    setState(() => _selectedIds.clear());
                  },
                  icon: Icon(Icons.delete_outline_rounded, color: pal.danger),
                ),
              ],
            )
          : AppBar(
              leading: IconButton(
                onPressed: widget.onBack,
                icon: const Icon(Icons.arrow_back_rounded),
              ),
              titleSpacing: 0,
              title: InkWell(
                onTap: widget.onOpenProfile,
                borderRadius: BorderRadius.circular(10),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
                  child: Row(
                    children: [
                      SottoAvatar(
                        pal: pal,
                        name: c.name,
                        keySeed: c.id,
                        avatarB64: c.avatarB64,
                        radius: 19,
                        isSelf: c.isSelf,
                        isGroup: c.chatType != 'dm',
                        online: online,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    c.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 15.5,
                                      fontWeight: FontWeight.w700,
                                      color: pal.headerText,
                                    ),
                                  ),
                                ),
                                if (c.pc4.isPostQuantumActive) ...[
                                  const SizedBox(width: 5),
                                  Tooltip(
                                    message: 'PC4 Post-Quantum Active',
                                    child: Icon(
                                      Icons.shield_outlined,
                                      size: 14,
                                      color: pal.accent,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            Text(
                              subText,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w400,
                                color: typing || online ? pal.accent : pal.headerSub,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                if (!c.isSelf && c.chatType == 'dm')
                  IconButton(
                    tooltip: ctrl.tr('تماس صوتی', 'Voice call'),
                    onPressed: () => ctrl.startOutgoingCall(c),
                    icon: const Icon(Icons.call_outlined),
                  ),
                PopupMenuButton<String>(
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
      body: Column(
        children: [
          Divider(color: pal.border, height: 1),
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
          if (pinnedMsg != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: pal.surface,
                border: Border(bottom: BorderSide(color: pal.border)),
              ),
              child: Row(
                children: [
                  Icon(Icons.push_pin_rounded, size: 16, color: pal.accent),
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
          Expanded(
            child: Stack(
              children: [
                msgs.isEmpty
                    ? Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: pal.card,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: pal.border),
                          ),
                          child: Text(
                            c.pc4.hasPeerPqEk
                                ? ctrl.tr(
                                    'امنیت پساکوانتومی ML-KEM-768 + X25519 فعال است.',
                                    'Post-Quantum ML-KEM-768 + X25519 encryption ready.',
                                  )
                                : ctrl.tr(
                                    'پیام‌ها به‌صورت سرتاسری روی دستگاه شما رمزگذاری می‌شوند.',
                                    'Messages are end-to-end encrypted directly between peers.',
                                  ),
                            style: TextStyle(fontSize: 12.5, color: pal.muted),
                          ),
                        ),
                      )
                    : ListView.builder(
                        controller: _scrollCtrl,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        itemCount: msgs.length,
                        itemBuilder: (_, i) {
                          final m = msgs[i];
                          final prev = i > 0 ? msgs[i - 1] : null;
                          final showDate = prev == null ||
                              L10n.formatDateLabel(prev.timestamp, ctrl.lang) !=
                                  L10n.formatDateLabel(m.timestamp, ctrl.lang);
                          final selected = _selectedIds.contains(m.id);
                          return Column(
                            children: [
                              if (showDate)
                                Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 10),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: pal.datePillBg,
                                      borderRadius: BorderRadius.circular(20),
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
                              _MessageBubble(
                                msg: m,
                                pal: pal,
                                ctrl: ctrl,
                                radius: ctrl.store.prefs.bubbleRadius.toDouble(),
                                compact: ctrl.store.prefs.compactMode,
                                selected: selected,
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
                    end: 14,
                    bottom: 12,
                    child: FloatingActionButton.small(
                      backgroundColor: pal.surface,
                      foregroundColor: pal.text,
                      onPressed: () => _scrollToBottom(),
                      child: const Icon(Icons.keyboard_arrow_down_rounded),
                    ),
                  ),
              ],
            ),
          ),
          // Reply / Edit Banner
          if (_replyTo != null || _editing != null)
            Container(
              padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
              decoration: BoxDecoration(
                color: pal.surface,
                border: Border(top: BorderSide(color: pal.border)),
              ),
              child: Row(
                children: [
                  Container(
                    width: 3,
                    height: 30,
                    color: pal.accent,
                  ),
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
                                  : c.name),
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
                    onPressed: () => setState(() {
                      _replyTo = null;
                      _editing = null;
                    }),
                    icon: const Icon(Icons.close_rounded, size: 18),
                  ),
                ],
              ),
            ),
          // Composer bar
          SafeArea(
            top: false,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              decoration: BoxDecoration(
                color: pal.inputBg,
                border: Border(top: BorderSide(color: pal.border)),
              ),
              child: Row(
                children: [
                  IconButton(
                    onPressed: () => _showAttachSheet(c),
                    icon: Icon(Icons.attach_file_rounded, color: pal.muted),
                  ),
                  Expanded(
                    child: TextField(
                      controller: _inputCtrl,
                      minLines: 1,
                      maxLines: 4,
                      onChanged: (v) {
                        if (v.isNotEmpty) ctrl.node.sendTypingPulse(c);
                      },
                      onSubmitted: (_) => _send(),
                      decoration: InputDecoration(
                        hintText: ctrl.tr('پیامی بنویسید...', 'Write a message...'),
                        fillColor: pal.card,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(22),
                          borderSide: BorderSide(color: pal.border),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(22),
                          borderSide: BorderSide(color: pal.border),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(22),
                          borderSide: BorderSide(color: pal.accent),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  CircleAvatar(
                    backgroundColor: pal.accent,
                    child: IconButton(
                      onPressed: _send,
                      icon: Icon(
                        _editing != null ? Icons.check_rounded : Icons.send_rounded,
                        color: pal.onAccent,
                        size: 20,
                      ),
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

class _MessageBubble extends StatelessWidget {
  final MessageRecord msg;
  final SottoPalette pal;
  final AppController ctrl;
  final double radius;
  final bool compact;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  const _MessageBubble({
    required this.msg,
    required this.pal,
    required this.ctrl,
    required this.radius,
    required this.compact,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final me = msg.fromMe;
    final bg = me ? pal.bubbleOut : pal.bubbleIn;
    final fg = me ? pal.bubbleOutText : pal.text;
    final metaColor = me
        ? pal.bubbleOutText.withValues(alpha: 0.65)
        : pal.muted;

    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Container(
        color: selected ? pal.accentSoft : Colors.transparent,
        padding: EdgeInsets.symmetric(vertical: compact ? 2 : 3.5),
        alignment: me
            ? AlignmentDirectional.centerEnd
            : AlignmentDirectional.centerStart,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * 0.78,
          ),
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 10 : 13,
              vertical: compact ? 6 : 8.5,
            ),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(radius),
              border: me ? null : Border.all(color: pal.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (msg.replyToBody.isNotEmpty)
                  Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: fg.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(6),
                      border: BorderDirectional(
                        start: BorderSide(color: pal.accent, width: 2.5),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          msg.replyToSender,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: pal.accent,
                          ),
                        ),
                        Text(
                          msg.replyToBody,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: fg.withValues(alpha: 0.8),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (msg.kind == 'voice')
                  VoiceBubbleContent(
                    durationSec: msg.durationSec,
                    fg: fg,
                    track: fg.withValues(alpha: 0.25),
                  )
                else if (msg.kind == 'intro')
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.contact_page_outlined, color: fg, size: 22),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          msg.introName.isNotEmpty ? msg.introName : msg.body,
                          style: TextStyle(
                            color: fg,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  )
                else if (msg.body.isNotEmpty)
                  Text(
                    msg.body,
                    style: TextStyle(
                      fontSize: 14.5,
                      height: 1.4,
                      color: fg,
                    ),
                  ),
                const SizedBox(height: 3),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (msg.reaction.isNotEmpty) ...[
                      Text(msg.reaction, style: const TextStyle(fontSize: 13)),
                      const SizedBox(width: 6),
                    ],
                    if (msg.starred) ...[
                      Icon(Icons.star_rounded, size: 12, color: metaColor),
                      const SizedBox(width: 3),
                    ],
                    if (msg.edited) ...[
                      Text(
                        ctrl.tr('ویرایش‌شده', 'edited'),
                        style: TextStyle(fontSize: 10.5, color: metaColor),
                      ),
                      const SizedBox(width: 5),
                    ],
                    Text(
                      L10n.formatTime(msg.timestamp),
                      style: TextStyle(fontSize: 10.5, color: metaColor),
                    ),
                    if (me) ...[
                      const SizedBox(width: 4),
                      TickIndicator(
                        msg: msg,
                        mutedColor: metaColor,
                        readColor: pal.isDark ? const Color(0xFF1F4D3A) : const Color(0xFF8FB8A6),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
