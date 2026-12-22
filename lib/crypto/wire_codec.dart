import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

typedef _ScEntryNative = Int32 Function(
  Uint32 op,
  Uint64 tok,
  Pointer<Uint8> inBuf,
  Int32 inLen,
  Pointer<Uint8> outBuf,
  Int32 outCap,
);
typedef _ScEntryDart = int Function(
  int op,
  int tok,
  Pointer<Uint8> inBuf,
  int inLen,
  Pointer<Uint8> outBuf,
  int outCap,
);
typedef _MallocNative = Pointer<Uint8> Function(IntPtr size);
typedef _MallocDart = Pointer<Uint8> Function(int size);
typedef _FreeNative = Void Function(Pointer<Uint8> ptr);
typedef _FreeDart = void Function(Pointer<Uint8> ptr);

/// Pluggable wire transport codec for Sotto PC3/PC4 encrypted envelopes.
/// - Open-source builds encode envelopes with compact Base64URL (`~L4:...`).
/// - Official release builds dynamically load the optional native transport plugin via `dart:ffi`.
/// - Both builds are 100% 2-way interoperable.
class WireCodec {
  static const int _opInit = 0x10;
  static const int _opEnc = 0x21;
  static const int _opDec = 0x32;
  static const int _opChk = 0x43;
  static const int _handshakeMask = 0xA5C391F07E42B81D;
  static const int _callMixPrime = 0x9E3779B97F4A7C15;

  static bool _initialized = false;
  static bool _nativeReady = false;
  static _ScEntryDart? _dispatch;
  static _MallocDart? _malloc;
  static _FreeDart? _free;
  static int _sessionTok = 0;

  static bool get isNativePoeticAvailable {
    _ensureLoaded();
    return _nativeReady;
  }

  static int _callToken(int inLen) => _sessionTok ^ ((inLen & 0xFFFFFFFF) * _callMixPrime);

  static void _ensureLoaded() {
    if (_initialized) return;
    _initialized = true;
    try {
      final DynamicLibrary libc = Platform.isWindows
          ? DynamicLibrary.open('msvcrt.dll')
          : DynamicLibrary.process();
      _malloc = libc.lookupFunction<_MallocNative, _MallocDart>('malloc');
      _free = libc.lookupFunction<_FreeNative, _FreeDart>('free');

      DynamicLibrary? lib;
      final candidates = <String>[];
      if (Platform.isAndroid) {
        candidates.add('libsotto_rn.so');
      } else if (Platform.isWindows) {
        final exeDir = File(Platform.resolvedExecutable).parent.path;
        candidates.add('$exeDir${Platform.pathSeparator}sotto_rn.dll');
        candidates.add('sotto_rn.dll');
      } else if (Platform.isLinux) {
        final exeDir = File(Platform.resolvedExecutable).parent.path;
        candidates.add('$exeDir${Platform.pathSeparator}lib${Platform.pathSeparator}libsotto_rn.so');
        candidates.add('$exeDir${Platform.pathSeparator}libsotto_rn.so');
        candidates.add('libsotto_rn.so');
      }
      for (final name in candidates) {
        try {
          lib = DynamicLibrary.open(name);
          break;
        } catch (_) {}
      }
      if (lib == null) return;

      final fn = lib.lookupFunction<_ScEntryNative, _ScEntryDart>('_sc_v1');
      final inPtr = _malloc!(16);
      final outPtr = _malloc!(8);
      try {
        final rng = Random.secure();
        final inView = inPtr.asTypedList(16);
        for (var i = 0; i < 16; i++) {
          inView[i] = rng.nextInt(256);
        }
        final rc = fn(_opInit, 0, inPtr, 16, outPtr, 8);
        if (rc != 8) return;
        final outView = outPtr.asTypedList(8);
        var masked = 0;
        for (var i = 0; i < 8; i++) {
          masked |= (outView[i] & 0xFF) << (i * 8);
        }
        _sessionTok = masked ^ _handshakeMask;
        if (_sessionTok != 0) {
          _dispatch = fn;
          _nativeReady = true;
        }
      } finally {
        _free!(inPtr);
        _free!(outPtr);
      }
    } catch (_) {
      _nativeReady = false;
    }
  }

  static bool looksLikePoetic(String wireText) {
    final t = wireText.trim();
    if (t.isEmpty || t.startsWith('~L4:')) return false;
    _ensureLoaded();
    if (!_nativeReady) return false;
    final utf = utf8.encode(t);
    final inPtr = _malloc!(utf.length);
    try {
      inPtr.asTypedList(utf.length).setAll(0, utf);
      return _dispatch!(_opChk, _callToken(utf.length), inPtr, utf.length, nullptr, 0) != 0;
    } finally {
      _free!(inPtr);
    }
  }

  static String dress(Uint8List payload, {bool forceCompact = false}) {
    if (payload.isEmpty) return '';
    _ensureLoaded();
    if (_nativeReady && !forceCompact && payload.length >= 48 && payload.length <= 3600) {
      final cap = payload.length * 32 + 512;
      final inPtr = _malloc!(payload.length);
      final outPtr = _malloc!(cap);
      try {
        inPtr.asTypedList(payload.length).setAll(0, payload);
        final n = _dispatch!(_opEnc, _callToken(payload.length), inPtr, payload.length, outPtr, cap);
        if (n > 0) {
          return utf8.decode(outPtr.asTypedList(n), allowMalformed: false);
        }
      } catch (_) {
      } finally {
        _free!(inPtr);
        _free!(outPtr);
      }
    }
    final b64 = base64Url.encode(payload).replaceAll('=', '');
    return '~L4:$b64';
  }

  static Uint8List undress(String wireText) {
    final t = wireText.trim();
    if (t.isEmpty) return Uint8List(0);
    if (t.startsWith('~L4:')) {
      var b64 = t.substring(4).replaceAll('-', '+').replaceAll('_', '/');
      switch (b64.length % 4) {
        case 2:
          b64 += '==';
          break;
        case 3:
          b64 += '=';
          break;
      }
      return base64.decode(b64);
    }
    _ensureLoaded();
    if (_nativeReady) {
      final utf = utf8.encode(t);
      final cap = utf.length < 8192 ? 8192 : utf.length;
      final inPtr = _malloc!(utf.length);
      final outPtr = _malloc!(cap);
      try {
        inPtr.asTypedList(utf.length).setAll(0, utf);
        if (_dispatch!(_opChk, _callToken(utf.length), inPtr, utf.length, nullptr, 0) != 0) {
          final n = _dispatch!(_opDec, _callToken(utf.length), inPtr, utf.length, outPtr, cap);
          if (n > 0) {
            return Uint8List.fromList(outPtr.asTypedList(n));
          }
        }
      } finally {
        _free!(inPtr);
        _free!(outPtr);
      }
    }
    throw const FormatException('Unsupported wire format');
  }
}
