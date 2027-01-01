import 'dart:async';
import 'dart:io';
import 'package:material_ui/material_ui.dart';
import '../data/local_store.dart';
import '../data/models.dart';
import '../net/peer_node.dart';
import '../platform/native_bridge.dart';
import 'l10n.dart';
import 'sotto_theme.dart';

class CallUiState {
  final bool active;
  final bool incoming;
  final bool connected;
  final String peerId;
  final String peerName;
  final String callId;
  final int startedAtSec;
  final bool muted;
  final bool speaker;

  const CallUiState({
    this.active = false,
    this.incoming = false,
    this.connected = false,
    this.peerId = '',
    this.peerName = '',
    this.callId = '',
    this.startedAtSec = 0,
    this.muted = false,
    this.speaker = false,
  });

  CallUiState copyWith({
    bool? active,
    bool? incoming,
    bool? connected,
    int? startedAtSec,
    bool? muted,
    bool? speaker,
  }) =>
      CallUiState(
        active: active ?? this.active,
        incoming: incoming ?? this.incoming,
        connected: connected ?? this.connected,
        peerId: peerId,
        peerName: peerName,
        callId: callId,
        startedAtSec: startedAtSec ?? this.startedAtSec,
        muted: muted ?? this.muted,
        speaker: speaker ?? this.speaker,
      );
}

class AppController extends ChangeNotifier {
  final LocalStore store;
  final PeerNode node;
  final bool _autoStartNetwork;

  bool isLocked;
  bool isAppInBackground = false;
  CallUiState callState = const CallUiState();
  Timer? _callTimer;
  int callElapsedSec = 0;

  AppController._internal(this.store, this.node, {bool autoStartNetwork = true})
      : _autoStartNetwork = autoStartNetwork,
        isLocked = store.hasIdentity && store.hasLockPin {
    node.onMessageReceived = _handleIncomingMessage;
    node.onMessageUpdated = (_) => notifyListeners();
    node.onContactAdded = (_) => notifyListeners();
    node.onPeerDiscovered = (_) => notifyListeners();
    node.onPeerStatusChanged = (_) => notifyListeners();
    node.onCallSignal = _onCallSignal;
    if (autoStartNetwork) {
      unawaited(node.start());
    }
  }

  void setAppInBackground(bool inBackground) {
    isAppInBackground = inBackground;
    node.relay.backgroundMode = inBackground;
    if (store.hasIdentity) {
      unawaited(SottoNativeBridge.setBackgroundService(enabled: true));
    }
  }

  void _handleIncomingMessage(MessageRecord m) {
    if (!m.fromMe && (isAppInBackground || node.activeChatPeerId != m.peerId)) {
      final c = store.findContact(m.peerId);
      final title = (c != null && c.name.isNotEmpty) ? c.name : tr('پیام جدید', 'New message');
      final preview = switch (m.kind) {
        'image' => tr('📷 تصویر', '📷 Photo'),
        'voice' => tr('🎤 یادداشت صوتی', '🎤 Voice note'),
        'file' => tr('📎 فایل: ${m.fileName}', '📎 File: ${m.fileName}'),
        _ => m.body.isNotEmpty ? m.body : tr('پیام جدید', 'New message'),
      };
      unawaited(
        SottoNativeBridge.showMessageNotification(
          peerId: m.peerId,
          title: title,
          body: preview,
        ),
      );
    }
    notifyListeners();
  }

  factory AppController.create({Directory? baseDir, bool autoStartNetwork = true}) {
    final store = LocalStore(baseDir: baseDir);
    final node = PeerNode(store);
    return AppController._internal(store, node, autoStartNetwork: autoStartNetwork);
  }

  String get lang => store.prefs.language;
  bool get isRtl => lang == 'fa';
  String tr(String fa, String en) => L10n.tr(lang, fa, en);

  SottoPalette paletteFor(BuildContext context) {
    final sysDark =
        MediaQuery.platformBrightnessOf(context) == Brightness.dark;
    return SottoThemes.get(
      store.prefs.theme,
      accentHex: store.prefs.accentHex,
      isSystemDark: sysDark,
    );
  }

  void refresh() => notifyListeners();

  void completeOnboarding(String displayName) {
    store.initIdentity(displayName);
    isLocked = false;
    if (_autoStartNetwork) {
      node.restartAfterIdentityCreated();
    }
    notifyListeners();
  }

  /// Returns 1=unlocked, 2=emergency wiped, 0=invalid.
  int submitLockPin(String pin) {
    final res = store.checkPinOrWipe(pin);
    if (res == 1) {
      isLocked = false;
      notifyListeners();
    } else if (res == 2) {
      // Silent zero-confirmation Emergency Wipe / Duress PIN
      node.stop();
      store.executeEmergencyWipe();
      isLocked = false;
      notifyListeners();
    }
    return res;
  }

  void lockAppNow() {
    if (store.hasLockPin) {
      isLocked = true;
      notifyListeners();
    }
  }

  void unlockWithBiometric() {
    isLocked = false;
    notifyListeners();
  }

  void setActiveChat(String? peerId) {
    node.activeChatPeerId = peerId;
    if (peerId != null) {
      store.clearUnread(peerId);
      unawaited(SottoNativeBridge.clearNotification(peerId));
      final c = store.findContact(peerId);
      if (c != null && !c.isSelf && c.chatType == 'dm') {
        node.sendReadReceipt(peerId, all: true);
      }
      scheduleMicrotask(notifyListeners);
    }
  }

  void startOutgoingCall(ContactRecord contact) {
    final callId = 'call_${DateTime.now().millisecondsSinceEpoch}';
    callState = CallUiState(
      active: true,
      incoming: false,
      connected: false,
      peerId: contact.id,
      peerName: contact.name,
      callId: callId,
    );
    callElapsedSec = 0;
    notifyListeners();
    unawaited(node.sendCallSignal(contact, 'offer', callId));
  }

  void acceptIncomingCall() {
    final c = store.findContact(callState.peerId);
    if (c == null) {
      endCall();
      return;
    }
    callState = callState.copyWith(
      incoming: false,
      connected: true,
      startedAtSec: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    );
    _startCallTimer();
    notifyListeners();
    unawaited(node.sendCallSignal(c, 'answer', callState.callId));
  }

  void endCall({bool notifyPeer = true}) {
    final prev = callState;
    _callTimer?.cancel();
    _callTimer = null;
    callElapsedSec = 0;
    callState = const CallUiState();
    notifyListeners();
    if (notifyPeer && prev.active && prev.peerId.isNotEmpty) {
      final c = store.findContact(prev.peerId);
      if (c != null) {
        unawaited(
          node.sendCallSignal(c, prev.incoming ? 'reject' : 'end', prev.callId),
        );
      }
    }
  }

  void toggleCallMute() {
    callState = callState.copyWith(muted: !callState.muted);
    notifyListeners();
  }

  void toggleCallSpeaker() {
    callState = callState.copyWith(speaker: !callState.speaker);
    notifyListeners();
  }

  void _startCallTimer() {
    _callTimer?.cancel();
    _callElapsedReset();
    _callTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      callElapsedSec++;
      notifyListeners();
    });
  }

  void _callElapsedReset() => callElapsedSec = 0;

  void _onCallSignal(CallSignal sig) {
    if (sig.action == 'offer') {
      if (callState.active) return;
      callState = CallUiState(
        active: true,
        incoming: true,
        connected: false,
        peerId: sig.peerId,
        peerName: sig.peerName,
        callId: sig.callId,
      );
      notifyListeners();
    } else if (sig.action == 'answer' && callState.active && callState.callId == sig.callId) {
      callState = callState.copyWith(
        connected: true,
        startedAtSec: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      );
      _startCallTimer();
      notifyListeners();
    } else if ((sig.action == 'end' || sig.action == 'reject') &&
        callState.active &&
        callState.callId == sig.callId) {
      endCall(notifyPeer: false);
    }
  }

  @override
  void dispose() {
    _callTimer?.cancel();
    node.stop();
    super.dispose();
  }
}
