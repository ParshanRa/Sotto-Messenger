package ir.sotto.messenger.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Typography
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import ir.sotto.messenger.R

val VazirmatnFamily = FontFamily(
    Font(R.font.vazirmatn_regular, FontWeight.Normal),
    Font(R.font.vazirmatn_medium, FontWeight.Medium),
    Font(R.font.vazirmatn_bold, FontWeight.Bold)
)

val ObsidianTypography = Typography(
    displaySmall = TextStyle(fontFamily = VazirmatnFamily, fontWeight = FontWeight.Bold),
    headlineSmall = TextStyle(fontFamily = VazirmatnFamily, fontWeight = FontWeight.Bold),
    titleLarge = TextStyle(fontFamily = VazirmatnFamily, fontWeight = FontWeight.Bold),
    titleMedium = TextStyle(fontFamily = VazirmatnFamily, fontWeight = FontWeight.Medium),
    bodyLarge = TextStyle(fontFamily = VazirmatnFamily, fontWeight = FontWeight.Normal),
    bodyMedium = TextStyle(fontFamily = VazirmatnFamily, fontWeight = FontWeight.Normal),
    bodySmall = TextStyle(fontFamily = VazirmatnFamily, fontWeight = FontWeight.Normal),
    labelLarge = TextStyle(fontFamily = VazirmatnFamily, fontWeight = FontWeight.Medium),
    labelMedium = TextStyle(fontFamily = VazirmatnFamily, fontWeight = FontWeight.Medium),
    labelSmall = TextStyle(fontFamily = VazirmatnFamily, fontWeight = FontWeight.Normal)
)

/** Editorial Minimalist color palette (Ivory Paper & Ink + single restrained accent). */
data class SottoPalette(
    val id: String,
    val title: String,
    val isDark: Boolean,
    val bg: Color,             // Paper canvas (#FAF9F6 / #131210)
    val chatBg: Color,         // Flat chat paper (#FAF9F6 / #131210)
    val header: Color,         // Top bar (#FFFFFF / #171613)
    val headerText: Color,     // Primary ink (#171512 / #F0ECE2)
    val headerSub: Color,      // Muted ink (#7C766B / #9B9588)
    val surface: Color,        // Surface (#FFFFFF / #1B1A17)
    val card: Color,           // Search / chip fill (#F1EEE7 / #22211D)
    val rowHover: Color,       // Hover highlight (#F4F1EA / #201F1C)
    val inputBg: Color,        // Composer surface (#FFFFFF / #1B1A17)
    val border: Color,         // Hairline divider (#E5E0D5 / #2C2A25)
    val chipBorder: Color,     // Filter chip hairline
    val text: Color,           // Primary ink
    val muted: Color,          // Secondary ink
    val bubbleIn: Color,       // Incoming bubble (#FFFFFF / #1E1D1A)
    val bubbleOut: Color,      // Outgoing bubble (#171512 / #F0ECE2)
    val bubbleOutText: Color,  // Outgoing bubble ink (#FAF9F6 / #171512)
    val datePillBg: Color,     // Date label bg
    val accent: Color,         // Restrained accent (#1F4D3A / #8FB8A6)
    val onAccent: Color,       // Ink on accent (#FAF9F6 / #131210)
    val accentEmph: Color,
    val accentSoft: Color,
    val blueTick: Color,
    val ok: Color,
    val okSoft: Color,
    val danger: Color,         // Muted crimson (#9C3B32 / #D08A80)
    val dangerEmph: Color,
    val avatarTones: List<Color>
)

@Composable
fun SottoWallpaper(pal: SottoPalette, modifier: Modifier = Modifier) {
    // Editorial flat paper canvas — zero doodles, zero gradients
    Box(modifier = modifier.fillMaxSize().background(pal.chatBg))
}

object SottoThemes {
    val accentHexes = listOf("#1F4D3A", "#2E5A74", "#6B4A2F", "#5A3A4A", "#171512")

    private fun parseHex(hex: String, fallback: Color): Color {
        return try {
            val clean = hex.trim().removePrefix("#")
            if (clean.length == 6) Color(("FF$clean").toLong(16)) else fallback
        } catch (_: Exception) {
            fallback
        }
    }

    private fun luminance(c: Color): Float = 0.299f * c.red + 0.587f * c.green + 0.114f * c.blue

    private fun resolveAccent(accentHex: String, defaultAccent: Color, isDark: Boolean): Color {
        val up = accentHex.trim().uppercase()
        if (accentHexes.none { it.uppercase() == up }) return defaultAccent
        if (!isDark) return parseHex(up, defaultAccent)
        return when (up) {
            "#1F4D3A" -> Color(0xFF8FB8A6)
            "#2E5A74" -> Color(0xFF9DB8D2)
            "#6B4A2F" -> Color(0xFFC9A688)
            "#5A3A4A" -> Color(0xFFC4A1B3)
            "#171512" -> Color(0xFFE2DDD3)
            else -> defaultAccent
        }
    }

    fun avatarColor(pal: SottoPalette, key: String, isSelf: Boolean): Color {
        if (isSelf) return pal.accent
        val tones = pal.avatarTones
        if (tones.isEmpty()) return Color(0xFFE9E3D6)
        var h = 0
        for (ch in key) h = (h * 31 + ch.code) and 0x7FFFFFFF
        return tones[h % tones.size]
    }

    fun avatarColor(key: String, isSelf: Boolean): Color {
        if (isSelf) return Color(0xFF1F4D3A)
        val tones = listOf(Color(0xFFE9E3D6), Color(0xFFDEE4DC), Color(0xFFE7DDD6), Color(0xFFDCE0E6))
        var h = 0
        for (ch in key) h = (h * 31 + ch.code) and 0x7FFFFFFF
        return tones[h % tones.size]
    }

    fun avatarBrush(pal: SottoPalette, key: String, isSelf: Boolean): Brush {
        return SolidColor(avatarColor(pal, key, isSelf))
    }

    fun avatarBrush(key: String, isSelf: Boolean, accent: Color): Brush {
        return SolidColor(if (isSelf) accent else avatarColor(key, false))
    }

    val allThemeIds = listOf("auto", "light", "dark", "midnight", "sky")

    val allThemes: List<SottoPalette> by lazy {
        listOf(
            get("light"),
            get("dark"),
            get("midnight"),
            get("sky")
        )
    }

    fun get(id: String, accentHex: String = "#1F4D3A", isSystemDark: Boolean = false): SottoPalette {
        val resolvedId = if (id == "auto" || id == "system") {
            if (isSystemDark) "dark" else "light"
        } else id
        return when (resolvedId) {
            "dark", "sotto_dark", "obsidian", "amoled", "midnight_emerald" -> {
                val acc = resolveAccent(accentHex, Color(0xFF8FB8A6), true)
                val onAcc = if (luminance(acc) > 0.5f) Color(0xFF131210) else Color(0xFFFAF9F6)
                SottoPalette(
                    id = "dark",
                    title = "تیره",
                    isDark = true,
                    bg = Color(0xFF131210),
                    chatBg = Color(0xFF131210),
                    header = Color(0xFF171613),
                    headerText = Color(0xFFF0ECE2),
                    headerSub = Color(0xFF9B9588),
                    surface = Color(0xFF1B1A17),
                    card = Color(0xFF22211D),
                    rowHover = Color(0xFF201F1C),
                    inputBg = Color(0xFF1B1A17),
                    border = Color(0xFF2C2A25),
                    chipBorder = Color(0xFF2C2A25),
                    text = Color(0xFFF0ECE2),
                    muted = Color(0xFF9B9588),
                    bubbleIn = Color(0xFF1E1D1A),
                    bubbleOut = Color(0xFFF0ECE2),
                    bubbleOutText = Color(0xFF171512),
                    datePillBg = Color(0xFF131210),
                    accent = acc,
                    onAccent = onAcc,
                    accentEmph = acc,
                    accentSoft = acc.copy(alpha = 0.16f),
                    blueTick = acc,
                    ok = acc,
                    okSoft = acc.copy(alpha = 0.16f),
                    danger = Color(0xFFD08A80),
                    dangerEmph = Color(0xFFD08A80),
                    avatarTones = listOf(Color(0xFF33302A), Color(0xFF2C332C), Color(0xFF342E2A), Color(0xFF2B2F36))
                )
            }
            "midnight", "telegram_night" -> {
                val acc = resolveAccent(accentHex, Color(0xFF9DB8D2), true)
                val onAcc = if (luminance(acc) > 0.5f) Color(0xFF10141B) else Color(0xFFFAF9F6)
                SottoPalette(
                    id = "midnight",
                    title = "آبی شب",
                    isDark = true,
                    bg = Color(0xFF10141B),
                    chatBg = Color(0xFF10141B),
                    header = Color(0xFF121822),
                    headerText = Color(0xFFE8ECF2),
                    headerSub = Color(0xFF8E99A8),
                    surface = Color(0xFF161C26),
                    card = Color(0xFF1B2331),
                    rowHover = Color(0xFF1A222F),
                    inputBg = Color(0xFF161C26),
                    border = Color(0xFF242E3D),
                    chipBorder = Color(0xFF242E3D),
                    text = Color(0xFFE8ECF2),
                    muted = Color(0xFF8E99A8),
                    bubbleIn = Color(0xFF18202D),
                    bubbleOut = Color(0xFFE8ECF2),
                    bubbleOutText = Color(0xFF141A24),
                    datePillBg = Color(0xFF10141B),
                    accent = acc,
                    onAccent = onAcc,
                    accentEmph = acc,
                    accentSoft = acc.copy(alpha = 0.16f),
                    blueTick = acc,
                    ok = acc,
                    okSoft = acc.copy(alpha = 0.16f),
                    danger = Color(0xFFD08A80),
                    dangerEmph = Color(0xFFD08A80),
                    avatarTones = listOf(Color(0xFF26303F), Color(0xFF24352E), Color(0xFF352C2A), Color(0xFF2B3448))
                )
            }
            "sky", "telegram_day" -> {
                val acc = resolveAccent(accentHex, Color(0xFF2E5A74), false)
                val onAcc = if (luminance(acc) > 0.55f) Color(0xFF16202A) else Color(0xFFF4F7F8)
                SottoPalette(
                    id = "sky",
                    title = "آسمانی",
                    isDark = false,
                    bg = Color(0xFFF4F7F8),
                    chatBg = Color(0xFFF4F7F8),
                    header = Color(0xFFFFFFFF),
                    headerText = Color(0xFF16202A),
                    headerSub = Color(0xFF6E7E8C),
                    surface = Color(0xFFFFFFFF),
                    card = Color(0xFFE9EFF2),
                    rowHover = Color(0xFFEDF2F4),
                    inputBg = Color(0xFFFFFFFF),
                    border = Color(0xFFDCE5EA),
                    chipBorder = Color(0xFFDCE5EA),
                    text = Color(0xFF16202A),
                    muted = Color(0xFF6E7E8C),
                    bubbleIn = Color(0xFFFFFFFF),
                    bubbleOut = Color(0xFF16202A),
                    bubbleOutText = Color(0xFFF4F7F8),
                    datePillBg = Color(0xFFF4F7F8),
                    accent = acc,
                    onAccent = onAcc,
                    accentEmph = acc,
                    accentSoft = acc.copy(alpha = 0.12f),
                    blueTick = acc,
                    ok = acc,
                    okSoft = acc.copy(alpha = 0.12f),
                    danger = Color(0xFF9C3B32),
                    dangerEmph = Color(0xFF9C3B32),
                    avatarTones = listOf(Color(0xFFE3E9EC), Color(0xFFDEE8E2), Color(0xFFEAE2DA), Color(0xFFDCE4EE))
                )
            }
            else -> {
                // Default Editorial Light: Ivory Paper #FAF9F6 + Ink #171512 + Bottle Green #1F4D3A
                val acc = resolveAccent(accentHex, Color(0xFF1F4D3A), false)
                val onAcc = if (luminance(acc) > 0.55f) Color(0xFF171512) else Color(0xFFFAF9F6)
                SottoPalette(
                    id = "light",
                    title = "روشن",
                    isDark = false,
                    bg = Color(0xFFFAF9F6),
                    chatBg = Color(0xFFFAF9F6),
                    header = Color(0xFFFFFFFF),
                    headerText = Color(0xFF171512),
                    headerSub = Color(0xFF7C766B),
                    surface = Color(0xFFFFFFFF),
                    card = Color(0xFFF1EEE7),
                    rowHover = Color(0xFFF4F1EA),
                    inputBg = Color(0xFFFFFFFF),
                    border = Color(0xFFE5E0D5),
                    chipBorder = Color(0xFFE5E0D5),
                    text = Color(0xFF171512),
                    muted = Color(0xFF7C766B),
                    bubbleIn = Color(0xFFFFFFFF),
                    bubbleOut = Color(0xFF171512),
                    bubbleOutText = Color(0xFFFAF9F6),
                    datePillBg = Color(0xFFFAF9F6),
                    accent = acc,
                    onAccent = onAcc,
                    accentEmph = acc,
                    accentSoft = acc.copy(alpha = 0.12f),
                    blueTick = acc,
                    ok = acc,
                    okSoft = acc.copy(alpha = 0.12f),
                    danger = Color(0xFF9C3B32),
                    dangerEmph = Color(0xFF9C3B32),
                    avatarTones = listOf(Color(0xFFE9E3D6), Color(0xFFDEE4DC), Color(0xFFE7DDD6), Color(0xFFDCE0E6))
                )
            }
        }
    }
}
