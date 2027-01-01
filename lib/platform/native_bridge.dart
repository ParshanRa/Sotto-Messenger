import 'dart:io';
import 'package:flutter/services.dart';

class PickedMediaFile {
  final String name;
  final String mime;
  final Uint8List bytes;
  final int durationSec;

  const PickedMediaFile({
    required this.name,
    required this.mime,
    required this.bytes,
    this.durationSec = 0,
  });
}

/// Cross-platform native bridge (Android MethodChannel + Desktop OS dialogs).
class SottoNativeBridge {
  static const MethodChannel _ch = MethodChannel('ir.sotto.messenger/native');

  static Future<bool> canUseBiometric() async {
    if (!Platform.isAndroid) return false;
    try {
      return (await _ch.invokeMethod<bool>('canUseBiometric')) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> authenticateBiometric({
    required String title,
    String subtitle = '',
    required String cancel,
  }) async {
    if (!Platform.isAndroid) return false;
    try {
      return (await _ch.invokeMethod<bool>('authenticateBiometric', {
            'title': title,
            'subtitle': subtitle,
            'cancel': cancel,
          })) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<String?> scanQrCode({required String prompt}) async {
    if (!Platform.isAndroid) return null;
    try {
      final res = await _ch.invokeMethod<String>('scanQrCode', {'prompt': prompt});
      return (res != null && res.trim().isNotEmpty) ? res.trim() : null;
    } catch (_) {
      return null;
    }
  }

  static Future<PickedMediaFile?> capturePhoto() async {
    if (!Platform.isAndroid) return null;
    try {
      final res = await _ch.invokeMethod<Map<Object?, Object?>>('capturePhoto');
      return _parsePicked(res);
    } catch (_) {
      return null;
    }
  }

  static Future<PickedMediaFile?> pickFile({required String mime}) async {
    if (Platform.isAndroid) {
      try {
        final res = await _ch.invokeMethod<Map<Object?, Object?>>('pickFile', {'mime': mime});
        return _parsePicked(res);
      } catch (_) {
        return null;
      }
    }
    if (Platform.isWindows) {
      return _pickDesktopWindows(mime);
    }
    if (Platform.isLinux) {
      return _pickDesktopLinux(mime);
    }
    return null;
  }

  static Future<bool> startVoiceRecord() async {
    if (!Platform.isAndroid) return false;
    try {
      return (await _ch.invokeMethod<bool>('startVoiceRecord')) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<PickedMediaFile?> stopVoiceRecord() async {
    if (!Platform.isAndroid) return null;
    try {
      final res = await _ch.invokeMethod<Map<Object?, Object?>>('stopVoiceRecord');
      return _parsePicked(res);
    } catch (_) {
      return null;
    }
  }

  static Future<void> cancelVoiceRecord() async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('cancelVoiceRecord');
    } catch (_) {}
  }

  static Future<bool> playAudioBytes(Uint8List bytes, {String ext = 'm4a'}) async {
    if (!Platform.isAndroid) return false;
    try {
      return (await _ch.invokeMethod<bool>('playAudioBytes', {
            'bytes': bytes,
            'ext': ext,
          })) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> installApk(String apkPath) async {
    if (!Platform.isAndroid) return false;
    try {
      return (await _ch.invokeMethod<bool>('installApk', {'path': apkPath})) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> showMessageNotification({
    required String peerId,
    required String title,
    required String body,
  }) async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('showMessageNotification', {
        'peerId': peerId,
        'title': title,
        'body': body,
      });
    } catch (_) {}
  }

  static Future<void> clearNotification(String peerId) async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('clearNotification', {'peerId': peerId});
    } catch (_) {}
  }

  static Future<void> setBackgroundService({required bool enabled}) async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('setBackgroundService', {'enabled': enabled});
    } catch (_) {}
  }

  static PickedMediaFile? _parsePicked(Map<Object?, Object?>? m) {
    if (m == null) return null;
    final bytes = m['bytes'];
    if (bytes is! Uint8List || bytes.isEmpty) return null;
    return PickedMediaFile(
      name: (m['name'] as String?) ?? 'file',
      mime: (m['mime'] as String?) ?? 'application/octet-stream',
      bytes: bytes,
      durationSec: (m['durationSec'] as int?) ?? 0,
    );
  }

  static Future<PickedMediaFile?> _pickDesktopWindows(String mime) async {
    final filter = mime.startsWith('image/')
        ? 'Images (*.png;*.jpg;*.jpeg;*.webp)|*.png;*.jpg;*.jpeg;*.webp|All Files (*.*)|*.*'
        : mime.startsWith('audio/')
            ? 'Audio (*.mp3;*.wav;*.m4a;*.ogg;*.flac)|*.mp3;*.wav;*.m4a;*.ogg;*.flac|All Files (*.*)|*.*'
            : 'All Files (*.*)|*.*';
    try {
      final proc = await Process.run('powershell', [
        '-NoProfile',
        '-STA',
        '-Command',
        'Add-Type -AssemblyName System.Windows.Forms; '
            '\$d = New-Object System.Windows.Forms.OpenFileDialog; '
            '\$d.Filter = "$filter"; '
            'if (\$d.ShowDialog() -eq "OK") { Write-Output \$d.FileName }',
      ]);
      final path = (proc.stdout as String).trim();
      if (path.isEmpty) return null;
      return _readLocalFile(File(path), fallbackMime: mime);
    } catch (_) {
      return null;
    }
  }

  static Future<PickedMediaFile?> _pickDesktopLinux(String mime) async {
    try {
      final args = <String>['--file-selection'];
      if (mime.startsWith('image/')) {
        args.add('--file-filter=Images | *.png *.jpg *.jpeg *.webp');
      } else if (mime.startsWith('audio/')) {
        args.add('--file-filter=Audio | *.mp3 *.wav *.m4a *.ogg *.flac');
      }
      final proc = await Process.run('zenity', args);
      final path = (proc.stdout as String).trim();
      if (path.isEmpty) return null;
      return _readLocalFile(File(path), fallbackMime: mime);
    } catch (_) {
      return null;
    }
  }

  static PickedMediaFile? _readLocalFile(File f, {required String fallbackMime}) {
    if (!f.existsSync()) return null;
    final bytes = f.readAsBytesSync();
    if (bytes.isEmpty) return null;
    final name = f.uri.pathSegments.isNotEmpty ? f.uri.pathSegments.last : 'file';
    final lower = name.toLowerCase();
    final mime = lower.endsWith('.png')
        ? 'image/png'
        : (lower.endsWith('.jpg') || lower.endsWith('.jpeg'))
            ? 'image/jpeg'
            : lower.endsWith('.webp')
                ? 'image/webp'
                : lower.endsWith('.mp3')
                    ? 'audio/mpeg'
                    : lower.endsWith('.wav')
                        ? 'audio/wav'
                        : lower.endsWith('.m4a')
                            ? 'audio/mp4'
                            : (fallbackMime == '*/*' ? 'application/octet-stream' : fallbackMime);
    return PickedMediaFile(name: name, mime: mime, bytes: bytes);
  }
}
