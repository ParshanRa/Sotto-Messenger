import 'package:material_ui/material_ui.dart';

/// Editorial Minimalist color palette — exact 1-to-1 match with Sotto
/// Windows Theme.cs, Linux ui.html, and Android SottoTheme.kt.
class SottoPalette {
  final String id;
  final bool isDark;
  final Color bg;
  final Color chatBg;
  final Color rail;
  final Color side;
  final Color header;
  final Color headerText;
  final Color headerSub;
  final Color surface;
  final Color card;
  final Color activeRow;
  final Color rowHover;
  final Color inputBg;
  final Color border;
  final Color text;
  final Color muted;
  final Color bubbleIn;
  final Color bubbleOut;
  final Color bubbleOutText;
  final Color datePillBg;
  final Color accent;
  final Color onAccent;
  final Color accentSoft;
  final Color ok;
  final Color okSoft;
  final Color danger;
  final Color dangerSoft;
  final List<Color> avatarTones;

  const SottoPalette({
    required this.id,
    required this.isDark,
    required this.bg,
    required this.chatBg,
    required this.rail,
    required this.side,
    required this.header,
    required this.headerText,
    required this.headerSub,
    required this.surface,
    required this.card,
    required this.activeRow,
    required this.rowHover,
    required this.inputBg,
    required this.border,
    required this.text,
    required this.muted,
    required this.bubbleIn,
    required this.bubbleOut,
    required this.bubbleOutText,
    required this.datePillBg,
    required this.accent,
    required this.onAccent,
    required this.accentSoft,
    required this.ok,
    required this.okSoft,
    required this.danger,
    required this.dangerSoft,
    required this.avatarTones,
  });

  Color avatarColor(String key, {bool isSelf = false}) {
    if (isSelf) return accent;
    if (avatarTones.isEmpty) return const Color(0xFFE9E3D6);
    var h = 0;
    for (final code in key.codeUnits) {
      h = (h * 31 + code) & 0x7FFFFFFF;
    }
    return avatarTones[h % avatarTones.length];
  }
}

class SottoThemes {
  static const List<String> allThemeIds = [
    'auto',
    'light',
    'dark',
    'midnight',
    'sky',
  ];

  static const List<String> accentHexes = [
    '#1F4D3A', // Bottle Green (default)
    '#2E5A74', // Slate Blue
    '#6B4A2F', // Warm Espresso
    '#5A3A4A', // Plum Ink
    '#171512', // Pure Ink
  ];

  static Color _parseHex(String hex, Color fallback) {
    final clean = hex.trim().replaceFirst('#', '');
    if (clean.length != 6) return fallback;
    final val = int.tryParse('FF$clean', radix: 16);
    return val != null ? Color(val) : fallback;
  }

  static Color _resolveAccent(String accentHex, Color fallback, bool isDark) {
    final up = accentHex.trim().toUpperCase();
    if (!accentHexes.any((e) => e.toUpperCase() == up)) return fallback;
    if (!isDark) return _parseHex(up, fallback);
    return switch (up) {
      '#1F4D3A' => const Color(0xFF8FB8A6),
      '#2E5A74' => const Color(0xFF9DB8D2),
      '#6B4A2F' => const Color(0xFFC9A688),
      '#5A3A4A' => const Color(0xFFC4A1B3),
      '#171512' => const Color(0xFFE2DDD3),
      _ => fallback,
    };
  }

  static Color _onColor(Color bg, Color darkInk, Color lightInk) =>
      bg.computeLuminance() > 0.45 ? darkInk : lightInk;

  static SottoPalette get(
    String id, {
    String accentHex = '#1F4D3A',
    bool isSystemDark = false,
  }) {
    final resolved = (id == 'auto' || id == 'system')
        ? (isSystemDark ? 'dark' : 'light')
        : id;

    switch (resolved) {
      case 'dark':
      case 'sotto_dark':
      case 'obsidian':
        final acc = _resolveAccent(accentHex, const Color(0xFF8FB8A6), true);
        return SottoPalette(
          id: 'dark',
          isDark: true,
          bg: const Color(0xFF131210),
          chatBg: const Color(0xFF131210),
          rail: const Color(0xFF11100E),
          side: const Color(0xFF171613),
          header: const Color(0xFF171613),
          headerText: const Color(0xFFF0ECE2),
          headerSub: const Color(0xFF9C968A),
          surface: const Color(0xFF1B1A17),
          card: const Color(0xFF1F1D19),
          activeRow: const Color(0xFF25231E),
          rowHover: const Color(0xFF201F1C),
          inputBg: const Color(0xFF1F1D19),
          border: const Color(0xFF2A2722),
          text: const Color(0xFFF0ECE2),
          muted: const Color(0xFF9C968A),
          bubbleIn: const Color(0xFF1F1D19),
          bubbleOut: const Color(0xFFF0ECE2),
          bubbleOutText: const Color(0xFF131210),
          datePillBg: const Color(0xFF1F1D19),
          accent: acc,
          onAccent: _onColor(acc, const Color(0xFF131210), const Color(0xFFFAF9F6)),
          accentSoft: acc.withValues(alpha: 0.16),
          ok: const Color(0xFF65B88B),
          okSoft: const Color(0xFF65B88B).withValues(alpha: 0.16),
          danger: const Color(0xFFD08A80),
          dangerSoft: const Color(0xFFD08A80).withValues(alpha: 0.16),
          avatarTones: const [
            Color(0xFF33302A),
            Color(0xFF2C332C),
            Color(0xFF342E2A),
            Color(0xFF2B2F36),
          ],
        );

      case 'midnight':
      case 'telegram_night':
        final acc = _resolveAccent(accentHex, const Color(0xFF9DB8D2), true);
        return SottoPalette(
          id: 'midnight',
          isDark: true,
          bg: const Color(0xFF10141B),
          chatBg: const Color(0xFF10141B),
          rail: const Color(0xFF0D1117),
          side: const Color(0xFF121822),
          header: const Color(0xFF121822),
          headerText: const Color(0xFFE8ECF2),
          headerSub: const Color(0xFF8E99A8),
          surface: const Color(0xFF161C26),
          card: const Color(0xFF1B2331),
          activeRow: const Color(0xFF202A3A),
          rowHover: const Color(0xFF1A222F),
          inputBg: const Color(0xFF18202D),
          border: const Color(0xFF242E3D),
          text: const Color(0xFFE8ECF2),
          muted: const Color(0xFF8E99A8),
          bubbleIn: const Color(0xFF18202D),
          bubbleOut: const Color(0xFFE8ECF2),
          bubbleOutText: const Color(0xFF141A24),
          datePillBg: const Color(0xFF18202D),
          accent: acc,
          onAccent: _onColor(acc, const Color(0xFF10141B), const Color(0xFFFAF9F6)),
          accentSoft: acc.withValues(alpha: 0.16),
          ok: const Color(0xFF65B88B),
          okSoft: const Color(0xFF65B88B).withValues(alpha: 0.16),
          danger: const Color(0xFFD08A80),
          dangerSoft: const Color(0xFFD08A80).withValues(alpha: 0.16),
          avatarTones: const [
            Color(0xFF26303F),
            Color(0xFF24352E),
            Color(0xFF352C2A),
            Color(0xFF2B3448),
          ],
        );

      case 'sky':
      case 'telegram_day':
        final acc = _resolveAccent(accentHex, const Color(0xFF2E5A74), false);
        return SottoPalette(
          id: 'sky',
          isDark: false,
          bg: const Color(0xFFF4F7F8),
          chatBg: const Color(0xFFF4F7F8),
          rail: const Color(0xFFEAF0F3),
          side: const Color(0xFFFFFFFF),
          header: const Color(0xFFFFFFFF),
          headerText: const Color(0xFF16202A),
          headerSub: const Color(0xFF6E7E8C),
          surface: const Color(0xFFFFFFFF),
          card: const Color(0xFFE9EFF2),
          activeRow: const Color(0xFFE4ECEF),
          rowHover: const Color(0xFFEDF2F4),
          inputBg: const Color(0xFFFFFFFF),
          border: const Color(0xFFDCE5EA),
          text: const Color(0xFF16202A),
          muted: const Color(0xFF6E7E8C),
          bubbleIn: const Color(0xFFFFFFFF),
          bubbleOut: const Color(0xFF16202A),
          bubbleOutText: const Color(0xFFF4F7F8),
          datePillBg: const Color(0xFFE9EFF2),
          accent: acc,
          onAccent: _onColor(acc, const Color(0xFF16202A), const Color(0xFFF4F7F8)),
          accentSoft: acc.withValues(alpha: 0.12),
          ok: const Color(0xFF2A7B50),
          okSoft: const Color(0xFF2A7B50).withValues(alpha: 0.12),
          danger: const Color(0xFF9C3B32),
          dangerSoft: const Color(0xFF9C3B32).withValues(alpha: 0.12),
          avatarTones: const [
            Color(0xFFE3E9EC),
            Color(0xFFDEE8E2),
            Color(0xFFEAE2DA),
            Color(0xFFDCE4EE),
          ],
        );

      default:
        final acc = _resolveAccent(accentHex, const Color(0xFF1F4D3A), false);
        return SottoPalette(
          id: 'light',
          isDark: false,
          bg: const Color(0xFFFAF9F6),
          chatBg: const Color(0xFFFAF9F6),
          rail: const Color(0xFFF3F1EC),
          side: const Color(0xFFFFFFFF),
          header: const Color(0xFFFFFFFF),
          headerText: const Color(0xFF171512),
          headerSub: const Color(0xFF777269),
          surface: const Color(0xFFFFFFFF),
          card: const Color(0xFFF3F1EC),
          activeRow: const Color(0xFFEFECE5),
          rowHover: const Color(0xFFF5F3EE),
          inputBg: const Color(0xFFFFFFFF),
          border: const Color(0xFFE7E4DC),
          text: const Color(0xFF171512),
          muted: const Color(0xFF777269),
          bubbleIn: const Color(0xFFFFFFFF),
          bubbleOut: const Color(0xFF171512),
          bubbleOutText: const Color(0xFFFAF9F6),
          datePillBg: const Color(0xFFF1EEE7),
          accent: acc,
          onAccent: _onColor(acc, const Color(0xFF171512), const Color(0xFFFAF9F6)),
          accentSoft: acc.withValues(alpha: 0.12),
          ok: const Color(0xFF2A7B50),
          okSoft: const Color(0xFF2A7B50).withValues(alpha: 0.12),
          danger: const Color(0xFF9C3B32),
          dangerSoft: const Color(0xFF9C3B32).withValues(alpha: 0.12),
          avatarTones: const [
            Color(0xFFE9E3D6),
            Color(0xFFDEE4DC),
            Color(0xFFE7DDD6),
            Color(0xFFDCE0E6),
          ],
        );
    }
  }

  static ThemeData buildThemeData(SottoPalette pal) {
    final base = pal.isDark ? ThemeData.dark() : ThemeData.light();
    return base.copyWith(
      scaffoldBackgroundColor: pal.bg,
      colorScheme: ColorScheme(
        brightness: pal.isDark ? Brightness.dark : Brightness.light,
        primary: pal.accent,
        onPrimary: pal.onAccent,
        secondary: pal.accent,
        onSecondary: pal.onAccent,
        error: pal.danger,
        onError: Colors.white,
        surface: pal.surface,
        onSurface: pal.text,
      ),
      textTheme: base.textTheme.apply(
        fontFamily: 'Vazirmatn',
        bodyColor: pal.text,
        displayColor: pal.text,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: pal.header,
        foregroundColor: pal.headerText,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          fontFamily: 'Vazirmatn',
          fontSize: 17,
          fontWeight: FontWeight.w700,
          color: pal.headerText,
        ),
      ),
      dividerTheme: DividerThemeData(color: pal.border, thickness: 1, space: 1),
      cardTheme: CardThemeData(
        color: pal.surface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: pal.border),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: pal.card,
        hintStyle: TextStyle(color: pal.muted, fontFamily: 'Vazirmatn', fontSize: 13.5),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: pal.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: pal.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: pal.accent, width: 1.4),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: pal.bubbleOut,
        contentTextStyle: TextStyle(
          fontFamily: 'Vazirmatn',
          color: pal.bubbleOutText,
        ),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }
}
