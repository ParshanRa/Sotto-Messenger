import 'dart:convert';
import 'dart:typed_data';
import 'package:material_ui/material_ui.dart';
import '../../crypto/qr_gen.dart';
import '../../data/models.dart';
import '../sotto_theme.dart';

/// Editorial brand mark using the bundled official Sotto logos (`sotto-dark.png` / `sotto-light.png`).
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
  final bool online;

  const SottoAvatar({
    super.key,
    required this.pal,
    required this.name,
    required this.keySeed,
    this.avatarB64 = '',
    this.radius = 23,
    this.isSelf = false,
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
          size: radius * 0.92,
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
            width: radius * 0.5,
            height: radius * 0.5,
            decoration: BoxDecoration(
              color: pal.ok,
              shape: BoxShape.circle,
              border: Border.all(color: pal.side, width: 2),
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
    this.size = 200,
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
          borderRadius: BorderRadius.circular(14),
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
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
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

/// 40px soft Editorial search pill matching Sotto Desktop & Android.
class EditorialSearchPill extends StatelessWidget {
  final SottoPalette pal;
  final TextEditingController controller;
  final String hint;
  final ValueChanged<String> onChanged;
  final bool accentBorder;

  const EditorialSearchPill({
    super.key,
    required this.pal,
    required this.controller,
    required this.hint,
    required this.onChanged,
    this.accentBorder = false,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 40,
      child: TextField(
        controller: controller,
        onChanged: onChanged,
        style: TextStyle(fontSize: 13.5, color: pal.text),
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: TextStyle(fontSize: 13.5, color: pal.muted),
          filled: true,
          fillColor: accentBorder ? pal.surface : pal.card,
          prefixIcon: Icon(Icons.search_rounded, size: 19, color: pal.muted),
          suffixIcon: controller.text.isNotEmpty
              ? IconButton(
                  padding: EdgeInsets.zero,
                  iconSize: 17,
                  onPressed: () {
                    controller.clear();
                    onChanged('');
                  },
                  icon: Icon(Icons.close_rounded, color: pal.muted),
                )
              : null,
          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 0),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(20),
            borderSide: BorderSide(
              color: accentBorder ? pal.accent.withValues(alpha: 0.65) : Colors.transparent,
              width: accentBorder ? 1.4 : 0,
            ),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(20),
            borderSide: BorderSide(
              color: accentBorder ? pal.accent.withValues(alpha: 0.55) : Colors.transparent,
              width: accentBorder ? 1.3 : 0,
            ),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(20),
            borderSide: BorderSide(color: pal.accent, width: 1.5),
          ),
        ),
      ),
    );
  }
}

/// Editorial pill filter chip (`همه`, `خوانده‌نشده`, `علاقه‌مندی‌ها`, `سنجاق‌شده`).
class EditorialFilterChip extends StatelessWidget {
  final SottoPalette pal;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const EditorialFilterChip({
    super.key,
    required this.pal,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? pal.accentSoft : Colors.transparent,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: selected ? pal.accent.withValues(alpha: 0.45) : pal.border,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? pal.accent : pal.muted,
            ),
          ),
        ),
      ),
    );
  }
}

/// Clean Editorial sidebar/page sub-header (`← Title`).
class EditorialSubHeader extends StatelessWidget {
  final SottoPalette pal;
  final String title;
  final VoidCallback? onBack;
  final Widget? trailing;

  const EditorialSubHeader({
    super.key,
    required this.pal,
    required this.title,
    this.onBack,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 60,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: pal.header,
        border: Border(bottom: BorderSide(color: pal.border)),
      ),
      child: Row(
        children: [
          if (onBack != null)
            IconButton(
              onPressed: onBack,
              icon: Icon(Icons.arrow_back_rounded, color: pal.text, size: 21),
            ),
          if (onBack == null) const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: pal.text,
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// Circular accent action row (used in New Chat & Calls views).
class EditorialCircleActionRow extends StatelessWidget {
  final SottoPalette pal;
  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback onTap;

  const EditorialCircleActionRow({
    super.key,
    required this.pal,
    required this.icon,
    required this.title,
    this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: pal.accent,
                shape: BoxShape.circle,
              ),
              child: Icon(icon, color: pal.onAccent, size: 21),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: pal.text,
                    ),
                  ),
                  if (subtitle != null && subtitle!.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: pal.muted),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Clean Settings Hub & Contact Info Drawer row.
class EditorialNavRow extends StatelessWidget {
  final SottoPalette pal;
  final IconData icon;
  final String title;
  final String? subtitle;
  final Color? iconColor;
  final Color? titleColor;
  final Widget? trailing;
  final VoidCallback? onTap;

  const EditorialNavRow({
    super.key,
    required this.pal,
    required this.icon,
    required this.title,
    this.subtitle,
    this.iconColor,
    this.titleColor,
    this.trailing,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: (iconColor ?? pal.muted).withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 19, color: iconColor ?? pal.text),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: titleColor ?? pal.text,
                    ),
                  ),
                  if (subtitle != null && subtitle!.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: pal.muted),
                    ),
                  ],
                ],
              ),
            ),
            if (trailing != null)
              trailing!
            else if (onTap != null)
              Icon(Icons.chevron_right_rounded, size: 18, color: pal.muted),
          ],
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
        color: pal.dangerSoft,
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
              style: TextStyle(
                fontSize: 12.5,
                color: pal.text,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: pal.danger,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              minimumSize: Size.zero,
            ),
            onPressed: onVerify,
            child: Text(actionLabel, style: const TextStyle(fontSize: 12)),
          ),
        ],
      ),
    );
  }
}
