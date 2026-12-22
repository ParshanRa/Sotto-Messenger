import 'dart:convert';
import 'dart:typed_data';

/// Compact Base64URL wire transport codec (`~L4:...`) for Sotto PC3/PC4 envelopes.
/// 100% interoperable with Android WireCodec.kt, Windows WireCodec.cs, and official builds.
class WireCodec {
  static String dress(Uint8List payload) {
    if (payload.isEmpty) return '';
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
    throw const FormatException('Unsupported wire format');
  }
}
