import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

/// Acoustic Crystal Chime — 16-FSK tone modem at 16 kHz 16-bit mono PCM (1400..3050 Hz).
/// 100% byte-for-byte compatible with Android AcousticChime.kt & Windows AcousticChime.cs.
class AcousticChime {
  static const int sampleRate = 16000;
  static const int symbolSamples = 640; // 40 ms per tone
  static const double _syncFreqA = 1100.0;
  static const double _syncFreqB = 1250.0;
  static final List<double> _dataFreqs =
      List<double>.generate(16, (i) => 1400.0 + i * 110.0);

  static int _crc16(Uint8List data) {
    var crc = 0xFFFF;
    for (final b in data) {
      crc ^= (b & 0xFF) << 8;
      for (var bit = 0; bit < 8; bit++) {
        crc = (crc & 0x8000) != 0
            ? ((crc << 1) ^ 0x1021) & 0xFFFF
            : (crc << 1) & 0xFFFF;
      }
    }
    return crc;
  }

  static void _appendTone(Int16List dst, int offset, double freq, double amp) {
    final twoPiF = 2.0 * pi * freq / sampleRate;
    final edge = symbolSamples ~/ 8;
    for (var n = 0; n < symbolSamples; n++) {
      double env;
      if (n < edge) {
        env = 0.5 * (1.0 - cos(pi * n / edge));
      } else if (n >= symbolSamples - edge) {
        env = 0.5 * (1.0 - cos(pi * (symbolSamples - 1 - n) / edge));
      } else {
        env = 1.0;
      }
      final s = sin(twoPiF * n) * env * amp;
      dst[offset + n] = (s * 28000.0).toInt();
    }
  }

  static Uint8List encodeToPcm(String text) {
    final payload = Uint8List.fromList(utf8.encode(text.trim()));
    if (payload.isEmpty || payload.length > 120) {
      throw ArgumentError('Acoustic chime payload must be 1..120 bytes');
    }
    final frame = Uint8List(1 + payload.length + 2);
    frame[0] = payload.length;
    frame.setRange(1, 1 + payload.length, payload);
    final crc = _crc16(payload);
    frame[1 + payload.length] = (crc >>> 8) & 0xFF;
    frame[2 + payload.length] = crc & 0xFF;

    final totalSymbols = 4 + frame.length * 2 + 2;
    final samples = Int16List(totalSymbols * symbolSamples);
    var sym = 0;
    _appendTone(samples, (sym++) * symbolSamples, _syncFreqA, 0.95);
    _appendTone(samples, (sym++) * symbolSamples, _syncFreqB, 0.95);
    _appendTone(samples, (sym++) * symbolSamples, _syncFreqA, 0.95);
    _appendTone(samples, (sym++) * symbolSamples, _syncFreqB, 0.95);

    for (final b in frame) {
      final v = b & 0xFF;
      _appendTone(samples, (sym++) * symbolSamples, _dataFreqs[(v >>> 4) & 0x0F], 0.9);
      _appendTone(samples, (sym++) * symbolSamples, _dataFreqs[v & 0x0F], 0.9);
    }

    final out = Uint8List(samples.length * 2);
    final bd = ByteData.sublistView(out);
    for (var i = 0; i < samples.length; i++) {
      bd.setInt16(i * 2, samples[i], Endian.little);
    }
    return out;
  }

  static Uint8List wrapWav(Uint8List pcm) {
    final out = Uint8List(44 + pcm.length);
    final bd = ByteData.sublistView(out);
    out.setRange(0, 4, ascii.encode('RIFF'));
    bd.setUint32(4, 36 + pcm.length, Endian.little);
    out.setRange(8, 12, ascii.encode('WAVE'));
    out.setRange(12, 16, ascii.encode('fmt '));
    bd.setUint32(16, 16, Endian.little);
    bd.setUint16(20, 1, Endian.little);
    bd.setUint16(22, 1, Endian.little);
    bd.setUint32(24, sampleRate, Endian.little);
    bd.setUint32(28, sampleRate * 2, Endian.little);
    bd.setUint16(32, 2, Endian.little);
    bd.setUint16(34, 16, Endian.little);
    out.setRange(36, 40, ascii.encode('data'));
    bd.setUint32(40, pcm.length, Endian.little);
    out.setRange(44, out.length, pcm);
    return out;
  }

  static Uint8List extractPcmFromWav(Uint8List wav) {
    if (wav.length < 44) return Uint8List(0);
    final bd = ByteData.sublistView(wav);
    var pos = 12;
    while (pos + 8 <= wav.length) {
      final id = ascii.decode(Uint8List.sublistView(wav, pos, pos + 4));
      final len = bd.getUint32(pos + 4, Endian.little);
      pos += 8;
      if (id == 'data' && len > 0 && pos + len <= wav.length) {
        return Uint8List.fromList(Uint8List.sublistView(wav, pos, pos + len));
      }
      pos += len;
    }
    return Uint8List(0);
  }

  static Uint8List encodeToWav(String text) => wrapWav(encodeToPcm(text));
  static String? decodeFromWav(Uint8List wav) => decodeFromPcm(extractPcmFromWav(wav));

  static double _goertzelMag(Int16List samples, int offset, int len, double freq) {
    final omega = 2.0 * pi * freq / sampleRate;
    final coeff = 2.0 * cos(omega);
    var s1 = 0.0;
    var s2 = 0.0;
    final end = offset + len;
    for (var i = offset; i < end; i++) {
      final s0 = samples[i].toDouble() + coeff * s1 - s2;
      s2 = s1;
      s1 = s0;
    }
    return s1 * s1 + s2 * s2 - coeff * s1 * s2;
  }

  static int _detectNibble(Int16List samples, int offset) {
    var best = 0;
    var bestMag = -1.0;
    final trim = symbolSamples ~/ 10;
    final start = offset + trim;
    final len = symbolSamples - 2 * trim;
    for (var i = 0; i < 16; i++) {
      final m = _goertzelMag(samples, start, len, _dataFreqs[i]);
      if (m > bestMag) {
        bestMag = m;
        best = i;
      }
    }
    return best;
  }

  static bool _isSyncTone(Int16List samples, int offset, double targetFreq) {
    final trim = symbolSamples ~/ 10;
    final start = offset + trim;
    final len = symbolSamples - 2 * trim;
    final target = _goertzelMag(samples, start, len, targetFreq);
    final other = _goertzelMag(
      samples,
      start,
      len,
      targetFreq == _syncFreqA ? _syncFreqB : _syncFreqA,
    );
    final data0 = _goertzelMag(samples, start, len, _dataFreqs[0]);
    return target > 1e6 && target > other * 2.0 && target > data0 * 1.6;
  }

  static String? decodeFromPcm(Uint8List pcmBytes) {
    if (pcmBytes.length < symbolSamples * 12 * 2) return null;
    final nSamples = pcmBytes.length ~/ 2;
    final samples = Int16List(nSamples);
    final bd = ByteData.sublistView(pcmBytes);
    for (var i = 0; i < nSamples; i++) {
      samples[i] = bd.getInt16(i * 2, Endian.little);
    }

    // AGC for quiet microphone recordings
    var peak = 0;
    for (var i = 0; i < nSamples; i++) {
      final a = samples[i].abs();
      if (a > peak) peak = a;
    }
    if (peak >= 41 && peak <= 17999) {
      final gain = min(40.0, 26000.0 / peak);
      for (var i = 0; i < nSamples; i++) {
        samples[i] = (samples[i] * gain).toInt().clamp(-32767, 32767);
      }
    }

    final step = symbolSamples ~/ 4;
    final maxStart = nSamples - symbolSamples * 10;
    for (var pos = 0; pos <= maxStart; pos += step) {
      if (_isSyncTone(samples, pos, _syncFreqA) &&
          _isSyncTone(samples, pos + symbolSamples, _syncFreqB) &&
          _isSyncTone(samples, pos + 2 * symbolSamples, _syncFreqA) &&
          _isSyncTone(samples, pos + 3 * symbolSamples, _syncFreqB)) {
        var bestPos = pos;
        var bestScore = -1.0;
        final lo = max(0, pos - step);
        final hi = min(maxStart, pos + step);
        for (var cand = lo; cand <= hi; cand += 32) {
          final sc = _goertzelMag(samples, cand, symbolSamples, _syncFreqA) +
              _goertzelMag(samples, cand + symbolSamples, symbolSamples, _syncFreqB);
          if (sc > bestScore) {
            bestScore = sc;
            bestPos = cand;
          }
        }
        final decoded = _tryDecodeAt(samples, bestPos + 4 * symbolSamples);
        if (decoded != null) return decoded;
      }
    }
    return null;
  }

  static String? _tryDecodeAt(Int16List samples, int dataStart) {
    if (dataStart + 2 * symbolSamples > samples.length) return null;
    final lenHi = _detectNibble(samples, dataStart);
    final lenLo = _detectNibble(samples, dataStart + symbolSamples);
    final payloadLen = (lenHi << 4) | lenLo;
    if (payloadLen < 1 || payloadLen > 120) return null;

    final needSymbols = (1 + payloadLen + 2) * 2;
    if (dataStart + needSymbols * symbolSamples > samples.length) return null;

    final payload = Uint8List(payloadLen);
    var sym = 2;
    for (var i = 0; i < payloadLen; i++) {
      final h = _detectNibble(samples, dataStart + (sym++) * symbolSamples);
      final l = _detectNibble(samples, dataStart + (sym++) * symbolSamples);
      payload[i] = (h << 4) | l;
    }
    final cHi = (_detectNibble(samples, dataStart + (sym++) * symbolSamples) << 4) |
        _detectNibble(samples, dataStart + (sym++) * symbolSamples);
    final cLo = (_detectNibble(samples, dataStart + (sym++) * symbolSamples) << 4) |
        _detectNibble(samples, dataStart + (sym++) * symbolSamples);
    if (((cHi << 8) | cLo) != _crc16(payload)) return null;
    return utf8.decode(payload, allowMalformed: true);
  }
}
