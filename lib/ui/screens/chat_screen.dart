import 'dart:async';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../../data/models.dart';
import '../../net/file_transfer_engine.dart';
import '../../platform/native_bridge.dart';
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
  final Future<bool> Function()? onStartVoiceOverride;
  final Future<PickedMediaFile?> Function()? onStopVoiceOverride;
  final Future<void> Function()? onCancelVoiceOverride;

  const ChatScreen({
    super.key,
    required this.ctrl,
    required this.peerId,
    required this.onBack,
    required this.onOpenProfile,
    this.embedded = false,
    this.onStartVoiceOverride,
    this.onStopVoiceOverride,
    this.onCancelVoiceOverride,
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
  bool _stickerOpen = false;
  String _searchQuery = '';
  String? _highlightedMsgId;
  int _lastMsgCount = 0;

  // Voice recording state (persistent pointer listener: hold=record, release=send, slide sideways=cancel, slide up=lock)
  bool _isRecording = false;
  bool _startingRecord = false;
  bool _pointerReleasedBeforeStart = false;
  bool _recordLocked = false;
  bool _recordCancelZone = false;
  int _recordSec = 0;
  double _recordDragX = 0;
  double _recordDragY = 0;
  int? _activeVoicePointer;
  Offset? _pointerDownPos;
  DateTime? _pointerDownAt;
  Timer? _recordTimer;

  static const _sottoStickers = <({String glyph, String labelFa, String labelEn})>[
    (glyph: '🌿', labelFa: 'سلام', labelEn: 'Hello'),
    (glyph: '🫶', labelFa: 'ممنون', labelEn: 'Thanks'),
    (glyph: '🔥', labelFa: 'عالیه', labelEn: 'Fire'),
    (glyph: '😂', labelFa: 'خنده', labelEn: 'Haha'),
    (glyph: '😎', labelFa: 'حله', labelEn: 'Cool'),
    (glyph: '🤍', labelFa: 'قلب', labelEn: 'Love'),
    (glyph: '🎉', labelFa: 'تبریک', labelEn: 'Congrats'),
    (glyph: '🙏', labelFa: 'لطفاً', labelEn: 'Please'),
    (glyph: '👌', labelFa: 'اوکی', labelEn: 'OK'),
    (glyph: '🤔', labelFa: 'فکر', labelEn: 'Hmm'),
    (glyph: '😴', labelFa: 'شب بخیر', labelEn: 'Goodnight'),
    (glyph: '☕', labelFa: 'چای/قهوه', labelEn: 'Coffee'),
    (glyph: '🚀', labelFa: 'بزن بریم', labelEn: 'Let\'s go'),
    (glyph: '🛡️', labelFa: 'امن', labelEn: 'Secure'),
    (glyph: '🤝', labelFa: 'توافق', labelEn: 'Deal'),
    (glyph: '✨', labelFa: 'درخشان', labelEn: 'Sparkle'),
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
      _cancelVoiceRecording();
      widget.ctrl.setActiveChat(widget.peerId);
      _selectedIds.clear();
      _replyTo = null;
      _editing = null;
      _searchOpen = false;
      _searchQuery = '';
      _searchCtrl.clear();
      _stickerOpen = false;
      _lastMsgCount = widget.ctrl.store.getMessages(widget.peerId).length;
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom(jump: true));
    } else {
      final newCount = widget.ctrl.store.getMessages(widget.peerId).length;
      if (newCount > _lastMsgCount) {
        _lastMsgCount = newCount;
        if (!_showScrollDown) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
        }
      }
    }
  }

  @override
  void dispose() {
    _recordTimer?.cancel();
    if (_isRecording) {
      unawaited(SottoNativeBridge.cancelVoiceRecord());
    }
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

  bool _checkKeyBlocked(ContactRecord c) {
    if (!c.keyChangedWarning) return false;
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
    return true;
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

    if (_checkKeyBlocked(c)) return;

    widget.ctrl.node.sendTextFast(c, text, replyTo: _replyTo);
    setState(() {
      _replyTo = null;
      _stickerOpen = false;
      _inputCtrl.clear();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
  }

  void _sendSticker(String glyph) {
    final c = widget.ctrl.store.findContact(widget.peerId);
    if (c == null || _checkKeyBlocked(c)) return;
    widget.ctrl.node.sendTextFast(c, '[STK]$glyph', replyTo: _replyTo);
    setState(() {
      _replyTo = null;
      _stickerOpen = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
  }

  Future<ImageQualityPreset?> _pickImageQualityDialog() async {
    final ctrl = widget.ctrl;
    final pal = ctrl.paletteFor(context);
    var selected = ImageQualityPreset.balanced;
    return showDialog<ImageQualityPreset>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          backgroundColor: pal.surface,
          title: Text(ctrl.tr('کیفیت ارسال عکس', 'Photo Quality')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                dense: true,
                leading: Icon(
                  selected == ImageQualityPreset.fast
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_off_rounded,
                  color: pal.accent,
                ),
                title: Text(ctrl.tr('سریع (حجم کمتر)', 'Fast (Smaller size)')),
                onTap: () => setDlg(() => selected = ImageQualityPreset.fast),
              ),
              ListTile(
                dense: true,
                leading: Icon(
                  selected == ImageQualityPreset.balanced
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_off_rounded,
                  color: pal.accent,
                ),
                title: Text(ctrl.tr('متعادل (پیش‌فرض)', 'Balanced (Default)')),
                onTap: () => setDlg(() => selected = ImageQualityPreset.balanced),
              ),
              ListTile(
                dense: true,
                leading: Icon(
                  selected == ImageQualityPreset.original
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_off_rounded,
                  color: pal.accent,
                ),
                title: Text(ctrl.tr('کیفیت اصلی (بدون فشرده‌سازی)', 'Original (Uncompressed)')),
                onTap: () => setDlg(() => selected = ImageQualityPreset.original),
              ),
            ],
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
              onPressed: () => Navigator.pop(ctx, selected),
              child: Text(ctrl.tr('ارسال', 'Send')),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _launchCameraAndSend(ContactRecord c) async {
    if (_checkKeyBlocked(c)) return;
    final photo = await SottoNativeBridge.capturePhoto();
    if (!mounted || photo == null) return;
    final quality = await _pickImageQualityDialog();
    if (!mounted || quality == null) return;
    widget.ctrl.node.sendBytesAsFileFast(
      c,
      photo.name,
      photo.mime,
      'image',
      photo.bytes,
      replyTo: _replyTo,
      imageQuality: quality,
    );
    if (_replyTo != null) setState(() => _replyTo = null);
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
  }

  Future<void> _pickAndSend(ContactRecord c, {required String mime, required String kind}) async {
    if (_checkKeyBlocked(c)) return;
    final picked = await SottoNativeBridge.pickFile(mime: mime);
    if (!mounted || picked == null) return;
    var quality = ImageQualityPreset.balanced;
    if (kind == 'image') {
      final chosen = await _pickImageQualityDialog();
      if (!mounted || chosen == null) return;
      quality = chosen;
    }
    widget.ctrl.node.sendBytesAsFileFast(
      c,
      picked.name,
      picked.mime,
      kind,
      picked.bytes,
      replyTo: _replyTo,
      imageQuality: quality,
    );
    if (_replyTo != null) setState(() => _replyTo = null);
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
  }

  Future<bool> _nativeStartVoice() =>
      widget.onStartVoiceOverride?.call() ?? SottoNativeBridge.startVoiceRecord();

  Future<PickedMediaFile?> _nativeStopVoice() =>
      widget.onStopVoiceOverride?.call() ?? SottoNativeBridge.stopVoiceRecord();

  Future<void> _nativeCancelVoice() =>
      widget.onCancelVoiceOverride?.call() ?? SottoNativeBridge.cancelVoiceRecord();

  void _onMicPointerDown(PointerDownEvent e, ContactRecord c) {
    if (_isRecording || _startingRecord) return;
    _activeVoicePointer = e.pointer;
    _pointerDownPos = e.position;
    _pointerDownAt = DateTime.now();
    _pointerReleasedBeforeStart = false;
    unawaited(_beginVoiceHold(c));
  }

  Future<void> _beginVoiceHold(ContactRecord c) async {
    if (_checkKeyBlocked(c)) {
      _activeVoicePointer = null;
      return;
    }
    _startingRecord = true;
    final started = await _nativeStartVoice();
    _startingRecord = false;
    if (!mounted) {
      if (started) unawaited(_nativeCancelVoice());
      return;
    }
    if (!started) {
      _activeVoicePointer = null;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            widget.ctrl.tr(
              'دسترسی میکروفون لازم است (یا ضبط صوت روی این پلتفرم در دسترس نیست).',
              'Microphone permission required (or voice recording unavailable on this platform).',
            ),
          ),
        ),
      );
      return;
    }
    // Handle quick tap released before async start finished
    if (_pointerReleasedBeforeStart || _activeVoicePointer == null) {
      _pointerReleasedBeforeStart = false;
      await _nativeCancelVoice();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 2),
            content: Text(
              widget.ctrl.tr(
                'برای ضبط صدا نگه دارید · بالا بکشید تا قفل شود',
                'Hold to record voice · Slide up to lock',
              ),
            ),
          ),
        );
      }
      return;
    }
    HapticFeedback.mediumImpact();
    _recordTimer?.cancel();
    setState(() {
      _isRecording = true;
      _recordLocked = false;
      _recordCancelZone = false;
      _recordSec = 0;
      _recordDragX = 0;
      _recordDragY = 0;
      _stickerOpen = false;
    });
    _recordTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _isRecording) {
        setState(() => _recordSec++);
      }
    });
  }

  void _onMicPointerMove(PointerMoveEvent e) {
    if (e.pointer != _activeVoicePointer || !_isRecording || _recordLocked) return;
    final origin = _pointerDownPos;
    if (origin == null) return;
    final delta = e.position - origin;
    // Slide UP locks hands-free recording
    if (delta.dy < -65) {
      HapticFeedback.heavyImpact();
      _activeVoicePointer = null;
      setState(() {
        _recordLocked = true;
        _recordCancelZone = false;
        _recordDragX = 0;
        _recordDragY = 0;
      });
      return;
    }
    // Slide sideways to cancel (primary: right in RTL, left in LTR; either side beyond 110px also cancels)
    final primaryCancelDist = widget.ctrl.isRtl ? delta.dx : -delta.dx;
    final inCancel = primaryCancelDist > 80 || delta.dx.abs() > 110;
    if (primaryCancelDist > 130 || delta.dx.abs() > 145) {
      _activeVoicePointer = null;
      HapticFeedback.lightImpact();
      unawaited(_cancelVoiceRecording());
      return;
    }
    setState(() {
      _recordDragX = delta.dx;
      _recordDragY = delta.dy;
      _recordCancelZone = inCancel;
    });
  }

  void _onMicPointerUp(PointerUpEvent e, ContactRecord c) {
    if (e.pointer != _activeVoicePointer) return;
    _activeVoicePointer = null;
    if (_startingRecord) {
      _pointerReleasedBeforeStart = true;
      return;
    }
    if (!_isRecording || _recordLocked) return;
    final heldMs = _pointerDownAt == null
        ? 1000
        : DateTime.now().difference(_pointerDownAt!).inMilliseconds;
    if (heldMs < 300 && !_recordCancelZone) {
      unawaited(_cancelVoiceRecording());
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(
            widget.ctrl.tr(
              'برای ضبط صدا نگه دارید · بالا بکشید تا قفل شود',
              'Hold to record voice · Slide up to lock',
            ),
          ),
        ),
      );
      return;
    }
    unawaited(_finishVoiceRecording(c));
  }

  void _onMicPointerCancel(PointerCancelEvent e) {
    if (e.pointer != _activeVoicePointer) return;
    _activeVoicePointer = null;
    if (_startingRecord) {
      _pointerReleasedBeforeStart = true;
      return;
    }
    if (_isRecording && !_recordLocked) {
      unawaited(_cancelVoiceRecording());
    }
  }

  Future<void> _finishVoiceRecording(ContactRecord c) async {
    if (!_isRecording) return;
    _recordTimer?.cancel();
    _recordTimer = null;
    final shouldCancel = _recordCancelZone;
    final recordedSec = _recordSec;
    setState(() {
      _isRecording = false;
      _recordLocked = false;
      _recordCancelZone = false;
      _recordDragX = 0;
      _recordDragY = 0;
    });
    if (shouldCancel) {
      await _nativeCancelVoice();
      HapticFeedback.lightImpact();
      return;
    }
    final voice = await _nativeStopVoice();
    if (!mounted || voice == null) return;
    widget.ctrl.node.sendBytesAsFileFast(
      c,
      voice.name,
      voice.mime,
      'voice',
      voice.bytes,
      durSec: voice.durationSec > 0 ? voice.durationSec : recordedSec.clamp(1, 3600),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
  }

  Future<void> _cancelVoiceRecording() async {
    if (!_isRecording) return;
    _recordTimer?.cancel();
    _recordTimer = null;
    _activeVoicePointer = null;
    if (mounted) {
      setState(() {
        _isRecording = false;
        _recordLocked = false;
        _recordCancelZone = false;
        _recordDragX = 0;
        _recordDragY = 0;
      });
    }
    await _nativeCancelVoice();
  }

  String _formatDur(int sec) {
    final m = (sec ~/ 60).toString().padLeft(1, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  void _confirmUnifiedDelete(ContactRecord c, MessageRecord m) {
    final ctrl = widget.ctrl;
    final pal = ctrl.paletteFor(context);
    final canForEveryone = m.fromMe && !c.isSelf && c.chatType == 'dm';
    var alsoForPeer = false;
    final peerName = L10n.contactName(c, ctrl.lang);

    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          backgroundColor: pal.surface,
          title: Text(ctrl.tr('حذف پیام', 'Delete Message')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                ctrl.tr(
                  'آیا از حذف این پیام مطمئن هستید؟ در صورت در حال ارسال بودن، ارسال آن نیز متوقف می‌شود.',
                  'Are you sure you want to delete this message? Any active upload will be cancelled immediately.',
                ),
                style: TextStyle(fontSize: 13, color: pal.muted),
              ),
              if (canForEveryone) ...[
                const SizedBox(height: 12),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: alsoForPeer,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(
                    ctrl.tr(
                      'برای $peerName هم حذف شود',
                      'Also delete for $peerName',
                    ),
                    style: TextStyle(fontSize: 13.5, color: pal.text),
                  ),
                  onChanged: (v) => setDlg(() => alsoForPeer = v ?? false),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(ctrl.tr('لغو', 'Cancel')),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: pal.danger,
                foregroundColor: Colors.white,
              ),
              onPressed: () {
                Navigator.pop(ctx);
                ctrl.node.deleteMessageUnified(c, m.id, forEveryone: alsoForPeer);
                ctrl.refresh();
              },
              child: Text(ctrl.tr('حذف', 'Delete')),
            ),
          ],
        ),
      ),
    );
  }

  void _showMessageActions(ContactRecord c, MessageRecord m) {
    final ctrl = widget.ctrl;
    final pal = ctrl.paletteFor(context);
    const emojis = ['👍', '❤️', '😂', '😮', '😢', '🙏'];
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: pal.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.78,
          ),
          child: SingleChildScrollView(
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
                if (m.body.isNotEmpty && !m.body.startsWith('[STK]'))
                  ListTile(
                    leading: const Icon(Icons.copy_rounded),
                    title: Text(ctrl.tr('کپی متن', 'Copy text')),
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: m.body));
                      Navigator.pop(ctx);
                    },
                  ),
                if (m.fromMe && m.kind == 'text' && !m.body.startsWith('[STK]'))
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
                    ctrl.tr('حذف', 'Delete'),
                    style: TextStyle(color: pal.danger, fontWeight: FontWeight.w600),
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    _confirmUnifiedDelete(c, m);
                  },
                ),
              ],
            ),
          ),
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
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: pal.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  _AttachOption(
                    pal: pal,
                    icon: Icons.photo_outlined,
                    label: ctrl.tr('عکس', 'Photo'),
                    onTap: () {
                      Navigator.pop(ctx);
                      unawaited(_pickAndSend(c, mime: 'image/*', kind: 'image'));
                    },
                  ),
                  _AttachOption(
                    pal: pal,
                    icon: Icons.music_note_outlined,
                    label: ctrl.tr('آهنگ', 'Music'),
                    onTap: () {
                      Navigator.pop(ctx);
                      unawaited(_pickAndSend(c, mime: 'audio/*', kind: 'voice'));
                    },
                  ),
                  _AttachOption(
                    pal: pal,
                    icon: Icons.insert_drive_file_outlined,
                    label: ctrl.tr('فایل', 'File'),
                    onTap: () {
                      Navigator.pop(ctx);
                      unawaited(_pickAndSend(c, mime: '*/*', kind: 'file'));
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openFullImage(Uint8List bytes) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.black,
        insetPadding: const EdgeInsets.all(12),
        child: Stack(
          children: [
            InteractiveViewer(
              child: Center(child: Image.memory(bytes, fit: BoxFit.contain)),
            ),
            PositionedDirectional(
              top: 8,
              end: 8,
              child: IconButton(
                onPressed: () => Navigator.pop(ctx),
                icon: const Icon(Icons.close_rounded, color: Colors.white),
              ),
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

    final isGroup = c.chatType == 'group';
    final displayName = L10n.contactName(c, ctrl.lang);
    final allMsgs = ctrl.store.getMessages(c.id);
    final msgs = _searchQuery.isEmpty
        ? allMsgs
        : allMsgs
            .where((m) =>
                m.body.toLowerCase().contains(_searchQuery.toLowerCase()) ||
                m.fileName.toLowerCase().contains(_searchQuery.toLowerCase()))
            .toList();
    final online = !isGroup && ctrl.node.isPeerOnline(c.id);
    final typing = !isGroup && ctrl.node.isPeerTyping(c.id);
    MessageRecord? pinnedMsg;
    for (final m in allMsgs) {
      if (m.pinned) pinnedMsg = m;
    }

    final subText = isGroup
        ? ctrl.tr(
            '${c.groupMemberPubHexes.isEmpty ? 1 : c.groupMemberPubHexes.length} عضو · گروه رمزنگاری‌شده',
            '${c.groupMemberPubHexes.isEmpty ? 1 : c.groupMemberPubHexes.length} member(s) · Encrypted group',
          )
        : c.isSelf
            ? ctrl.tr('یادداشت‌های رمزنگاری‌شدهٔ محلی', 'Encrypted local notes')
            : typing
                ? ctrl.tr('در حال نوشتن...', 'typing...')
                : online
                    ? ctrl.tr('آنلاین', 'Online')
                    : L10n.formatLastSeen(c.lastSeen, ctrl.lang);

    final hasText = _inputCtrl.text.trim().isNotEmpty;

    final content = Column(
      children: [
        // 62px Editorial Chat Header (or Multi-Select Bar)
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
                    if (!c.isSelf && !isGroup)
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
                              : isGroup
                                  ? ctrl.tr(
                                      'گروه آمادهٔ گفتگو است · اولین پیام را بفرستید.',
                                      'Group is ready · Send the first message.',
                                    )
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
                              onImageTap: _openFullImage,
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

        // Sotto Sticker Tray (replaces Emoji picker)
        if (_stickerOpen)
          Container(
            height: 210,
            margin: const EdgeInsets.fromLTRB(14, 0, 14, 6),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: pal.surface,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: pal.border),
            ),
            child: GridView.builder(
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 4,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: 1.15,
              ),
              itemCount: _sottoStickers.length,
              itemBuilder: (_, i) {
                final st = _sottoStickers[i];
                return InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => _sendSticker(st.glyph),
                  child: Container(
                    decoration: BoxDecoration(
                      color: pal.card,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: pal.border.withValues(alpha: 0.7)),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(st.glyph, style: const TextStyle(fontSize: 28)),
                        const SizedBox(height: 2),
                        Text(
                          ctrl.tr(st.labelFa, st.labelEn),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 10, color: pal.muted),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),

        // Unified Floating Single-Pill Composer (Mic Listener stays mounted across state transitions!)
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
            child: _buildUnifiedComposerBar(ctrl, pal, c, hasText),
          ),
        ),
      ],
    );

    if (widget.embedded) {
      return Container(color: pal.chatBg, child: content);
    }
    return Scaffold(backgroundColor: pal.chatBg, body: SafeArea(child: content));
  }

  Widget _buildUnifiedComposerBar(
    AppController ctrl,
    SottoPalette pal,
    ContactRecord c,
    bool hasText,
  ) {
    final slideHint = ctrl.isRtl
        ? 'برای لغو به راست بکشید →   ↑ قفل'
        : '← Slide left to cancel   ↑ Lock';
    final showSend = (hasText || _editing != null) && !_isRecording;

    return Container(
      constraints: const BoxConstraints(minHeight: 52),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
      decoration: BoxDecoration(
        color: _isRecording && _recordCancelZone ? pal.dangerSoft : pal.surface,
        borderRadius: BorderRadius.circular(26),
        border: Border.all(
          color: _isRecording
              ? (_recordCancelZone ? pal.danger : pal.accent)
              : pal.border,
          width: _isRecording ? 1.4 : 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: pal.isDark ? 0.25 : 0.06),
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (_isRecording) ...[
            if (_recordLocked) ...[
              _ComposerIconButton(
                key: const ValueKey('voice_discard_btn'),
                icon: Icons.delete_outline_rounded,
                color: pal.danger,
                size: 22,
                tooltip: ctrl.tr('حذف ضبط', 'Discard'),
                onTap: () => unawaited(_cancelVoiceRecording()),
              ),
              const SizedBox(width: 4),
            ] else
              const SizedBox(width: 8),
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(color: pal.danger, shape: BoxShape.circle),
            ),
            const SizedBox(width: 8),
            Text(
              _formatDur(_recordSec),
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w700,
                color: pal.text,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Transform.translate(
                offset: Offset(_recordLocked ? 0 : (_recordDragX * 0.22).clamp(-36, 36), 0),
                child: Text(
                  _recordLocked
                      ? ctrl.tr('ضبط قفل شد · برای ارسال بزنید', 'Recording locked · Tap send')
                      : (_recordCancelZone
                          ? ctrl.tr('رها کنید تا حذف شود', 'Release to cancel')
                          : slideHint),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: _recordCancelZone ? pal.danger : pal.muted,
                    fontWeight: _recordCancelZone ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
            ),
          ] else ...[
            _ComposerIconButton(
              icon: Icons.add_rounded,
              color: pal.muted,
              size: 23,
              tooltip: ctrl.tr('پیوست (عکس، آهنگ، فایل)', 'Attach (Photo, Music, File)'),
              onTap: () => _showAttachSheet(c),
            ),
            _ComposerIconButton(
              icon: _stickerOpen ? Icons.keyboard_outlined : Icons.sticky_note_2_outlined,
              color: _stickerOpen ? pal.accent : pal.muted,
              size: 20,
              tooltip: ctrl.tr('استیکرها', 'Stickers'),
              onTap: () => setState(() => _stickerOpen = !_stickerOpen),
            ),
            const SizedBox(width: 2),
            Expanded(
              child: TextField(
                controller: _inputCtrl,
                minLines: 1,
                maxLines: 5,
                textAlignVertical: TextAlignVertical.center,
                onChanged: (v) {
                  if (v.isNotEmpty) ctrl.node.sendTypingPulse(c);
                },
                onSubmitted: (_) => _send(),
                style: TextStyle(fontSize: 14.5, color: pal.text, height: 1.3),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: ctrl.tr('پیامی بنویسید...', 'Write a message...'),
                  hintStyle: TextStyle(fontSize: 14, color: pal.muted),
                  filled: false,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 9),
                ),
              ),
            ),
            if (!hasText && _editing == null)
              _ComposerIconButton(
                icon: Icons.camera_alt_outlined,
                color: pal.muted,
                size: 20,
                tooltip: ctrl.tr('دوربین', 'Camera'),
                onTap: () => unawaited(_launchCameraAndSend(c)),
              ),
          ],
          const SizedBox(width: 4),
          // End Action Slot: Send (when typing or locked) OR Persistent Mic Listener (never unmounted while holding!)
          if (showSend)
            Material(
              color: pal.accent,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: _send,
                child: SizedBox(
                  width: 40,
                  height: 40,
                  child: Icon(
                    _editing != null ? Icons.check_rounded : Icons.send_rounded,
                    color: pal.onAccent,
                    size: 19,
                  ),
                ),
              ),
            )
          else if (_isRecording && _recordLocked)
            Material(
              key: const ValueKey('voice_locked_send_btn'),
              color: pal.accent,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () => unawaited(_finishVoiceRecording(c)),
                child: SizedBox(
                  width: 40,
                  height: 40,
                  child: Icon(Icons.send_rounded, color: pal.onAccent, size: 19),
                ),
              ),
            )
          else
            Listener(
              key: const ValueKey('voice_mic_listener'),
              behavior: HitTestBehavior.opaque,
              onPointerDown: (e) => _onMicPointerDown(e, c),
              onPointerMove: _onMicPointerMove,
              onPointerUp: (e) => _onMicPointerUp(e, c),
              onPointerCancel: _onMicPointerCancel,
              child: Transform.translate(
                offset: Offset(
                  0,
                  _isRecording ? (_recordDragY * 0.25).clamp(-22, 0) : 0,
                ),
                child: Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: _isRecording
                        ? (_recordCancelZone ? pal.danger : pal.accent)
                        : pal.card,
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    _isRecording
                        ? (_recordCancelZone ? Icons.delete_outline_rounded : Icons.mic_rounded)
                        : Icons.mic_none_rounded,
                    color: _isRecording ? Colors.white : pal.text,
                    size: 21,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ComposerIconButton extends StatelessWidget {
  final IconData icon;
  final Color color;
  final double size;
  final String tooltip;
  final VoidCallback onTap;

  const _ComposerIconButton({
    super.key,
    required this.icon,
    required this.color,
    required this.size,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox(
          width: 38,
          height: 38,
          child: Center(
            child: Icon(icon, color: color, size: size),
          ),
        ),
      ),
    );
  }
}

class _AttachOption extends StatelessWidget {
  final SottoPalette pal;
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _AttachOption({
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
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 54,
              height: 54,
              decoration: BoxDecoration(
                color: pal.accentSoft,
                shape: BoxShape.circle,
              ),
              child: Icon(icon, color: pal.accent, size: 25),
            ),
            const SizedBox(height: 8),
            Text(
              label,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: pal.text),
            ),
          ],
        ),
      ),
    );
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
  final void Function(Uint8List bytes) onImageTap;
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
    required this.onImageTap,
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
    final isSticker = msg.kind == 'text' && msg.body.startsWith('[STK]');

    if (isSticker) {
      final glyph = msg.body.substring(5);
      return Align(
        alignment: isMe ? AlignmentDirectional.centerEnd : AlignmentDirectional.centerStart,
        child: GestureDetector(
          onTap: onTap,
          onLongPress: onLongPress,
          onSecondaryTap: onLongPress,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              crossAxisAlignment: isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              children: [
                Text(glyph, style: const TextStyle(fontSize: 64)),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      L10n.formatTime(msg.timestamp),
                      style: TextStyle(fontSize: 10.5, color: pal.muted),
                    ),
                    if (isMe) ...[
                      const SizedBox(width: 4),
                      TickIndicator(msg: msg, mutedColor: pal.muted, readColor: pal.accent),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }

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
                  if (msg.kind == 'image')
                    _AsyncCachedImageBubble(
                      msg: msg,
                      ctrl: ctrl,
                      pal: pal,
                      onImageTap: onImageTap,
                    )
                  else if (msg.kind == 'voice')
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        InkWell(
                          onTap: () {
                            if (msg.localPath.isEmpty) return;
                            final b = ctrl.store.readMediaBytes(msg.localPath);
                            if (b != null && b.isNotEmpty) {
                              final ext = msg.fileName.toLowerCase().endsWith('.wav') ? 'wav' : 'm4a';
                              unawaited(SottoNativeBridge.playAudioBytes(b, ext: ext));
                            }
                          },
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.play_circle_outline_rounded, color: fg, size: 28),
                              const SizedBox(width: 8),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    msg.fileName.isNotEmpty && !msg.fileName.startsWith('voice_')
                                        ? msg.fileName
                                        : ctrl.tr('یادداشت صوتی', 'Voice note'),
                                    style: TextStyle(color: fg, fontSize: 13.5, fontWeight: FontWeight.w600),
                                  ),
                                  if (msg.durationSec > 0)
                                    Text(
                                      '${msg.durationSec}s',
                                      style: TextStyle(color: subFg, fontSize: 11),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 6),
                        _TransferProgressOverlay(msg: msg, ctrl: ctrl, pal: pal),
                      ],
                    )
                  else if (msg.kind == 'file')
                    _FileBubbleWithProgress(
                      msg: msg,
                      ctrl: ctrl,
                      pal: pal,
                      fg: fg,
                      subFg: subFg,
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

/// Bounded in-memory LRU image cache so scrolling never decrypts `.senc` files
/// synchronously on the UI thread.
class _MediaImageCache {
  static const int _maxItems = 48;
  static final Map<String, Uint8List> _cache = {};

  static Uint8List? get(String path) => _cache[path];

  static void put(String path, Uint8List bytes) {
    if (_cache.length >= _maxItems) {
      _cache.remove(_cache.keys.first);
    }
    _cache[path] = bytes;
  }
}

/// Telegram-style circular progress ring overlaid directly on photo/file bubbles.
/// Listens ONLY to its own per-message [ValueNotifier] so progress updates never
/// rebuild the whole message list!
class _TransferProgressOverlay extends StatelessWidget {
  final MessageRecord msg;
  final AppController ctrl;
  final SottoPalette pal;

  const _TransferProgressOverlay({
    required this.msg,
    required this.ctrl,
    required this.pal,
  });

  @override
  Widget build(BuildContext context) {
    final notifier = ctrl.node.transferEngine.progressFor(msg.id);
    if (notifier == null) return const SizedBox.shrink();

    return ValueListenableBuilder<TransferProgress>(
      valueListenable: notifier,
      builder: (_, p, _) {
        if (p.state == TransferState.completed) return const SizedBox.shrink();
        final isFa = ctrl.lang == 'fa';
        final isFailed = p.state == TransferState.failed;
        final isCancelled = p.state == TransferState.cancelled || isFailed;
        final isWaitingPeer = p.state == TransferState.waitingForPeer;
        final titleText = isFailed
            ? ctrl.tr('ارسال ناموفق', 'Failed')
            : isCancelled
                ? ctrl.tr('لغو شد', 'Cancelled')
                : isWaitingPeer
                    ? ctrl.tr('در انتظار گیرنده (${p.percent}%)', 'Waiting (${p.percent}%)')
                    : '${p.percent}%';
        final subText = isWaitingPeer
            ? ctrl.tr('روی رله امن؛ تا رسیدن به گیرنده ۱۰۰٪ نمی‌شود', 'On blind relay; awaiting receiver')
            : p.formatProgressText(isFa: isFa);
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.62),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 40,
                height: 40,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    CircularProgressIndicator(
                      value: isCancelled ? 0 : (p.fraction > 0 ? p.fraction : null),
                      strokeWidth: 3,
                      color: isWaitingPeer ? Colors.amberAccent : Colors.white,
                      backgroundColor: Colors.white24,
                    ),
                    IconButton(
                      padding: EdgeInsets.zero,
                      iconSize: 18,
                      tooltip: isCancelled
                          ? ctrl.tr('تلاش مجدد', 'Retry')
                          : ctrl.tr('لغو ارسال', 'Cancel'),
                      onPressed: () {
                        if (isCancelled) {
                          final c = ctrl.store.findContact(msg.peerId);
                          if (c != null && msg.localPath.isNotEmpty) {
                            unawaited(ctrl.store.readMediaBytesAsync(msg.localPath).then((b) {
                              if (b != null && b.isNotEmpty) {
                                ctrl.node.sendBytesAsFileFast(
                                  c,
                                  msg.fileName,
                                  msg.mime,
                                  msg.kind,
                                  b,
                                  caption: msg.body,
                                  durSec: msg.durationSec,
                                );
                              }
                            }));
                          }
                        } else {
                          ctrl.node.cancelFileTransfer(msg.peerId, msg.id);
                        }
                      },
                      icon: Icon(
                        isCancelled ? Icons.refresh_rounded : Icons.close_rounded,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      titleText,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      subText,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white70, fontSize: 10.5),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _AsyncCachedImageBubble extends StatefulWidget {
  final MessageRecord msg;
  final AppController ctrl;
  final SottoPalette pal;
  final void Function(Uint8List bytes) onImageTap;

  const _AsyncCachedImageBubble({
    required this.msg,
    required this.ctrl,
    required this.pal,
    required this.onImageTap,
  });

  @override
  State<_AsyncCachedImageBubble> createState() => _AsyncCachedImageBubbleState();
}

class _AsyncCachedImageBubbleState extends State<_AsyncCachedImageBubble> {
  Uint8List? _bytes;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _AsyncCachedImageBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.msg.localPath != widget.msg.localPath) {
      _load();
    }
  }

  void _load() {
    final p = widget.msg.localPath;
    if (p.isEmpty) return;
    final cached = _MediaImageCache.get(p);
    if (cached != null) {
      _bytes = cached;
      return;
    }
    unawaited(widget.ctrl.store.readMediaBytesAsync(p).then((b) {
      if (b != null && b.isNotEmpty) {
        _MediaImageCache.put(p, b);
        if (mounted) setState(() => _bytes = b);
      }
    }));
  }

  @override
  Widget build(BuildContext context) {
    final b = _bytes;
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (b != null && b.isNotEmpty)
            GestureDetector(
              onTap: () => widget.onImageTap(b),
              child: Image.memory(
                b,
                width: 220,
                fit: BoxFit.cover,
                gaplessPlayback: true,
                errorBuilder: (_, _, _) => Container(
                  width: 220,
                  height: 150,
                  color: widget.pal.card,
                  alignment: Alignment.center,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.broken_image_outlined, size: 32, color: widget.pal.muted),
                      const SizedBox(height: 6),
                      Text(
                        widget.ctrl.tr('خطا در نمایش تصویر', 'Could not render image'),
                        style: TextStyle(fontSize: 11.5, color: widget.pal.muted),
                      ),
                    ],
                  ),
                ),
              ),
            )
          else
            Container(
              width: 220,
              height: 150,
              color: widget.pal.card,
              alignment: Alignment.center,
              child: Icon(Icons.photo_outlined, size: 34, color: widget.pal.muted),
            ),
          _TransferProgressOverlay(
            msg: widget.msg,
            ctrl: widget.ctrl,
            pal: widget.pal,
          ),
        ],
      ),
    );
  }
}

class _FileBubbleWithProgress extends StatelessWidget {
  final MessageRecord msg;
  final AppController ctrl;
  final SottoPalette pal;
  final Color fg;
  final Color subFg;

  const _FileBubbleWithProgress({
    required this.msg,
    required this.ctrl,
    required this.pal,
    required this.fg,
    required this.subFg,
  });

  @override
  Widget build(BuildContext context) {
    final isFa = ctrl.lang == 'fa';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.insert_drive_file_outlined, color: fg, size: 24),
            const SizedBox(width: 8),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    msg.fileName.isNotEmpty ? msg.fileName : ctrl.tr('فایل', 'File'),
                    style: TextStyle(color: fg, fontSize: 13.5, fontWeight: FontWeight.w600),
                  ),
                  if (msg.fileSize > 0)
                    Text(
                      TransferProgress.formatBytes(msg.fileSize, isFa: isFa),
                      style: TextStyle(color: subFg, fontSize: 11),
                    ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        _TransferProgressOverlay(msg: msg, ctrl: ctrl, pal: pal),
      ],
    );
  }
}
