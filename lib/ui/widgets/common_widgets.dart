import 'dart:convert';
import 'dart:typed_data';
import 'package:material_ui/material_ui.dart';
import '../../crypto/qr_gen.dart';
import '../../data/models.dart';
import '../sotto_theme.dart';

/// Editorial brand mark using the bundled Sotto logos (`sotto-dark.png` / `sotto-light.png`).
class SottoBrandMark extends StatelessWidget {
  final SottoPalette pal;
  final double size;

  const SottoBrandMark({super.key, required this.pal, this.size = 64});

  @override
  Widget build(BuildContext context) {
    final asset = pal.isDark
        ? 'assets/brand/sotto-light.png'
        : 'assets/brand/sotto-dark.png';
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.24),
      child: Image.asset(
        asset,
        width: size,
        height: size,
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) => Container(
          width: size,
          height: size,
          color: pal.accent,
          alignment: Alignment.center,
          child: Text(
            'S',
            style: TextStyle(
              color: pal.onAccent,
              fontSize: size * 0.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }
}

/// Avatar circle with initials, base64 photo decoding, saved-notes icon, and optional online dot.
class SottoAvatar extends StatelessWidget {
  final SottoPalette pal;
  final String name;
  final String keySeed;
  final String avatarB64;
  final double radius;
  final bool isSelf;
  final bool isGroup;
  final bool online;

  const SottoAvatar({
    super.key,
    required this.pal,
    required this.name,
    required this.keySeed,
    this.avatarB64 = '',
    this.radius = 24,
    this.isSelf = false,
    this.isGroup = false,
    this.online = false,
  });

  Uint8List? _tryDecodeAvatar() {
    if (avatarB64.trim().isEmpty) return null;
    try {
      return base64.decode(avatarB64);
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _tryDecodeAvatar();
    final bg = pal.avatarColor(keySeed, isSelf: isSelf);
    final initials = name.trim().isEmpty
        ? '?'
        : name.trim().characters.first.toUpperCase();

    Widget circle;
    if (bytes != null && bytes.isNotEmpty) {
      circle = CircleAvatar(
        radius: radius,
        backgroundImage: MemoryImage(bytes),
        backgroundColor: bg,
      );
    } else if (isSelf) {
      circle = CircleAvatar(
        radius: radius,
        backgroundColor: pal.accent,
        child: Icon(
          Icons.bookmark_outline_rounded,
          color: pal.onAccent,
          size: radius * 0.95,
        ),
      );
    } else if (isGroup) {
      circle = CircleAvatar(
        radius: radius,
        backgroundColor: bg,
        child: Icon(
          Icons.group_outlined,
          color: pal.text,
          size: radius * 0.95,
        ),
      );
    } else {
      circle = CircleAvatar(
        radius: radius,
        backgroundColor: bg,
        child: Text(
          initials,
          style: TextStyle(
            color: pal.text,
            fontSize: radius * 0.78,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
    }

    if (!online || isSelf) return circle;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        circle,
        PositionedDirectional(
          end: 0,
          bottom: 0,
          child: Container(
            width: radius * 0.52,
            height: radius * 0.52,
            decoration: BoxDecoration(
              color: pal.accent,
              shape: BoxShape.circle,
              border: Border.all(color: pal.surface, width: 2),
            ),
          ),
        ),
      ],
    );
  }
}

/// 4-stage delivery/read tick indicator (pending clock, sent ✓, delivered/acked ✓✓, read accented ✓✓).
class TickIndicator extends StatelessWidget {
  final MessageRecord msg;
  final Color mutedColor;
  final Color readColor;

  const TickIndicator({
    super.key,
    required this.msg,
    required this.mutedColor,
    required this.readColor,
  });

  @override
  Widget build(BuildContext context) {
    if (!msg.fromMe) return const SizedBox.shrink();
    if (!msg.delivered) {
      return Icon(Icons.schedule_rounded, size: 13, color: mutedColor);
    }
    if (msg.read) {
      return Icon(Icons.done_all_rounded, size: 14, color: readColor);
    }
    if (msg.acked) {
      return Icon(Icons.done_all_rounded, size: 14, color: mutedColor);
    }
    return Icon(Icons.done_rounded, size: 14, color: mutedColor);
  }
}

/// Pure-Flutter QR Code widget rendered directly from zero-dependency `QrGen.encode`.
class SottoQrWidget extends StatelessWidget {
  final String data;
  final double size;
  final Color foreground;
  final Color background;

  const SottoQrWidget({
    super.key,
    required this.data,
    this.size = 220,
    this.foreground = const Color(0xFF171512),
    this.background = Colors.white,
  });

  @override
  Widget build(BuildContext context) {
    List<List<bool>> matrix;
    try {
      matrix = QrGen.encode(data);
    } catch (_) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(12),
        ),
        alignment: Alignment.center,
        child: const Text('Invite too long for QR'),
      );
    }
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(16),
      ),
      child: CustomPaint(
        size: Size.square(size),
        painter: _QrPainter(matrix, foreground),
      ),
    );
  }
}

class _QrPainter extends CustomPainter {
  final List<List<bool>> matrix;
  final Color fg;

  _QrPainter(this.matrix, this.fg);

  @override
  void paint(Canvas canvas, Size size) {
    final n = matrix.length;
    if (n == 0) return;
    final cell = size.width / n;
    final paint = Paint()..color = fg;
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        if (matrix[y][x]) {
          canvas.drawRect(
            Rect.fromLTWH(x * cell, y * cell, cell + 0.35, cell + 0.35),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _QrPainter oldDelegate) =>
      oldDelegate.matrix != matrix || oldDelegate.fg != fg;
}

class EditorialSectionHeader extends StatelessWidget {
  final String title;
  final SottoPalette pal;

  const EditorialSectionHeader({
    super.key,
    required this.title,
    required this.pal,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
      child: Text(
        title.toUpperCase(),
        style: TextStyle(
          fontSize: 11,
          letterSpacing: 0.9,
          fontWeight: FontWeight.w700,
          color: pal.muted,
        ),
      ),
    );
  }
}

class KeyChangedBanner extends StatelessWidget {
  final SottoPalette pal;
  final String text;
  final String actionLabel;
  final VoidCallback onVerify;

  const KeyChangedBanner({
    super.key,
    required this.pal,
    required this.text,
    required this.actionLabel,
    required this.onVerify,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: pal.danger.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: pal.danger.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          Icon(Icons.gpp_maybe_outlined, color: pal.danger, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 12.5, color: pal.text),
            ),
          ),
          TextButton(
            onPressed: onVerify,
            child: Text(
              actionLabel,
              style: TextStyle(color: pal.danger, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}

/// Interactive scrubbable voice-note waveform widget.
class VoiceBubbleContent extends StatefulWidget {
  final int durationSec;
  final Color fg;
  final Color track;

  const VoiceBubbleContent({
    super.key,
    required this.durationSec,
    required this.fg,
    required this.track,
  });

  @override
  State<VoiceBubbleContent> createState() => _VoiceBubbleContentState();
}

class _VoiceBubbleContentState extends State<VoiceBubbleContent> {
  bool _playing = false;
  double _progress = 0.0;

  @override
  Widget build(BuildContext context) {
    final secs = widget.durationSec > 0 ? widget.durationSec : 1;
    final mins = (secs ~/ 60).toString().padLeft(1, '0');
    final rem = (secs % 60).toString().padLeft(2, '0');
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          visualDensity: VisualDensity.compact,
          onPressed: () => setState(() => _playing = !_playing),
          icon: Icon(
            _playing ? Icons.pause_circle_filled : Icons.play_circle_filled,
            color: widget.fg,
            size: 30,
          ),
        ),
        SizedBox(
          width: 130,
          child: SliderTheme(
            data: SliderThemeData(
              activeTrackColor: widget.fg,
              inactiveTrackColor: widget.track,
              thumbColor: widget.fg,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
              trackHeight: 2.5,
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
            ),
            child: Slider(
              value: _progress,
              onChanged: (v) => setState(() => _progress = v),
            ),
          ),
        ),
        Text(
          '$mins:$rem',
          style: TextStyle(fontSize: 11.5, color: widget.fg.withValues(alpha: 0.85)),
        ),
      ],
    );
  }
}
