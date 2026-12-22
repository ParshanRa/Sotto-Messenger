import '../data/models.dart';

/// Bilingual English (LTR) & Persian (RTL) helper mirroring Sotto Android L10n.kt.
class L10n {
  static String tr(String lang, String fa, String en) => lang == 'fa' ? fa : en;

  static String themeTitle(String themeId, String lang) => switch (themeId) {
        'auto' || 'system' => tr(lang, 'خودکار (سیستم)', 'Auto (System)'),
        'light' || 'sotto_light' || 'paper' => tr(lang, 'روشن', 'Light'),
        'midnight' || 'telegram_night' => tr(lang, 'آبی شب', 'Midnight'),
        'sky' || 'telegram_day' => tr(lang, 'آسمانی', 'Sky'),
        _ => tr(lang, 'تیره', 'Dark'),
      };

  /// Localized display name for contacts (ensures zero Persian in English mode).
  static String contactName(ContactRecord c, String lang, {String? myName}) {
    if (c.isSelf) {
      if (lang == 'fa') {
        return myName != null && myName.trim().isNotEmpty
            ? '${myName.trim()} (شما)'
            : 'پیام‌های من';
      }
      return 'Saved Notes';
    }
    final raw = c.name.trim();
    if (raw.isEmpty) {
      final shortId = c.id.length >= 6 ? c.id.substring(0, 6) : c.id;
      return tr(lang, 'مخاطب $shortId', 'Contact $shortId');
    }
    if (lang == 'en' && raw.startsWith('مخاطب ')) {
      return 'Contact ${raw.substring('مخاطب '.length)}';
    }
    if (lang == 'fa' && raw.startsWith('Contact ')) {
      return 'مخاطب ${raw.substring('Contact '.length)}';
    }
    return raw;
  }

  static String formatTime(int unixSec) {
    if (unixSec <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(unixSec * 1000).toLocal();
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  static String formatDateLabel(int unixSec, String lang) {
    if (unixSec <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(unixSec * 1000).toLocal();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(dt.year, dt.month, dt.day);
    final diff = today.difference(day).inDays;
    if (diff == 0) return tr(lang, 'امروز', 'Today');
    if (diff == 1) return tr(lang, 'دیروز', 'Yesterday');
    return '${dt.year}/${dt.month.toString().padLeft(2, '0')}/${dt.day.toString().padLeft(2, '0')}';
  }

  static String formatLastSeen(int unixSec, String lang) {
    if (unixSec <= 0) return tr(lang, 'آفلاین', 'Offline');
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final diff = now - unixSec;
    if (diff < 60) return tr(lang, 'لحظاتی پیش', 'Last seen just now');
    if (diff < 3600) {
      final mins = diff ~/ 60;
      return tr(lang, 'آخرین بازدید $mins دقیقه پیش', 'Last seen ${mins}m ago');
    }
    if (diff < 86400) {
      return tr(
        lang,
        'آخرین بازدید ${formatTime(unixSec)}',
        'Last seen at ${formatTime(unixSec)}',
      );
    }
    return tr(
      lang,
      'آخرین بازدید ${formatDateLabel(unixSec, lang)}',
      'Last seen ${formatDateLabel(unixSec, lang)}',
    );
  }
}
