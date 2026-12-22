package ir.sotto.messenger.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.compositionLocalOf

val LocalAppLang = compositionLocalOf { "fa" }

@Composable
fun isEnglish(): Boolean = LocalAppLang.current == "en"

@Composable
fun tr(fa: String, en: String): String = if (LocalAppLang.current == "en") en else fa

fun trLang(lang: String, fa: String, en: String): String = if (lang == "en") en else fa

fun localizedThemeTitle(themeId: String, lang: String): String = when (themeId) {
    "auto", "system" -> trLang(lang, "خودکار (سیستم)", "Auto (System)")
    "light", "sotto_light", "paper" -> trLang(lang, "روشن", "Light")
    "midnight", "telegram_night" -> trLang(lang, "آبی شب", "Midnight")
    "sky", "ocean_glass", "telegram_day" -> trLang(lang, "آسمانی", "Sky")
    else -> trLang(lang, "تیره", "Dark")
}
