package ir.sotto.messenger.ui

import android.Manifest
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.Base64
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.Chat
import androidx.compose.material.icons.automirrored.filled.Forward
import androidx.compose.material.icons.automirrored.filled.HelpOutline
import androidx.compose.material.icons.automirrored.filled.Reply
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.automirrored.filled.VolumeUp
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import ir.sotto.messenger.audio.AcousticChime
import ir.sotto.messenger.audio.AndroidAudio
import ir.sotto.messenger.crypto.SottoId
import ir.sotto.messenger.crypto.Pc3Engine
import ir.sotto.messenger.crypto.QrGen
import ir.sotto.messenger.data.ContactRecord
import ir.sotto.messenger.data.LocalStore
import ir.sotto.messenger.data.MessageRecord
import ir.sotto.messenger.net.OfflineBluetoothMesh
import ir.sotto.messenger.net.PeerNode
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.io.ByteArrayOutputStream
import java.io.File
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import java.util.UUID
import kotlin.math.abs
import kotlin.math.roundToInt

data class CallUiState(
    val active: Boolean = false,
    val incoming: Boolean = false,
    val connected: Boolean = false,
    val peerId: String = "",
    val peerName: String = "",
    val callId: String = "",
    val startedAt: Long = 0L
)

private sealed class WaScreen {
    data object Home : WaScreen()
    data object SelectContact : WaScreen()
    data object ArchivedChats : WaScreen()
    data class Chat(val peerId: String) : WaScreen()
    data class ContactProfile(val peerId: String) : WaScreen()
    data object MyProfile : WaScreen()
    data object StarredMessages : WaScreen()
    data object SettingsPrivacy : WaScreen()
    data object SettingsAppearance : WaScreen()
    data object SettingsNetwork : WaScreen()
    data object SettingsAbout : WaScreen()
}

/* ==================== BUBBLY SPRING ("حالت حبابی") ANIMATION PRIMITIVES ==================== */

private fun Modifier.bouncyClick(
    enabled: Boolean = true,
    pressedScale: Float = 0.94f,
    onClick: () -> Unit
): Modifier = composed {
    val interactionSource = remember { MutableInteractionSource() }
    val isPressed by interactionSource.collectIsPressedAsState()
    val scale by animateFloatAsState(
        targetValue = if (isPressed && enabled) pressedScale else 1f,
        animationSpec = spring(dampingRatio = Spring.DampingRatioMediumBouncy, stiffness = Spring.StiffnessMedium),
        label = "bouncy-press"
    )
    this
        .graphicsLayer { scaleX = scale; scaleY = scale }
        .clickable(interactionSource = interactionSource, indication = null, enabled = enabled, onClick = onClick)
}

@Composable
private fun BubblyPopoverBox(
    origin: TransformOrigin = TransformOrigin(0.5f, 0f),
    initialOffsetY: Float = -18f,
    modifier: Modifier = Modifier,
    content: @Composable () -> Unit
) {
    val scale = remember { Animatable(0.76f) }
    val alpha = remember { Animatable(0f) }
    val offsetY = remember { Animatable(initialOffsetY) }
    LaunchedEffect(Unit) {
        launch { alpha.animateTo(1f, tween(140, easing = FastOutSlowInEasing)) }
        launch { scale.animateTo(1f, spring(dampingRatio = 0.58f, stiffness = 430f)) }
        launch { offsetY.animateTo(0f, spring(dampingRatio = 0.64f, stiffness = 420f)) }
    }
    Box(
        modifier = modifier.graphicsLayer {
            transformOrigin = origin
            scaleX = scale.value
            scaleY = scale.value
            this.alpha = alpha.value
            translationY = offsetY.value
        }
    ) {
        content()
    }
}

@Composable
private fun StaggeredEmojiItem(
    emoji: String,
    index: Int,
    picked: Boolean,
    pal: SottoPalette,
    onClick: () -> Unit
) {
    val scale = remember { Animatable(0.18f) }
    val alpha = remember { Animatable(0f) }
    LaunchedEffect(Unit) {
        delay(index * 24L)
        launch { alpha.animateTo(1f, tween(110)) }
        launch { scale.animateTo(1f, spring(dampingRatio = 0.48f, stiffness = 470f)) }
    }
    Box(
        modifier = Modifier
            .size(38.dp)
            .graphicsLayer {
                scaleX = scale.value
                scaleY = scale.value
                this.alpha = alpha.value
            }
            .clip(CircleShape)
            .background(if (picked) pal.accentSoft else Color.Transparent)
            .bouncyClick(pressedScale = 0.84f, onClick = onClick),
        contentAlignment = Alignment.Center
    ) {
        Text(emoji, fontSize = 22.sp)
    }
}

@Composable
private fun BubblyMessageEntrance(
    fromMe: Boolean,
    animate: Boolean,
    content: @Composable () -> Unit
) {
    val scale = remember { Animatable(if (animate) 0.84f else 1f) }
    val alpha = remember { Animatable(if (animate) 0.15f else 1f) }
    LaunchedEffect(animate) {
        if (animate) {
            launch { alpha.animateTo(1f, tween(150)) }
            launch { scale.animateTo(1f, spring(dampingRatio = 0.62f, stiffness = 450f)) }
        }
    }
    Box(
        modifier = Modifier.graphicsLayer {
            // RTL layout: fromMe aligns right (Start -> X=1f in visual RTL), incoming aligns left (X=0f)
            transformOrigin = TransformOrigin(if (fromMe) 1f else 0f, 0.15f)
            scaleX = scale.value
            scaleY = scale.value
            this.alpha = alpha.value
        }
    ) {
        content()
    }
}

/* ==================== GENERAL HELPERS ==================== */

private val SAFE_ANDROID_OPEN_EXTS = setOf(
    "jpg", "jpeg", "png", "gif", "webp", "bmp",
    "pdf", "txt", "csv", "json", "md",
    "mp3", "wav", "m4a", "ogg", "mp4", "mkv", "webm",
    "zip", "doc", "docx", "xls", "xlsx", "ppt", "pptx"
)

private fun isAllowedAndroidFileExt(fileName: String): Boolean {
    val clean = fileName.removeSuffix(".senc").lowercase()
    val dot = clean.lastIndexOf('.')
    if (dot < 0 || dot == clean.length - 1) return false
    return SAFE_ANDROID_OPEN_EXTS.contains(clean.substring(dot + 1))
}

private fun decodeStoredBitmap(store: LocalStore, path: String): Bitmap? {
    return try {
        val raw = store.readMediaBytes(path) ?: return null
        BitmapFactory.decodeByteArray(raw, 0, raw.size)
    } catch (_: Exception) { null }
}

private fun decodeAvatarBitmap(b64: String?): Bitmap? {
    if (b64.isNullOrBlank()) return null
    return try {
        val bytes = Base64.decode(b64, Base64.DEFAULT)
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
    } catch (_: Exception) { null }
}

private fun compressAvatarToB64(raw: ByteArray): String? {
    return try {
        val bmp = BitmapFactory.decodeByteArray(raw, 0, raw.size) ?: return null
        val size = minOf(bmp.width, bmp.height).coerceAtLeast(1)
        val x = (bmp.width - size) / 2
        val y = (bmp.height - size) / 2
        val square = Bitmap.createBitmap(bmp, x, y, size, size)
        val scaled = Bitmap.createScaledBitmap(square, 160, 160, true)
        val baos = ByteArrayOutputStream()
        scaled.compress(Bitmap.CompressFormat.JPEG, 76, baos)
        Base64.encodeToString(baos.toByteArray(), Base64.NO_WRAP)
    } catch (_: Exception) { null }
}

private fun formatTimeHm(tsSec: Long): String {
    if (tsSec <= 0L) return ""
    return SimpleDateFormat("HH:mm", Locale.getDefault()).format(Date(tsSec * 1000L))
}

private fun formatChatListTime(tsSec: Long, lang: String = "fa"): String {
    if (tsSec <= 0L) return ""
    val msgCal = Calendar.getInstance().apply { timeInMillis = tsSec * 1000L }
    val today = Calendar.getInstance()
    val yest = Calendar.getInstance().apply { add(Calendar.DAY_OF_YEAR, -1) }
    return when {
        msgCal.get(Calendar.YEAR) == today.get(Calendar.YEAR) && msgCal.get(Calendar.DAY_OF_YEAR) == today.get(Calendar.DAY_OF_YEAR) ->
            SimpleDateFormat("HH:mm", Locale.getDefault()).format(Date(tsSec * 1000L))
        msgCal.get(Calendar.YEAR) == yest.get(Calendar.YEAR) && msgCal.get(Calendar.DAY_OF_YEAR) == yest.get(Calendar.DAY_OF_YEAR) ->
            trLang(lang, "دیروز", "Yesterday")
        else -> SimpleDateFormat("MM/dd", Locale.getDefault()).format(Date(tsSec * 1000L))
    }
}

private fun formatDateLabel(tsSec: Long, lang: String = "fa"): String {
    if (tsSec <= 0L) return trLang(lang, "امروز", "Today")
    val msgCal = Calendar.getInstance().apply { timeInMillis = tsSec * 1000L }
    val today = Calendar.getInstance()
    val yest = Calendar.getInstance().apply { add(Calendar.DAY_OF_YEAR, -1) }
    return when {
        msgCal.get(Calendar.YEAR) == today.get(Calendar.YEAR) && msgCal.get(Calendar.DAY_OF_YEAR) == today.get(Calendar.DAY_OF_YEAR) ->
            trLang(lang, "امروز", "Today")
        msgCal.get(Calendar.YEAR) == yest.get(Calendar.YEAR) && msgCal.get(Calendar.DAY_OF_YEAR) == yest.get(Calendar.DAY_OF_YEAR) ->
            trLang(lang, "دیروز", "Yesterday")
        else -> SimpleDateFormat("yyyy/MM/dd", Locale.getDefault()).format(Date(tsSec * 1000L))
    }
}

private fun formatLastSeen(tsSec: Long, lang: String = "fa"): String {
    if (tsSec <= 0L) return trLang(lang, "آخرین بازدید اخیراً", "Last seen recently")
    val nowSec = System.currentTimeMillis() / 1000L
    val diff = (nowSec - tsSec).coerceAtLeast(0L)
    if (diff < 60L) return trLang(lang, "آخرین بازدید همین الان", "Last seen just now")
    if (diff < 3600L) {
        val mins = diff / 60L
        return trLang(lang, "آخرین بازدید $mins دقیقه پیش", "Last seen $mins min ago")
    }
    val msgCal = Calendar.getInstance().apply { timeInMillis = tsSec * 1000L }
    val today = Calendar.getInstance()
    val yest = Calendar.getInstance().apply { add(Calendar.DAY_OF_YEAR, -1) }
    val hm = SimpleDateFormat("HH:mm", Locale.getDefault()).format(Date(tsSec * 1000L))
    return when {
        msgCal.get(Calendar.YEAR) == today.get(Calendar.YEAR) && msgCal.get(Calendar.DAY_OF_YEAR) == today.get(Calendar.DAY_OF_YEAR) ->
            trLang(lang, "آخرین بازدید امروز ساعت $hm", "Last seen today at $hm")
        msgCal.get(Calendar.YEAR) == yest.get(Calendar.YEAR) && msgCal.get(Calendar.DAY_OF_YEAR) == yest.get(Calendar.DAY_OF_YEAR) ->
            trLang(lang, "آخرین بازدید دیروز ساعت $hm", "Last seen yesterday at $hm")
        else -> {
            val d = SimpleDateFormat("MM/dd", Locale.getDefault()).format(Date(tsSec * 1000L))
            trLang(lang, "آخرین بازدید $d", "Last seen $d")
        }
    }
}

private fun formatFileSize(sz: Long): String = when {
    sz < 1024 -> "$sz B"
    sz < 1024 * 1024 -> "${sz / 1024} KB"
    else -> String.format(Locale.US, "%.1f MB", sz / (1024.0 * 1024.0))
}

private fun copyToClipboard(ctx: Context, label: String, text: String, toastMsg: String) {
    val cm = ctx.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
    cm?.setPrimaryClip(ClipData.newPlainText(label, text))
    Toast.makeText(ctx, toastMsg, Toast.LENGTH_SHORT).show()
}

private fun clearUnreadCount(store: LocalStore, peerId: String) {
    val c = store.findContact(peerId) ?: return
    if (c.unread > 0) { c.unread = 0; store.save() }
}

private fun hasRtlChars(s: String): Boolean {
    for (ch in s) {
        val code = ch.code
        if ((code in 0x0590..0x08FF) || (code in 0xFB50..0xFDFF) || (code in 0xFE70..0xFEFF)) return true
    }
    return false
}

private fun displayContactName(c: ContactRecord, meName: String?, lang: String): String {
    val isEn = lang == "en"
    if (c.isSelf) {
        val base = meName?.trim()?.takeIf { it.isNotEmpty() && it != "پیام‌های من" }
            ?: if (isEn) "Saved Messages" else "پیام‌های من"
        return if (isEn) "$base (You)" else "$base (شما)"
    }
    val raw = c.name.trim()
    if (isEn && raw.startsWith("مخاطب ")) return "Contact " + raw.removePrefix("مخاطب ")
    if (!isEn && raw.startsWith("Contact ")) return "مخاطب " + raw.removePrefix("Contact ")
    if (raw.isEmpty()) return if (isEn) "Contact ${c.id.take(6)}" else "مخاطب ${c.id.take(6)}"
    return raw
}

/* ==================== MAIN ROOT COMPOSABLE ==================== */

@Composable
fun SottoApp(
    store: LocalStore,
    node: PeerNode,
    audio: AndroidAudio,
    btMesh: OfflineBluetoothMesh,
    refreshTick: Int,
    shakeTick: Int,
    openPeerRequest: String? = null,
    onConsumeOpenPeer: () -> Unit = {},
    callState: CallUiState,
    onCallStateChange: (CallUiState) -> Unit,
    onIdentityCreated: () -> Unit,
    onRequestPickFile: (String) -> Unit,
    onPickBytes: (String, (ByteArray) -> Unit) -> Unit,
    onCaptureCameraPhoto: ((ByteArray) -> Unit) -> Unit = {},
    onSaveExport: (String, String, ByteArray) -> String?,
    onRequestMicPermission: ((Boolean) -> Unit) -> Unit,
    onRequestCameraPermission: ((Boolean) -> Unit) -> Unit,
    onRequestBluetoothPermission: ((Boolean) -> Unit) -> Unit,
    onRequestBiometricUnlock: ((Boolean, String) -> Unit) -> Unit = { it(false, "") },
    onThemeChanged: (SottoPalette) -> Unit
) {
    val ctx = LocalContext.current
    var themeId by remember { mutableStateOf(store.prefs.theme) }
    var appLang by remember { mutableStateOf(store.prefs.language) }
    var localTick by remember { mutableIntStateOf(0) }
    val tick = refreshTick + localTick
    val sysDark = androidx.compose.foundation.isSystemInDarkTheme()
    val accentHex = store.prefs.accentHex
    val pal = remember(themeId, accentHex, sysDark, tick) { SottoThemes.get(themeId, accentHex, sysDark) }
    LaunchedEffect(pal) { onThemeChanged(pal) }

    var hasId by remember { mutableStateOf(store.hasIdentity) }
    var unlocked by remember { mutableStateOf(store.prefs.lockPin.isBlank()) }

    var screen by remember { mutableStateOf<WaScreen>(WaScreen.Home) }

    LaunchedEffect(openPeerRequest, hasId, unlocked) {
        if (!openPeerRequest.isNullOrBlank() && hasId && unlocked) {
            if (store.findContact(openPeerRequest) != null) {
                clearUnreadCount(store, openPeerRequest)
                screen = WaScreen.Chat(openPeerRequest)
            }
            onConsumeOpenPeer()
        }
    }
    var homeTab by remember { mutableIntStateOf(0) } // 0=گفتگوها, 1=تماس‌ها, 2=مخاطبین, 3=تنظیمات
    var showConnectHub by remember { mutableStateOf(false) }
    var connectHubStartTab by remember { mutableIntStateOf(0) }
    var showQrScanner by remember { mutableStateOf(false) }
    var deleteConfirmPeer by remember { mutableStateOf<ContactRecord?>(null) }
    var clearConfirmPeer by remember { mutableStateOf<ContactRecord?>(null) }
    var forwardMsg by remember { mutableStateOf<MessageRecord?>(null) }
    var fullScreenImagePath by remember { mutableStateOf<String?>(null) }
    var fullScreenAvatarB64 by remember { mutableStateOf<String?>(null) }
    var pendingPhotoBytes by remember { mutableStateOf<ByteArray?>(null) }
    var pendingPhotoPeer by remember { mutableStateOf<ContactRecord?>(null) }
    var pendingPhotoReply by remember { mutableStateOf<MessageRecord?>(null) }

    LaunchedEffect(shakeTick) {
        if (shakeTick > 0 && hasId && store.prefs.shakeToConnectEnabled) {
            connectHubStartTab = 1
            showConnectHub = true
        }
    }

    LaunchedEffect(hasId) {
        while (hasId) {
            delay(2000)
            localTick++
        }
    }

    LaunchedEffect(screen) {
        val cur = screen
        if (cur is WaScreen.Chat) {
            node.activeChatPeerId = cur.peerId
            clearUnreadCount(store, cur.peerId)
            ir.sotto.messenger.SottoRuntime.cancelPeerNotification(cur.peerId)
            node.sendReadReceiptAsync(cur.peerId, true)
        } else {
            node.activeChatPeerId = null
        }
    }

    val colorScheme = if (pal.isDark) {
        darkColorScheme(
            primary = pal.accent,
            onPrimary = Color.White,
            background = pal.bg,
            surface = pal.surface,
            onBackground = pal.text,
            onSurface = pal.text
        )
    } else {
        lightColorScheme(
            primary = pal.accent,
            onPrimary = Color.White,
            background = pal.bg,
            surface = pal.surface,
            onBackground = pal.text,
            onSurface = pal.text
        )
    }

    val startVoiceCallWith: (ContactRecord) -> Unit = { c ->
        onRequestMicPermission { granted ->
            if (!granted) {
                Toast.makeText(ctx, trLang(store.prefs.language, "اجازهٔ میکروفون برای تماس صوتی لازم است", "Microphone permission is required for voice calls"), Toast.LENGTH_SHORT).show()
            } else {
                val cid = UUID.randomUUID().toString().replace("-", "")
                onCallStateChange(CallUiState(active = true, incoming = false, connected = false, peerId = c.id, peerName = c.name, callId = cid))
                Thread {
                    val ok = node.sendCallSignal(c, "ring", cid)
                    if (!ok) {
                        android.os.Handler(android.os.Looper.getMainLooper()).post {
                            onCallStateChange(CallUiState())
                            Toast.makeText(ctx, trLang(store.prefs.language, "امکان برقراری تماس با مخاطب در این لحظه وجود ندارد", "Unable to reach contact for a call right now"), Toast.LENGTH_LONG).show()
                        }
                    }
                }.start()
            }
        }
    }

    CompositionLocalProvider(
        LocalLayoutDirection provides if (appLang == "en") LayoutDirection.Ltr else LayoutDirection.Rtl,
        LocalAppLang provides appLang
    ) {
        MaterialTheme(colorScheme = colorScheme, typography = ObsidianTypography) {
            Box(modifier = Modifier.fillMaxSize().background(pal.bg)) {
                if (store.vaultKeyError != null) {
                    Column(
                        modifier = Modifier.fillMaxSize().background(pal.bg).systemBarsPadding().padding(28.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.Center
                    ) {
                        Box(modifier = Modifier.size(64.dp).clip(CircleShape).background(pal.danger.copy(alpha = 0.14f)), contentAlignment = Alignment.Center) {
                            Icon(Icons.Default.Lock, null, tint = pal.danger, modifier = Modifier.size(30.dp))
                        }
                        Spacer(Modifier.height(16.dp))
                        Text(tr("خطا در باز کردن کلید خزانه", "Vault Key Error"), fontSize = 19.sp, fontWeight = FontWeight.Bold, color = pal.danger)
                        Spacer(Modifier.height(10.dp))
                        Text(
                            tr(
                                "کلید رمزنگاری این دستگاه با خزانه هم‌خوانی ندارد. برای جلوگیری از از بین رفتن اطلاعات، هیچ فایلی تغییر یا بازنویسی نشد.",
                                "This device's key does not match the vault. No files were modified or overwritten."
                            ),
                            color = pal.text, fontSize = 13.5.sp, textAlign = TextAlign.Center, lineHeight = 22.sp
                        )
                        Spacer(Modifier.height(22.dp))
                        Button(
                            onClick = {
                                if (store.backupAndResetCorruptVault()) {
                                    hasId = false
                                    unlocked = true
                                    localTick++
                                }
                            },
                            colors = ButtonDefaults.buttonColors(containerColor = pal.accent),
                            shape = RoundedCornerShape(24.dp),
                            modifier = Modifier.fillMaxWidth().height(48.dp)
                        ) {
                            Text(tr("نگهداری بکاپ قدیمی و ساخت حساب جدید", "Backup old vault & start fresh"), color = pal.onAccent, fontWeight = FontWeight.Bold)
                        }
                    }
                } else if (!hasId) {
                    SottoOnboarding(pal, store) {
                        hasId = true
                        onIdentityCreated()
                        localTick++
                    }
                } else if (!unlocked) {
                    SottoLockScreen(
                        pal = pal,
                        biometricEnabled = store.prefs.biometricUnlockEnabled,
                        onRequestBiometric = onRequestBiometricUnlock,
                        onCheckPin = { store.checkPinOrWipe(it) },
                        onEmergencyWipe = {
                            node.activeChatPeerId = null
                            store.executeEmergencyWipe()
                            screen = WaScreen.Home
                            hasId = false
                            unlocked = true
                            localTick++
                        }
                    ) { unlocked = true }
                } else {
                    BackHandler(enabled = screen !is WaScreen.Home || showConnectHub || showQrScanner || fullScreenImagePath != null || fullScreenAvatarB64 != null || pendingPhotoBytes != null) {
                        when {
                            pendingPhotoBytes != null -> { pendingPhotoBytes = null; pendingPhotoPeer = null; pendingPhotoReply = null }
                            fullScreenAvatarB64 != null -> fullScreenAvatarB64 = null
                            fullScreenImagePath != null -> fullScreenImagePath = null
                            showQrScanner -> showQrScanner = false
                            showConnectHub -> showConnectHub = false
                            screen is WaScreen.ContactProfile -> screen = WaScreen.Chat((screen as WaScreen.ContactProfile).peerId)
                            screen is WaScreen.Chat -> screen = WaScreen.Home
                            else -> screen = WaScreen.Home
                        }
                    }

                    AnimatedContent(
                        targetState = screen,
                        transitionSpec = {
                            val forward = targetState !is WaScreen.Home &&
                                !(initialState is WaScreen.ContactProfile && targetState is WaScreen.Chat)
                            if (forward) {
                                (slideInHorizontally(spring(dampingRatio = 0.82f, stiffness = 420f)) { -it / 3 } +
                                    scaleIn(initialScale = 0.96f, animationSpec = spring(dampingRatio = 0.78f, stiffness = 420f)) +
                                    fadeIn(tween(170))) togetherWith
                                    (slideOutHorizontally(tween(220, easing = FastOutSlowInEasing)) { it / 5 } + fadeOut(tween(150)))
                            } else {
                                (slideInHorizontally(spring(dampingRatio = 0.84f, stiffness = 430f)) { it / 4 } +
                                    fadeIn(tween(160))) togetherWith
                                    (slideOutHorizontally(tween(210, easing = FastOutSlowInEasing)) { -it / 3 } +
                                        scaleOut(targetScale = 0.96f, animationSpec = tween(200)) +
                                        fadeOut(tween(150)))
                            }
                        },
                        label = "wa-nav"
                    ) { cur ->
                        when (cur) {
                            is WaScreen.Home -> SottoHomeScreen(
                                pal = pal,
                                store = store,
                                node = node,
                                tick = tick,
                                activeTab = homeTab,
                                onSelectTab = { homeTab = it },
                                onOpenChat = { pid ->
                                    clearUnreadCount(store, pid)
                                    screen = WaScreen.Chat(pid)
                                    localTick++
                                },
                                onOpenSelectContact = { screen = WaScreen.SelectContact },
                                onOpenArchived = { screen = WaScreen.ArchivedChats },
                                onOpenAddContact = { tab -> connectHubStartTab = tab; showConnectHub = true },
                                onOpenQrScanner = {
                                    onRequestCameraPermission { granted ->
                                        if (granted) showQrScanner = true
                                        else Toast.makeText(ctx, trLang(store.prefs.language, "اجازهٔ دوربین برای اسکن کد QR لازم است", "Camera permission is required to scan QR codes"), Toast.LENGTH_SHORT).show()
                                    }
                                },
                                onStartCall = startVoiceCallWith,
                                onOpenMyProfile = { screen = WaScreen.MyProfile },
                                onOpenStarred = { screen = WaScreen.StarredMessages },
                                onOpenPrivacy = { screen = WaScreen.SettingsPrivacy },
                                onOpenAppearance = { screen = WaScreen.SettingsAppearance },
                                onOpenNetwork = { screen = WaScreen.SettingsNetwork },
                                onOpenAbout = { screen = WaScreen.SettingsAbout },
                                onToggleQuickTheme = {
                                    val next = if (pal.isDark) "sotto_light" else "sotto_dark"
                                    store.prefs.theme = next
                                    store.save()
                                    themeId = next
                                    localTick++
                                },
                                onClearChat = { clearConfirmPeer = it },
                                onDeleteContact = { deleteConfirmPeer = it },
                                onRefresh = { localTick++ }
                            )

                            is WaScreen.ArchivedChats -> SottoArchivedScreen(
                                pal = pal,
                                store = store,
                                node = node,
                                tick = tick,
                                onBack = { screen = WaScreen.Home },
                                onOpenChat = { pid ->
                                    clearUnreadCount(store, pid)
                                    screen = WaScreen.Chat(pid)
                                    localTick++
                                },
                                onUnarchive = { pid ->
                                    store.toggleContactArchived(pid)
                                    localTick++
                                }
                            )

                            is WaScreen.SelectContact -> SottoSelectContactScreen(
                                pal = pal,
                                store = store,
                                node = node,
                                tick = tick,
                                onBack = { screen = WaScreen.Home },
                                onSelectContact = { pid ->
                                    clearUnreadCount(store, pid)
                                    screen = WaScreen.Chat(pid)
                                    localTick++
                                },
                                onAddNewContact = { connectHubStartTab = 0; showConnectHub = true },
                                onOpenNearby = { connectHubStartTab = 1; showConnectHub = true },
                                onScanQr = {
                                    onRequestCameraPermission { granted ->
                                        if (granted) showQrScanner = true
                                        else Toast.makeText(ctx, trLang(store.prefs.language, "اجازهٔ دوربین برای اسکن کد QR لازم است", "Camera permission is required to scan QR codes"), Toast.LENGTH_SHORT).show()
                                    }
                                }
                            )

                            is WaScreen.Chat -> {
                                val c = store.findContact(cur.peerId)
                                if (c == null) {
                                    LaunchedEffect(Unit) { screen = WaScreen.Home }
                                } else {
                                    SottoChatScreen(
                                        pal = pal,
                                        store = store,
                                        node = node,
                                        audio = audio,
                                        contact = c,
                                        tick = tick,
                                        onBack = { audio.stopPlayback(); screen = WaScreen.Home },
                                        onOpenProfile = { screen = WaScreen.ContactProfile(c.id) },
                                        onStartCall = { startVoiceCallWith(c) },
                                        onForward = { m -> forwardMsg = m },
                                        onClearChat = { clearConfirmPeer = c },
                                        onDeleteContact = { deleteConfirmPeer = c },
                                        onOpenAppearance = { screen = WaScreen.SettingsAppearance },
                                        onOpenAddContact = { connectHubStartTab = 0; showConnectHub = true },
                                        onPickFile = { onRequestPickFile(c.id) },
                                        onPickBytes = onPickBytes,
                                        onCaptureCameraPhoto = { onReady ->
                                            onRequestCameraPermission { granted ->
                                                if (granted) onCaptureCameraPhoto(onReady)
                                                else Toast.makeText(ctx, trLang(store.prefs.language, "اجازهٔ دوربین لازم است", "Camera permission is required"), Toast.LENGTH_SHORT).show()
                                            }
                                        },
                                        onOpenPhotoEditor = { bytes, rep ->
                                            pendingPhotoPeer = c
                                            pendingPhotoBytes = bytes
                                            pendingPhotoReply = rep
                                        },
                                        onRequestMicPermission = onRequestMicPermission,
                                        onOpenImage = { path -> fullScreenImagePath = path },
                                        onRefresh = { localTick++ }
                                    )
                                }
                            }

                            is WaScreen.ContactProfile -> {
                                val c = store.findContact(cur.peerId)
                                if (c == null) {
                                    LaunchedEffect(Unit) { screen = WaScreen.Home }
                                } else {
                                    SottoContactProfileScreen(
                                        pal = pal,
                                        store = store,
                                        node = node,
                                        contact = c,
                                        tick = tick,
                                        onBack = { screen = WaScreen.Chat(c.id) },
                                        onCall = { startVoiceCallWith(c) },
                                        onOpenStarred = { screen = WaScreen.StarredMessages },
                                        onOpenAppearance = { screen = WaScreen.SettingsAppearance },
                                        onOpenImage = { path -> fullScreenImagePath = path },
                                        onOpenAvatar = { b64 -> fullScreenAvatarB64 = b64 },
                                        onClearChat = { clearConfirmPeer = c },
                                        onDelete = { deleteConfirmPeer = c },
                                        onRefresh = { localTick++ }
                                    )
                                }
                            }

                            is WaScreen.MyProfile -> SottoMyProfileScreen(
                                pal = pal,
                                store = store,
                                node = node,
                                onBack = { screen = WaScreen.Home },
                                onPickAvatar = {
                                    onPickBytes("image/*") { raw ->
                                        val b64 = compressAvatarToB64(raw)
                                        if (b64 != null) {
                                            store.updateProfile(store.me?.displayName ?: "", null, b64)
                                            node.broadcastProfileUpdate()
                                            localTick++
                                            Toast.makeText(ctx, trLang(store.prefs.language, "تصویر پروفایل به‌روزرسانی شد", "Profile photo updated"), Toast.LENGTH_SHORT).show()
                                        }
                                    }
                                },
                                onShowMyQr = { connectHubStartTab = 0; showConnectHub = true },
                                onSaved = {
                                    node.broadcastProfileUpdate()
                                    localTick++
                                    Toast.makeText(ctx, trLang(store.prefs.language, "تغییرات ذخیره شد", "Changes saved"), Toast.LENGTH_SHORT).show()
                                }
                            )

                            is WaScreen.StarredMessages -> SottoStarredScreen(
                                pal = pal,
                                store = store,
                                tick = tick,
                                onBack = { screen = WaScreen.Home },
                                onJumpToChat = { pid -> screen = WaScreen.Chat(pid) },
                                onUnstar = { mid -> store.toggleMessageStar(mid); localTick++ }
                            )

                            is WaScreen.SettingsPrivacy -> SottoPrivacySettingsScreen(
                                pal = pal,
                                store = store,
                                onBack = { screen = WaScreen.Home },
                                onChanged = { localTick++ }
                            )

                            is WaScreen.SettingsAppearance -> SottoAppearanceSettingsScreen(
                                pal = pal,
                                store = store,
                                onBack = { screen = WaScreen.Home },
                                onThemeChange = { t ->
                                    store.prefs.theme = t
                                    store.save()
                                    themeId = t
                                    localTick++
                                },
                                onLanguageChange = { nextLang ->
                                    store.prefs.language = nextLang
                                    store.save()
                                    appLang = nextLang
                                    localTick++
                                },
                                onChanged = { localTick++ }
                            )

                            is WaScreen.SettingsNetwork -> SottoNetworkSettingsScreen(
                                pal = pal,
                                store = store,
                                node = node,
                                btMesh = btMesh,
                                tick = tick,
                                onBack = { screen = WaScreen.Home },
                                onRequestBluetoothPermission = onRequestBluetoothPermission,
                                onChanged = { localTick++ }
                            )

                            is WaScreen.SettingsAbout -> SottoAboutScreen(
                                pal = pal,
                                onBack = { screen = WaScreen.Home }
                            )
                        }
                    }

                    // Clean 3-tab Add Contact Hub (QR/ID, Nearby Radar, Acoustic Chime — NO Stego/Ghazal!)
                    if (showConnectHub) {
                        ConnectHubSheet(
                            pal = pal,
                            store = store,
                            node = node,
                            audio = audio,
                            initialTab = connectHubStartTab,
                            onRequestMicPermission = onRequestMicPermission,
                            onOpenQrScanner = {
                                onRequestCameraPermission { granted ->
                                    if (granted) { showConnectHub = false; showQrScanner = true }
                                    else Toast.makeText(ctx, trLang(store.prefs.language, "اجازهٔ دوربین لازم است", "Camera permission is required"), Toast.LENGTH_SHORT).show()
                                }
                            },
                            onConnected = { added ->
                                showConnectHub = false
                                clearUnreadCount(store, added.id)
                                screen = WaScreen.Chat(added.id)
                                localTick++
                            },
                            onDismiss = { showConnectHub = false }
                        )
                    }

                    // Full-screen Camera QR Scanner
                    if (showQrScanner) {
                        QrScannerDialog(
                            pal = pal,
                            onScanned = { rawCode: String ->
                                showQrScanner = false
                                Toast.makeText(ctx, trLang(store.prefs.language, "در حال اتصال...", "Connecting..."), Toast.LENGTH_SHORT).show()
                                Thread {
                                    val res = node.connectByAddress(rawCode)
                                    android.os.Handler(android.os.Looper.getMainLooper()).post {
                                        res.onSuccess { c ->
                                            clearUnreadCount(store, c.id)
                                            screen = WaScreen.Chat(c.id)
                                            localTick++
                                        }.onFailure { err ->
                                            Toast.makeText(ctx, err.message ?: trLang(store.prefs.language, "اتصال برقرار نشد", "Connection failed"), Toast.LENGTH_LONG).show()
                                        }
                                    }
                                }.start()
                            },
                            onDismiss = { showQrScanner = false }
                        )
                    }

                    // Forward Message Picker
                    forwardMsg?.let { fm ->
                        SottoForwardSheet(
                            pal = pal,
                            store = store,
                            onPick = { target ->
                                forwardMsg = null
                                if ((fm.kind == "image" || fm.kind == "voice" || fm.kind == "file") && fm.localPath.isNotBlank() && File(fm.localPath).exists()) {
                                    val bytes = try { store.readMediaBytes(fm.localPath) ?: ByteArray(0) } catch (_: Exception) { ByteArray(0) }
                                    if (bytes.isNotEmpty()) {
                                        node.sendBytesAsFileFast(target, fm.fileName.ifBlank { "media" }, fm.mime, fm.kind, bytes, fm.body, fm.durationSec)
                                    }
                                } else if (fm.body.isNotBlank()) {
                                    node.sendTextFast(target, fm.body)
                                }
                                clearUnreadCount(store, target.id)
                                screen = WaScreen.Chat(target.id)
                                localTick++
                            },
                            onDismiss = { forwardMsg = null }
                        )
                    }

                    // Clear Chat Messages Confirmation (2026 WDS Rounded-24dp Modal)
                    clearConfirmPeer?.let { target ->
                        WdsConfirmDialog(
                            pal = pal,
                            title = tr("پاک کردن این گفتگو؟", "Clear this chat?"),
                            body = tr("تمام پیام‌های گفتگو با «${target.name}» از این دستگاه پاک خواهد شد.", "All messages in your chat with \"${target.name}\" will be cleared from this device."),
                            confirmLabel = tr("پاک کردن گفتگو", "Clear Chat"),
                            isDanger = true,
                            onConfirm = {
                                store.clearChatMessages(target.id)
                                clearConfirmPeer = null
                                localTick++
                            },
                            onDismiss = { clearConfirmPeer = null }
                        )
                    }

                    // Delete Contact Confirmation (2026 WDS Rounded-24dp Modal)
                    deleteConfirmPeer?.let { target ->
                        WdsConfirmDialog(
                            pal = pal,
                            title = tr("حذف گفتگو؟", "Delete chat?"),
                            body = tr("گفتگو و مخاطب «${target.name}» به‌صورت کامل حذف شوند؟", "Permanently delete \"${target.name}\" and all chat history?"),
                            confirmLabel = tr("حذف گفتگو", "Delete Chat"),
                            isDanger = true,
                            onConfirm = {
                                node.disconnectPeer(target.id)
                                store.deleteContact(target.id)
                                deleteConfirmPeer = null
                                screen = WaScreen.Home
                                localTick++
                            },
                            onDismiss = { deleteConfirmPeer = null }
                        )
                    }

                    // Fullscreen Image Viewer with Save-to-Gallery button (Item 16)
                    fullScreenImagePath?.let { path ->
                        val bmp = remember(path) { decodeStoredBitmap(store, path) }
                        var imgZoom by remember(path) { mutableFloatStateOf(1f) }
                        Box(
                            modifier = Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.96f)).clickable {
                                if (imgZoom > 1.05f) imgZoom = 1f else fullScreenImagePath = null
                            },
                            contentAlignment = Alignment.Center
                        ) {
                            if (bmp != null) {
                                Image(
                                    bitmap = bmp.asImageBitmap(),
                                    contentDescription = null,
                                    modifier = Modifier.fillMaxSize().padding(8.dp).graphicsLayer { scaleX = imgZoom; scaleY = imgZoom },
                                    contentScale = ContentScale.Fit
                                )
                            } else {
                                Text(tr("خطا در بارگذاری تصویر", "Failed to load image"), color = Color.White, fontSize = 15.sp)
                            }
                            Row(
                                modifier = Modifier.align(Alignment.TopEnd).statusBarsPadding().padding(12.dp),
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                IconButton(
                                    onClick = { imgZoom = if (imgZoom < 1.5f) 2.2f else 1f },
                                    modifier = Modifier.size(42.dp).clip(CircleShape).background(Color.Black.copy(alpha = 0.55f))
                                ) {
                                    Icon(if (imgZoom > 1.5f) Icons.Default.ZoomOut else Icons.Default.ZoomIn, tr("بزرگ‌نمایی", "Zoom"), tint = Color.White)
                                }
                                IconButton(
                                    onClick = {
                                        val raw = store.readMediaBytes(path)
                                        if (raw != null && raw.isNotEmpty()) {
                                            val saved = onSaveExport("sotto_${System.currentTimeMillis()}.jpg", "image/jpeg", raw)
                                            Toast.makeText(
                                                ctx,
                                                if (saved != null) trLang(store.prefs.language, "تصویر در گالری ذخیره شد", "Photo saved to gallery")
                                                else trLang(store.prefs.language, "خطا در ذخیرهٔ تصویر", "Failed to save photo"),
                                                Toast.LENGTH_SHORT
                                            ).show()
                                        }
                                    },
                                    modifier = Modifier.size(42.dp).clip(CircleShape).background(Color.Black.copy(alpha = 0.55f))
                                ) {
                                    Icon(Icons.Default.Download, tr("ذخیره", "Save"), tint = Color.White)
                                }
                            }
                            IconButton(
                                onClick = { fullScreenImagePath = null },
                                modifier = Modifier.align(Alignment.TopStart).statusBarsPadding().padding(12.dp).size(42.dp).clip(CircleShape).background(Color.Black.copy(alpha = 0.55f))
                            ) {
                                Icon(Icons.Default.Close, tr("بستن", "Close"), tint = Color.White)
                            }
                        }
                    }

                    // Fullscreen Profile Avatar Viewer with Save button (Item 15)
                    fullScreenAvatarB64?.let { b64 ->
                        val bmp = remember(b64) { decodeAvatarBitmap(b64) }
                        var avZoom by remember(b64) { mutableFloatStateOf(1f) }
                        Box(
                            modifier = Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.96f)).clickable {
                                if (avZoom > 1.05f) avZoom = 1f else fullScreenAvatarB64 = null
                            },
                            contentAlignment = Alignment.Center
                        ) {
                            if (bmp != null) {
                                Image(
                                    bitmap = bmp.asImageBitmap(),
                                    contentDescription = null,
                                    modifier = Modifier.fillMaxSize().padding(16.dp).graphicsLayer { scaleX = avZoom; scaleY = avZoom },
                                    contentScale = ContentScale.Fit
                                )
                            }
                            Row(
                                modifier = Modifier.align(Alignment.TopEnd).statusBarsPadding().padding(12.dp),
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                IconButton(
                                    onClick = { avZoom = if (avZoom < 1.5f) 2.2f else 1f },
                                    modifier = Modifier.size(42.dp).clip(CircleShape).background(Color.Black.copy(alpha = 0.55f))
                                ) {
                                    Icon(if (avZoom > 1.5f) Icons.Default.ZoomOut else Icons.Default.ZoomIn, tr("بزرگ‌نمایی", "Zoom"), tint = Color.White)
                                }
                                IconButton(
                                    onClick = {
                                        val raw = try { Base64.decode(b64, Base64.DEFAULT) } catch (_: Exception) { null }
                                        if (raw != null && raw.isNotEmpty()) {
                                            val saved = onSaveExport("sotto_avatar_${System.currentTimeMillis()}.jpg", "image/jpeg", raw)
                                            Toast.makeText(
                                                ctx,
                                                if (saved != null) trLang(store.prefs.language, "عکس پروفایل ذخیره شد", "Profile photo saved")
                                                else trLang(store.prefs.language, "خطا در ذخیرهٔ عکس", "Failed to save photo"),
                                                Toast.LENGTH_SHORT
                                            ).show()
                                        }
                                    },
                                    modifier = Modifier.size(42.dp).clip(CircleShape).background(Color.Black.copy(alpha = 0.55f))
                                ) {
                                    Icon(Icons.Default.Download, tr("ذخیره", "Save"), tint = Color.White)
                                }
                            }
                            IconButton(
                                onClick = { fullScreenAvatarB64 = null },
                                modifier = Modifier.align(Alignment.TopStart).statusBarsPadding().padding(12.dp).size(42.dp).clip(CircleShape).background(Color.Black.copy(alpha = 0.55f))
                            ) {
                                Icon(Icons.Default.Close, tr("بستن", "Close"), tint = Color.White)
                            }
                        }
                    }

                    // Pre-Send Photo Editor Overlay: Marker/Draw + Zoom + Crop + Caption + Reply (Items 5 & 17)
                    val pBytes = pendingPhotoBytes
                    val pPeer = pendingPhotoPeer
                    if (pBytes != null && pPeer != null) {
                        SottoPhotoEditorOverlay(
                            pal = pal,
                            rawBytes = pBytes,
                            replyPreview = pendingPhotoReply?.body?.ifBlank { pendingPhotoReply?.fileName ?: "" } ?: "",
                            onCancel = {
                                pendingPhotoBytes = null
                                pendingPhotoPeer = null
                                pendingPhotoReply = null
                            },
                            onSend = { editedBytes, caption ->
                                val rep = pendingPhotoReply
                                pendingPhotoBytes = null
                                pendingPhotoPeer = null
                                pendingPhotoReply = null
                                node.sendBytesAsFileFast(
                                    pPeer,
                                    "photo_${System.currentTimeMillis()}.jpg",
                                    "image/jpeg",
                                    "image",
                                    editedBytes,
                                    caption,
                                    0,
                                    replyTo = rep
                                )
                                localTick++
                            }
                        )
                    }

                    // Active Voice Call Overlay
                    if (callState.active) {
                        SottoCallOverlay(
                            pal = pal,
                            callState = callState,
                            isMuted = audio.isMuted,
                            onAccept = {
                                onRequestMicPermission { granted ->
                                    if (!granted) {
                                        Toast.makeText(ctx, trLang(store.prefs.language, "اجازهٔ میکروفون لازم است", "Microphone permission is required"), Toast.LENGTH_SHORT).show()
                                        return@onRequestMicPermission
                                    }
                                    val c = store.findContact(callState.peerId) ?: return@onRequestMicPermission
                                    onCallStateChange(callState.copy(incoming = false, connected = true, startedAt = System.currentTimeMillis()))
                                    Thread {
                                        node.setActiveCall(c.id, callState.callId, Pc3Engine.fromHex(c.pubHex))
                                        audio.startCallAudio { pcm -> node.sendCallAudioPcm(pcm) }
                                        node.sendCallSignal(c, "accept", callState.callId)
                                    }.start()
                                }
                            },
                            onToggleMute = { audio.isMuted = !audio.isMuted; localTick++ },
                            onHangup = {
                                val c = store.findContact(callState.peerId)
                                val act = if (callState.incoming && !callState.connected) "reject" else "end"
                                val cid = callState.callId
                                audio.stopCallAudio()
                                node.clearActiveCall()
                                onCallStateChange(CallUiState())
                                if (c != null) Thread { node.sendCallSignal(c, act, cid) }.start()
                            }
                        )
                    }
                }
            }
        }
    }
}

/* ==================== 2026 WDS REUSABLE COMPONENTS ==================== */

@Composable
private fun WdsConfirmDialog(
    pal: SottoPalette,
    title: String,
    body: String,
    confirmLabel: String,
    isDanger: Boolean,
    onConfirm: () -> Unit,
    onDismiss: () -> Unit
) {
    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black.copy(alpha = 0.45f))
            .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { onDismiss() }
            .padding(horizontal = 28.dp),
        contentAlignment = Alignment.Center
    ) {
        BubblyPopoverBox(origin = TransformOrigin(0.5f, 0.5f), initialOffsetY = 14f) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .shadow(18.dp, RoundedCornerShape(24.dp))
                    .clip(RoundedCornerShape(24.dp))
                    .background(pal.surface)
                    .border(1.dp, pal.border, RoundedCornerShape(24.dp))
                    .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) {}
                    .padding(24.dp)
            ) {
                Text(title, color = pal.text, fontSize = 19.sp, fontWeight = FontWeight.Bold)
                Spacer(Modifier.height(10.dp))
                Text(body, color = pal.muted, fontSize = 14.sp, lineHeight = 22.sp)
                Spacer(Modifier.height(22.dp))
                Button(
                    onClick = onConfirm,
                    colors = ButtonDefaults.buttonColors(containerColor = if (isDanger) pal.danger else pal.accent),
                    shape = RoundedCornerShape(24.dp),
                    modifier = Modifier.fillMaxWidth().height(44.dp)
                ) {
                    Text(confirmLabel, color = Color.White, fontWeight = FontWeight.Bold, fontSize = 14.5.sp)
                }
                Spacer(Modifier.height(6.dp))
                TextButton(onClick = onDismiss, modifier = Modifier.fillMaxWidth()) {
                    Text(tr("انصراف", "Cancel"), color = pal.accent, fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
                }
            }
        }
    }
}

@Composable
private fun WdsContextMenuItem(
    pal: SottoPalette,
    icon: ImageVector,
    label: String,
    iconTint: Color = pal.text.copy(alpha = 0.78f),
    textColor: Color = pal.text,
    isDanger: Boolean = false,
    onClick: () -> Unit
) {
    val fg = if (isDanger) pal.dangerEmph else textColor
    val ic = if (isDanger) pal.dangerEmph else iconTint
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 4.dp, vertical = 1.dp)
            .clip(RoundedCornerShape(12.dp))
            .clickable(onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(icon, contentDescription = label, tint = ic, modifier = Modifier.size(19.dp))
        Spacer(Modifier.width(12.dp))
        Text(label, color = fg, fontSize = 14.sp, fontWeight = FontWeight.Normal, modifier = Modifier.weight(1f))
    }
}

@Composable
private fun WaAvatar(
    pal: SottoPalette,
    id: String,
    name: String,
    size: Dp,
    avatarB64: String? = null,
    isSelf: Boolean = false,
    online: Boolean = false
) {
    val bmp = remember(avatarB64) { decodeAvatarBitmap(avatarB64) }
    Box(modifier = Modifier.size(size)) {
        if (bmp != null) {
            Image(
                bitmap = bmp.asImageBitmap(),
                contentDescription = name,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize().clip(CircleShape)
            )
        } else {
            Box(
                modifier = Modifier.fillMaxSize().clip(CircleShape).background(SottoThemes.avatarBrush(pal, id, isSelf)),
                contentAlignment = Alignment.Center
            ) {
                if (isSelf) Icon(Icons.Default.Bookmark, null, tint = pal.onAccent, modifier = Modifier.size(size * 0.44f))
                else Text(name.trim().take(1).uppercase(), color = pal.text, fontWeight = FontWeight.SemiBold, fontSize = (size.value * 0.38f).sp)
            }
        }
        if (online && !isSelf) {
            val dotPulse = rememberInfiniteTransition(label = "online-pulse").animateFloat(
                initialValue = 0.88f, targetValue = 1.08f,
                animationSpec = infiniteRepeatable(tween(1100, easing = FastOutSlowInEasing), RepeatMode.Reverse),
                label = "online-scale"
            )
            Box(
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .size(13.dp)
                    .graphicsLayer { scaleX = dotPulse.value; scaleY = dotPulse.value }
                    .clip(CircleShape)
                    .background(pal.bg)
                    .padding(2.dp)
                    .clip(CircleShape)
                    .background(pal.ok)
            )
        }
    }
}

/* ==================== ONBOARDING & LOCK ==================== */

@Composable
private fun SottoOnboarding(pal: SottoPalette, store: LocalStore, onDone: () -> Unit) {
    var name by remember { mutableStateOf("") }
    Column(
        modifier = Modifier.fillMaxSize().background(pal.bg).systemBarsPadding().padding(horizontal = 28.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center
    ) {
        BubblyPopoverBox(origin = TransformOrigin(0.5f, 0.5f), initialOffsetY = 20f) {
            Box(modifier = Modifier.size(88.dp).clip(CircleShape).background(pal.accent), contentAlignment = Alignment.Center) {
                Icon(Icons.AutoMirrored.Filled.Chat, null, tint = Color.White, modifier = Modifier.size(42.dp))
            }
        }
        Spacer(Modifier.height(24.dp))
        Text(tr("به سوتو خوش آمدید", "Welcome to Sotto"), fontSize = 24.sp, fontWeight = FontWeight.Bold, color = pal.text)
        Spacer(Modifier.height(8.dp))
        Text(tr("پیام‌رسانی مستقیم، سریع و کاملاً خصوصی", "Direct, fast, and private messaging"), fontSize = 14.sp, color = pal.muted, textAlign = TextAlign.Center)
        Spacer(Modifier.height(30.dp))
        OutlinedTextField(
            value = name,
            onValueChange = { name = it },
            singleLine = true,
            label = { Text(tr("نام نمایشی شما", "Display name")) },
            placeholder = { Text(tr("مثلاً سارا", "e.g. Alex")) },
            shape = RoundedCornerShape(16.dp),
            modifier = Modifier.fillMaxWidth()
        )
        Spacer(Modifier.height(22.dp))
        Button(
            onClick = { store.initIdentity(name.ifBlank { trLang(store.prefs.language, "کاربر", "User") }); onDone() },
            colors = ButtonDefaults.buttonColors(containerColor = pal.accent),
            shape = RoundedCornerShape(26.dp),
            modifier = Modifier.fillMaxWidth().height(50.dp)
        ) {
            Text(tr("ادامه و شروع گفتگو", "Continue"), fontSize = 15.5.sp, fontWeight = FontWeight.Bold, color = Color.White)
        }
    }
}

@Composable
private fun SottoLockScreen(
    pal: SottoPalette,
    biometricEnabled: Boolean,
    onRequestBiometric: ((Boolean, String) -> Unit) -> Unit,
    onCheckPin: (String) -> Int,
    onEmergencyWipe: () -> Unit,
    onUnlock: () -> Unit
) {
    var input by remember { mutableStateOf("") }
    var errMsg by remember { mutableStateOf("") }
    var failCount by remember { mutableIntStateOf(0) }
    var lockUntilMs by remember { mutableLongStateOf(0L) }

    LaunchedEffect(biometricEnabled) {
        if (biometricEnabled) {
            onRequestBiometric { ok, msg ->
                if (ok) onUnlock()
                else if (msg.isNotBlank()) errMsg = msg
            }
        }
    }

    Column(
        modifier = Modifier.fillMaxSize().background(pal.bg).systemBarsPadding().padding(32.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center
    ) {
        Box(modifier = Modifier.size(68.dp).clip(CircleShape).background(pal.accentSoft), contentAlignment = Alignment.Center) {
            Icon(Icons.Default.Lock, null, tint = pal.accent, modifier = Modifier.size(32.dp))
        }
        Spacer(Modifier.height(16.dp))
        Text(tr("سوتو قفل است", "Sotto is locked"), fontSize = 20.sp, fontWeight = FontWeight.Bold, color = pal.text)
        Spacer(Modifier.height(20.dp))
        OutlinedTextField(
            value = input,
            onValueChange = { input = it; errMsg = "" },
            singleLine = true,
            visualTransformation = PasswordVisualTransformation(),
            label = { Text(tr("رمز عبور", "Passcode")) },
            isError = errMsg.isNotEmpty(),
            shape = RoundedCornerShape(16.dp),
            modifier = Modifier.fillMaxWidth()
        )
        if (errMsg.isNotEmpty()) {
            Spacer(Modifier.height(6.dp))
            Text(errMsg, color = pal.danger, fontSize = 12.5.sp)
        }
        Spacer(Modifier.height(16.dp))
        val errWrong = tr("رمز عبور نادرست است", "Incorrect passcode")
        val waitTpl = tr("لطفاً چند ثانیه صبر کنید", "Too many attempts; please wait")
        Button(
            onClick = {
                val now = System.currentTimeMillis()
                if (now < lockUntilMs) {
                    errMsg = waitTpl
                    return@Button
                }
                when (onCheckPin(input)) {
                    1 -> {
                        failCount = 0
                        onUnlock()
                    }
                    2 -> {
                        // Item 23: Immediate silent emergency wipe with zero confirmation
                        failCount = 0
                        input = ""
                        onEmergencyWipe()
                    }
                    else -> {
                        failCount++
                        if (failCount >= 5) {
                            lockUntilMs = now + 30_000L
                            failCount = 0
                            errMsg = waitTpl
                        } else {
                            errMsg = errWrong
                        }
                        input = ""
                    }
                }
            },
            colors = ButtonDefaults.buttonColors(containerColor = pal.accent),
            shape = RoundedCornerShape(26.dp),
            modifier = Modifier.fillMaxWidth().height(48.dp)
        ) {
            Text(tr("باز کردن قفل", "Unlock"), color = pal.onAccent, fontWeight = FontWeight.Bold)
        }
        if (biometricEnabled) {
            Spacer(Modifier.height(12.dp))
            OutlinedButton(
                onClick = {
                    onRequestBiometric { ok, msg ->
                        if (ok) onUnlock()
                        else if (msg.isNotBlank()) errMsg = msg
                    }
                },
                shape = RoundedCornerShape(26.dp),
                modifier = Modifier.fillMaxWidth().height(48.dp)
            ) {
                Icon(Icons.Default.Fingerprint, null, tint = pal.accent, modifier = Modifier.size(20.dp))
                Spacer(Modifier.width(8.dp))
                Text(tr("ورود با اثر انگشت", "Unlock with Fingerprint"), color = pal.text, fontWeight = FontWeight.SemiBold)
            }
        }
    }
}

/* ==================== SOTTO HOME SCREEN ==================== */

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun SottoHomeScreen(
    pal: SottoPalette,
    store: LocalStore,
    node: PeerNode,
    tick: Int,
    activeTab: Int,
    onSelectTab: (Int) -> Unit,
    onOpenChat: (String) -> Unit,
    onOpenSelectContact: () -> Unit,
    onOpenArchived: () -> Unit,
    onOpenAddContact: (Int) -> Unit,
    onOpenQrScanner: () -> Unit,
    onStartCall: (ContactRecord) -> Unit,
    onOpenMyProfile: () -> Unit,
    onOpenStarred: () -> Unit,
    onOpenPrivacy: () -> Unit,
    onOpenAppearance: () -> Unit,
    onOpenNetwork: () -> Unit,
    onOpenAbout: () -> Unit,
    onToggleQuickTheme: () -> Unit,
    onClearChat: (ContactRecord) -> Unit,
    onDeleteContact: (ContactRecord) -> Unit,
    onRefresh: () -> Unit
) {
    val haptic = LocalHapticFeedback.current
    var searchQuery by remember { mutableStateOf("") }
    var settingsQuery by remember { mutableStateOf("") }
    var chatFilter by remember { mutableIntStateOf(0) } // 0=همه 1=خوانده‌نشده 2=علاقه‌مندی‌ها 3=گروه‌ها 4=کانال‌ها 5=سنجاق‌شده
    var topMenuOpen by remember { mutableStateOf(false) }
    var longPressedChat by remember { mutableStateOf<ContactRecord?>(null) }

    val allContacts = remember(tick) {
        store.contacts.sortedWith(
            compareByDescending<ContactRecord> { it.pinned }
                .thenByDescending { it.isSelf }
                .thenByDescending { store.getLastMessage(it.id)?.timestamp ?: it.lastSeen }
        )
    }
    val archivedCount = remember(allContacts) { allContacts.count { it.archived && !it.isSelf } }
    val activeContacts = remember(allContacts) { allContacts.filter { !it.archived || it.isSelf } }
    val nearby = remember(tick) { node.getNearbyPeers() }

    BackHandler(enabled = longPressedChat != null || topMenuOpen) {
        longPressedChat = null
        topMenuOpen = false
    }

    Box(modifier = Modifier.fillMaxSize().background(pal.bg)) {
        Scaffold(
            containerColor = pal.bg,
            topBar = {
                Column(modifier = Modifier.fillMaxWidth().background(pal.header).statusBarsPadding()) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 20.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        val title = when (activeTab) {
                            0 -> tr("پیام‌ها", "Messages")
                            1 -> tr("تماس‌ها", "Calls")
                            2 -> tr("مخاطبین", "Contacts")
                            else -> tr("تنظیمات", "Settings")
                        }
                        Column(modifier = Modifier.weight(1f)) {
                            if (activeTab == 0) {
                                Text(
                                    text = "S O T T O  ·  D I R E C T",
                                    color = pal.muted,
                                    fontSize = 9.5.sp,
                                    fontWeight = FontWeight.SemiBold
                                )
                            }
                            Text(
                                text = title,
                                color = pal.headerText,
                                fontSize = 25.sp,
                                fontWeight = FontWeight.Bold
                            )
                            if (activeTab == 0) {
                                val directReady = node.relay.connectedCount > 0 || node.isBridgeConnected || nearby.isNotEmpty()
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                    modifier = Modifier.padding(top = 2.dp)
                                ) {
                                    Box(
                                        modifier = Modifier
                                            .size(6.dp)
                                            .clip(CircleShape)
                                            .background(if (directReady) pal.accent else pal.muted)
                                    )
                                    Text(
                                        text = if (directReady) tr("متصل مستقیم · بدون سرور", "Direct · Serverless")
                                        else tr("آمادهٔ اتصال مستقیم", "Ready for direct link"),
                                        color = pal.muted,
                                        fontSize = 11.5.sp
                                    )
                                }
                            }
                        }
                        if (activeTab == 0) {
                            IconButton(onClick = onOpenQrScanner, modifier = Modifier.size(40.dp)) {
                                Icon(Icons.Default.QrCodeScanner, "QR", tint = pal.muted, modifier = Modifier.size(21.dp))
                            }
                            IconButton(onClick = { topMenuOpen = !topMenuOpen }, modifier = Modifier.size(40.dp)) {
                                Icon(Icons.Default.MoreVert, "Menu", tint = pal.muted, modifier = Modifier.size(21.dp))
                            }
                        }
                    }
                    HorizontalDivider(color = pal.border, thickness = 0.6.dp)
                }
            },
            bottomBar = {
                Column(modifier = Modifier.fillMaxWidth().background(pal.surface)) {
                    HorizontalDivider(color = pal.border, thickness = 0.6.dp)
                    Row(
                        modifier = Modifier.fillMaxWidth().navigationBarsPadding().padding(vertical = 7.dp, horizontal = 6.dp),
                        horizontalArrangement = Arrangement.SpaceEvenly
                    ) {
                        WaBottomTab(pal, Icons.AutoMirrored.Filled.Chat, tr("گفتگوها", "Chats"), activeTab == 0, activeContacts.sumOf { it.unread }) {
                            onSelectTab(0)
                        }
                        WaBottomTab(pal, Icons.Default.Call, tr("تماس‌ها", "Calls"), activeTab == 1, 0) {
                            onSelectTab(1)
                        }
                        WaBottomTab(pal, Icons.Default.People, tr("مخاطبین", "Contacts"), activeTab == 2, nearby.size) {
                            onSelectTab(2)
                        }
                        WaBottomTab(pal, Icons.Default.Tune, tr("تنظیمات", "Settings"), activeTab == 3, 0) {
                            onSelectTab(3)
                        }
                    }
                }
            },
            floatingActionButton = {
                if (activeTab == 0) {
                    Box(
                        modifier = Modifier
                            .size(52.dp)
                            .clip(CircleShape)
                            .background(pal.accent)
                            .bouncyClick(pressedScale = 0.90f, onClick = onOpenSelectContact),
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(Icons.Default.Add, tr("گفتگوی جدید", "New chat"), tint = pal.onAccent, modifier = Modifier.size(24.dp))
                    }
                } else if (activeTab == 2) {
                    Box(
                        modifier = Modifier
                            .size(52.dp)
                            .clip(CircleShape)
                            .background(pal.accent)
                            .bouncyClick(pressedScale = 0.90f) { onOpenAddContact(0) },
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(Icons.Default.Add, tr("مخاطب جدید", "New contact"), tint = pal.onAccent, modifier = Modifier.size(24.dp))
                    }
                }
            }
        ) { pad ->
            when (activeTab) {
                0 -> {
                    // 2026 WDS CHATS LIST (Zero dividers, bordered white/transparent chips, long-press bubbly menu!)
                    val filtered = activeContacts.filter { c ->
                        val qOk = searchQuery.isBlank() || c.name.contains(searchQuery.trim(), ignoreCase = true)
                        val fOk = when (chatFilter) {
                            1 -> c.unread > 0
                            2 -> c.favourite
                            3 -> c.pinned
                            else -> true
                        }
                        qOk && fOk
                    }
                    LazyColumn(modifier = Modifier.fillMaxSize().padding(pad)) {
                        // 2026 WDS Search Pill (40dp height, 1000dp capsule)
                        item {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(horizontal = 16.dp, vertical = 4.dp)
                                    .height(42.dp)
                                    .clip(RoundedCornerShape(999.dp))
                                    .background(pal.card)
                                    .padding(horizontal = 14.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Icon(Icons.Default.Search, null, tint = pal.muted, modifier = Modifier.size(19.dp))
                                Spacer(Modifier.width(10.dp))
                                BasicTextField(
                                    value = searchQuery,
                                    onValueChange = { searchQuery = it },
                                    singleLine = true,
                                    textStyle = TextStyle(color = pal.text, fontSize = 14.sp, fontFamily = VazirmatnFamily),
                                    cursorBrush = SolidColor(pal.accent),
                                    modifier = Modifier.weight(1f),
                                    decorationBox = { inner ->
                                        if (searchQuery.isEmpty()) Text(tr("جست و جو", "Search"), color = pal.muted, fontSize = 14.sp)
                                        inner()
                                    }
                                )
                                if (searchQuery.isNotEmpty()) {
                                    Icon(Icons.Default.Close, tr("پاک کردن", "Clear"), tint = pal.muted, modifier = Modifier.size(18.dp).clickable { searchQuery = "" })
                                }
                            }
                        }

                        // Filter Chips Row (All, Unread, Favourites, Pinned)
                        item {
                            val chips = listOf(
                                tr("همه", "All"),
                                tr("خوانده‌نشده", "Unread"),
                                tr("علاقه‌مندی‌ها", "Favourites"),
                                tr("سنجاق‌شده", "Pinned")
                            )
                            LazyRow(
                                modifier = Modifier.fillMaxWidth().padding(vertical = 6.dp),
                                contentPadding = PaddingValues(horizontal = 16.dp),
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                items(chips.size) { idx ->
                                    val active = chatFilter == idx
                                    Box(
                                        modifier = Modifier
                                            .height(34.dp)
                                            .clip(RoundedCornerShape(999.dp))
                                            .background(if (active) pal.text else Color.Transparent)
                                            .border(
                                                width = 1.dp,
                                                color = if (active) pal.text else pal.chipBorder,
                                                shape = RoundedCornerShape(999.dp)
                                            )
                                            .bouncyClick(pressedScale = 0.93f) { chatFilter = idx }
                                            .padding(horizontal = 14.dp),
                                        contentAlignment = Alignment.Center
                                    ) {
                                        Text(
                                            text = chips[idx],
                                            color = if (active) pal.bg else pal.muted,
                                            fontSize = 12.5.sp,
                                            fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal
                                        )
                                    }
                                }
                            }
                        }

                        // Archived Chats Row (when user archived one or more chats)
                        if (archivedCount > 0) {
                            item {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clickable { onOpenArchived() }
                                        .padding(horizontal = 22.dp, vertical = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    Icon(Icons.Default.Archive, null, tint = pal.muted, modifier = Modifier.size(20.dp))
                                    Spacer(Modifier.width(18.dp))
                                    Text(tr("بایگانی‌شده", "Archived"), color = pal.text, fontWeight = FontWeight.SemiBold, fontSize = 15.sp, modifier = Modifier.weight(1f))
                                    Text(archivedCount.toString(), color = pal.accent, fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold)
                                }
                            }
                        }

                        // Nearby Wi-Fi Banner
                        if (nearby.isNotEmpty()) {
                            item {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(horizontal = 16.dp, vertical = 4.dp)
                                        .clip(RoundedCornerShape(14.dp))
                                        .background(pal.okSoft)
                                        .bouncyClick { onOpenAddContact(1) }
                                        .padding(horizontal = 14.dp, vertical = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    Icon(Icons.Default.Wifi, null, tint = pal.accentEmph, modifier = Modifier.size(18.dp))
                                    Spacer(Modifier.width(10.dp))
                                    Text(
                                        tr("${nearby.size} دستگاه نزدیک در شبکهٔ محلی یافت شد — لمس برای اتصال", "${nearby.size} nearby device(s) found on Wi-Fi — tap to connect"),
                                        color = pal.accentEmph,
                                        fontSize = 12.5.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        modifier = Modifier.weight(1f)
                                    )
                                }
                            }
                        }

                        if (filtered.isEmpty()) {
                            item {
                                Column(
                                    modifier = Modifier.fillMaxWidth().padding(top = 72.dp, start = 28.dp, end = 28.dp),
                                    horizontalAlignment = Alignment.CenterHorizontally
                                ) {
                                    Box(modifier = Modifier.size(64.dp).clip(CircleShape).background(pal.card), contentAlignment = Alignment.Center) {
                                        Icon(Icons.AutoMirrored.Filled.Chat, null, tint = pal.muted, modifier = Modifier.size(28.dp))
                                    }
                                    Spacer(Modifier.height(14.dp))
                                    Text(tr("گفتگویی در این بخش وجود ندارد", "No chats in this section"), color = pal.text, fontWeight = FontWeight.SemiBold, fontSize = 15.5.sp)
                                    Spacer(Modifier.height(6.dp))
                                    Text(tr("برای شروع گفتگوی جدید روی دکمهٔ پایین صفحه بزنید.", "Tap the button below to start a new conversation."), color = pal.muted, fontSize = 13.sp, textAlign = TextAlign.Center)
                                }
                            }
                        } else {
                            items(filtered, key = { it.id }) { c ->
                                val last = store.getLastMessage(c.id)
                                val online = !c.isSelf && node.isPeerConnected(c.id)
                                val typing = !c.isSelf && node.isPeerTyping(c.id)
                                WdsChatListRow(
                                    pal = pal,
                                    contact = c,
                                    myDisplayName = store.me?.displayName,
                                    lastMsg = last,
                                    online = online,
                                    typing = typing,
                                    onClick = { onOpenChat(c.id) },
                                    onLongPress = {
                                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                        longPressedChat = c
                                    }
                                )
                            }
                        }
                        item { Spacer(Modifier.height(88.dp)) }
                    }
                }

                1 -> {
                    // 2026 WDS CALLS TAB (wa_10_calls)
                    val peers = activeContacts.filter { !it.isSelf }
                    val favs = peers.filter { it.favourite }
                    LazyColumn(modifier = Modifier.fillMaxSize().padding(pad)) {
                        item {
                            WaGreenCircleActionRow(pal, Icons.Default.AddIcCall, tr("شروع تماس صوتی جدید", "Start a new voice call"), tr("انتخاب مخاطب یا شناسهٔ دعوت", "Choose a contact or invite ID")) {
                                onOpenSelectContact()
                            }
                            Text(tr("علاقه‌مندی‌ها", "Favourites"), color = pal.text, fontSize = 14.5.sp, fontWeight = FontWeight.Bold, modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp))
                        }
                        if (favs.isEmpty()) {
                            item {
                                WaGreenCircleActionRow(pal, Icons.Default.Favorite, tr("افزودن به علاقه‌مندی‌ها", "Add to Favourites"), tr("با لمس طولانی روی هر گفتگو آن را به علاقه‌مندی‌ها اضافه کنید", "Long-press any chat to add it to Favourites")) {
                                    onSelectTab(0)
                                }
                            }
                        } else {
                            items(favs, key = { "fav_${it.id}" }) { c ->
                                WdsCallContactRow(pal, c, node.isPeerConnected(c.id), onOpenChat = { onOpenChat(c.id) }, onCall = { onStartCall(c) })
                            }
                        }
                        item {
                            Text(tr("مخاطبین برای تماس", "Contacts"), color = pal.text, fontSize = 14.5.sp, fontWeight = FontWeight.Bold, modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp))
                        }
                        if (peers.isEmpty()) {
                            item {
                                Text(tr("هنوز مخاطبی برای تماس اضافه نشده است.", "No contacts available for calls yet."), color = pal.muted, fontSize = 13.5.sp, modifier = Modifier.fillMaxWidth().padding(28.dp), textAlign = TextAlign.Center)
                            }
                        } else {
                            items(peers, key = { "call_${it.id}" }) { c ->
                                WdsCallContactRow(pal, c, node.isPeerConnected(c.id), onOpenChat = { onOpenChat(c.id) }, onCall = { onStartCall(c) })
                            }
                        }
                        item {
                            Row(
                                modifier = Modifier.fillMaxWidth().padding(vertical = 24.dp),
                                horizontalArrangement = Arrangement.Center,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Icon(Icons.Default.Lock, null, tint = pal.muted, modifier = Modifier.size(14.dp))
                                Spacer(Modifier.width(6.dp))
                                Text(tr("تماس‌های شخصی شما به‌صورت سرتاسری رمزنگاری شده‌اند", "Your personal calls are end-to-end encrypted"), color = pal.muted, fontSize = 12.sp)
                            }
                        }
                    }
                }

                2 -> {
                    // 2026 WDS CONTACTS TAB with real online count + last seen
                    val peers = activeContacts.filter { !it.isSelf && it.chatType == "dm" }
                        .sortedWith(compareByDescending<ContactRecord> { node.isPeerConnected(it.id) }.thenBy { it.name.lowercase() })
                    val onlineCount = peers.count { node.isPeerConnected(it.id) }
                    LazyColumn(modifier = Modifier.fillMaxSize().padding(pad)) {
                        item {
                            WaGreenCircleActionRow(
                                pal = pal,
                                icon = Icons.Default.PersonAdd,
                                title = tr("مخاطب جدید", "New Contact"),
                                subtitle = tr("شناسهٔ کوتاه، اسکن QR یا نغمهٔ صوتی", "Short ID, QR scan, or acoustic chime"),
                                trailingIcon = Icons.Default.QrCodeScanner,
                                onTrailingClick = onOpenQrScanner
                            ) { onOpenAddContact(0) }
                            WaGreenCircleActionRow(
                                pal = pal,
                                icon = Icons.Default.Wifi,
                                title = tr("دستگاه‌های نزدیک در شبکهٔ محلی", "Nearby Devices on Wi-Fi"),
                                subtitle = if (nearby.isEmpty()) tr("جستجوی خودکار در شبکهٔ محلی", "Automatic local network discovery") else tr("${nearby.size} دستگاه آمادهٔ اتصال", "${nearby.size} device(s) ready to connect")
                            ) { onOpenAddContact(1) }
                            Row(
                                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(tr("مخاطبین در سوتو", "Contacts on Sotto"), color = pal.muted, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                                if (onlineCount > 0) {
                                    Box(
                                        modifier = Modifier
                                            .clip(RoundedCornerShape(999.dp))
                                            .background(pal.okSoft)
                                            .padding(horizontal = 10.dp, vertical = 3.dp)
                                    ) {
                                        Text(tr("$onlineCount آنلاین", "$onlineCount online"), color = pal.ok, fontSize = 11.5.sp, fontWeight = FontWeight.Bold)
                                    }
                                }
                            }
                        }
                        if (peers.isEmpty()) {
                            item {
                                Text(tr("هنوز مخاطبی اضافه نشده است.", "No contacts added yet."), color = pal.muted, fontSize = 14.sp, modifier = Modifier.fillMaxWidth().padding(32.dp), textAlign = TextAlign.Center)
                            }
                        } else {
                            items(peers, key = { it.id }) { c ->
                                val online = node.isPeerConnected(c.id)
                                val lang = LocalAppLang.current
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .combinedClickable(
                                            onClick = { onOpenChat(c.id) },
                                            onLongClick = {
                                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                                longPressedChat = c
                                            }
                                        )
                                        .padding(horizontal = 16.dp, vertical = 11.dp),
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    WaAvatar(pal, c.id, c.name, 49.dp, c.avatarB64, false, online)
                                    Spacer(Modifier.width(14.dp))
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(c.name, color = pal.text, fontWeight = FontWeight.SemiBold, fontSize = 15.5.sp)
                                        Text(
                                            if (online) tr("آنلاین", "Online") else formatLastSeen(c.lastSeen, lang),
                                            color = if (online) pal.ok else pal.muted,
                                            fontSize = 13.sp,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis
                                        )
                                    }
                                }
                            }
                        }
                        item { Spacer(Modifier.height(88.dp)) }
                    }
                }

                else -> {
                    // EXACT 2026 WDS UNIFIED "YOU / SETTINGS" HUB (wa_08_settings)
                    val me = store.me
                    val myId = if (me != null) Pc3Engine.toHex(me.pubKey) else ""
                    val isConnected = node.relay.connectedCount > 0 || node.isBridgeConnected
                    Column(
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(pad)
                            .verticalScroll(rememberScrollState())
                    ) {
                        // Settings Search Pill
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 16.dp, vertical = 6.dp)
                                .height(42.dp)
                                .clip(RoundedCornerShape(999.dp))
                                .background(pal.card)
                                .padding(horizontal = 14.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Icon(Icons.Default.Search, null, tint = pal.muted, modifier = Modifier.size(19.dp))
                            Spacer(Modifier.width(10.dp))
                            BasicTextField(
                                value = settingsQuery,
                                onValueChange = { settingsQuery = it },
                                singleLine = true,
                                textStyle = TextStyle(color = pal.text, fontSize = 14.sp, fontFamily = VazirmatnFamily),
                                cursorBrush = SolidColor(pal.accent),
                                modifier = Modifier.weight(1f),
                                decorationBox = { inner ->
                                    if (settingsQuery.isEmpty()) Text(tr("جست و جو در تنظیمات", "Search settings"), color = pal.muted, fontSize = 14.sp)
                                    inner()
                                }
                            )
                        }

                        // Centered 116dp Hero Avatar + Floating Thought Bubble Pill (exact match to wa_08_settings!)
                        Column(
                            modifier = Modifier.fillMaxWidth().padding(top = 14.dp, bottom = 18.dp),
                            horizontalAlignment = Alignment.CenterHorizontally
                        ) {
                            Box(
                                modifier = Modifier
                                    .shadow(6.dp, RoundedCornerShape(999.dp))
                                    .clip(RoundedCornerShape(999.dp))
                                    .background(pal.surface)
                                    .border(1.dp, pal.border, RoundedCornerShape(999.dp))
                                    .bouncyClick { onOpenMyProfile() }
                                    .padding(horizontal = 16.dp, vertical = 7.dp)
                            ) {
                                Text(
                                    text = store.prefs.bio.ifBlank { tr("وضعیت یا یادداشت کوتاه...", "Add a short status...") },
                                    color = pal.muted,
                                    fontSize = 12.5.sp,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                            Spacer(Modifier.height(6.dp))
                            Box(modifier = Modifier.bouncyClick { onOpenMyProfile() }) {
                                WaAvatar(pal, myId, me?.displayName ?: tr("من", "Me"), 114.dp, store.prefs.avatarB64)
                                Box(
                                    modifier = Modifier
                                        .align(Alignment.BottomStart)
                                        .size(34.dp)
                                        .shadow(4.dp, CircleShape)
                                        .clip(CircleShape)
                                        .background(pal.accent)
                                        .clickable { onOpenAddContact(0) },
                                    contentAlignment = Alignment.Center
                                ) {
                                    Icon(Icons.Default.QrCode, "کد QR من", tint = Color.White, modifier = Modifier.size(18.dp))
                                }
                            }
                        }

                        val q = settingsQuery.trim()
                        val curLang = LocalAppLang.current
                        val curThemeTitle = localizedThemeTitle(pal.id, curLang)
                        val settingsItems = listOf(
                            Triple(Icons.Default.AccountCircle, tr("پروفایل", "Profile") to tr("نام، تصویر پروفایل، وضعیت و شناسهٔ دعوت", "Name, profile photo, status, and invite ID"), onOpenMyProfile),
                            Triple(Icons.Default.Key, tr("حساب و اتصال", "Account & Connection") to (if (isConnected) tr("متصل — مدیریت مسیرهای ارتباطی و گرهٔ شخصی", "Connected — manage routes and personal bridge") else tr("تنظیمات اتصال مستقیم و بلوتوث آفلاین", "Direct connection and offline Bluetooth settings")), onOpenNetwork),
                            Triple(Icons.Default.Lock, tr("حریم خصوصی", "Privacy") to tr("قفل برنامه با رمز عبور و جستجوی اطراف با تکان دادن", "App passcode lock and shake-to-discover"), onOpenPrivacy),
                            Triple(Icons.AutoMirrored.Filled.Chat, tr("گفتگوها و زبان", "Chats & Language") to tr("پوستهٔ $curThemeTitle، زبان برنامه و چیدمان پیام‌ها", "$curThemeTitle theme, app language, and message layout"), onOpenAppearance),
                            Triple(Icons.Default.Star, tr("پیام‌های ستاره‌دار", "Starred Messages") to tr("مشاهدهٔ پیام‌های نشان‌شده در همهٔ گفتگوها", "View starred messages across all chats"), onOpenStarred),
                            Triple(Icons.AutoMirrored.Filled.HelpOutline, tr("دربارهٔ برنامه", "About App") to tr("معرفی کوتاه، مخزن گیت‌هاب و حمایت", "Overview, GitHub repository, and support"), onOpenAbout)
                        )
                        settingsItems.filter { q.isEmpty() || it.second.first.contains(q) || it.second.second.contains(q) }
                            .forEach { (icon, labels, action) ->
                                WaSettingsRow(pal, icon, labels.first, labels.second, action)
                            }
                        Spacer(Modifier.height(32.dp))
                    }
                }
            }
        }

        // BUBBLY 2026 WDS TOP-LEFT (END IN RTL) 3-DOT FLOATING MENU CARD!
        if (topMenuOpen) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { topMenuOpen = false }
                    .statusBarsPadding()
                    .padding(top = 52.dp, end = 14.dp, start = 14.dp),
                contentAlignment = Alignment.TopEnd
            ) {
                BubblyPopoverBox(origin = TransformOrigin(0f, 0f), initialOffsetY = -12f) {
                    Column(
                        modifier = Modifier
                            .width(205.dp)
                            .shadow(16.dp, RoundedCornerShape(16.dp))
                            .clip(RoundedCornerShape(16.dp))
                            .background(pal.surface)
                            .border(1.dp, pal.border, RoundedCornerShape(16.dp))
                            .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) {}
                            .padding(vertical = 4.dp)
                    ) {
                        WdsContextMenuItem(pal, Icons.Default.PersonAdd, tr("مخاطب جدید", "New Contact")) { topMenuOpen = false; onOpenAddContact(0) }
                        WdsContextMenuItem(pal, Icons.Default.Star, tr("پیام‌های ستاره‌دار", "Starred Messages")) { topMenuOpen = false; onOpenStarred() }
                        if (archivedCount > 0) {
                            WdsContextMenuItem(pal, Icons.Default.Archive, tr("گفتگوهای بایگانی‌شده", "Archived Chats")) { topMenuOpen = false; onOpenArchived() }
                        }
                        HorizontalDivider(color = pal.border, thickness = 0.6.dp, modifier = Modifier.padding(vertical = 3.dp, horizontal = 8.dp))
                        WdsContextMenuItem(pal, Icons.Default.Settings, tr("تنظیمات", "Settings")) { topMenuOpen = false; onSelectTab(3) }
                    }
                }
            }
        }

        // BUBBLY 2026 WDS LONG-PRESS CHAT ROW CONTEXT MENU OVERLAY (Mobile replacement for right-click!)
        longPressedChat?.let { target ->
            val last = remember(target.id, tick) { store.getLastMessage(target.id) }
            val online = remember(target.id, tick) { !target.isSelf && node.isPeerConnected(target.id) }
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(Color.Black.copy(alpha = 0.48f))
                    .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { longPressedChat = null }
                    .padding(horizontal = 20.dp),
                contentAlignment = Alignment.Center
            ) {
                BubblyPopoverBox(origin = TransformOrigin(0.5f, 0.35f), initialOffsetY = 16f) {
                    Column(
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                        horizontalAlignment = Alignment.Start,
                        modifier = Modifier.clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) {}
                    ) {
                        // Elevated Focused Chat Row Pill
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .shadow(12.dp, RoundedCornerShape(18.dp))
                                .clip(RoundedCornerShape(18.dp))
                                .background(pal.bg)
                        ) {
                            WdsChatListRow(
                                pal = pal,
                                contact = target,
                                myDisplayName = store.me?.displayName,
                                lastMsg = last,
                                online = online,
                                typing = false,
                                onClick = { val id = target.id; longPressedChat = null; onOpenChat(id) },
                                onLongPress = {}
                            )
                        }

                        // Exact 2026 WDS 16dp Rounded Context Card (matching wa_02_chat_rc!)
                        Column(
                            modifier = Modifier
                                .width(232.dp)
                                .shadow(18.dp, RoundedCornerShape(16.dp))
                                .clip(RoundedCornerShape(16.dp))
                                .background(pal.surface)
                                .border(1.dp, pal.border, RoundedCornerShape(16.dp))
                                .padding(vertical = 4.dp)
                        ) {
                            WdsContextMenuItem(
                                pal,
                                Icons.AutoMirrored.Filled.Chat,
                                tr("ارسال پیام", "Message")
                            ) {
                                val id = target.id
                                longPressedChat = null
                                onOpenChat(id)
                            }
                            if (!target.isSelf && target.chatType == "dm") {
                                WdsContextMenuItem(
                                    pal,
                                    Icons.Default.Call,
                                    tr("تماس صوتی", "Voice call")
                                ) {
                                    val t = target
                                    longPressedChat = null
                                    onStartCall(t)
                                }
                            }
                            HorizontalDivider(color = pal.border, thickness = 0.6.dp, modifier = Modifier.padding(vertical = 3.dp, horizontal = 8.dp))
                            if (!target.isSelf) {
                                WdsContextMenuItem(
                                    pal,
                                    Icons.Default.Archive,
                                    if (target.archived) tr("خروج از بایگانی", "Unarchive chat") else tr("بایگانی گفتگو", "Archive chat")
                                ) {
                                    store.toggleContactArchived(target.id)
                                    longPressedChat = null
                                    onRefresh()
                                }
                            }
                            WdsContextMenuItem(
                                pal,
                                Icons.Default.PushPin,
                                if (target.pinned) tr("برداشتن سنجاق", "Unpin chat") else tr("سنجاق گفتگو", "Pin chat")
                            ) {
                                store.toggleContactPin(target.id)
                                longPressedChat = null
                                onRefresh()
                            }
                            if (!target.isSelf) {
                                WdsContextMenuItem(
                                    pal,
                                    Icons.Default.MarkChatUnread,
                                    if (target.unread > 0) tr("علامت به عنوان خوانده‌شده", "Mark as read") else tr("علامت به عنوان خوانده‌نشده", "Mark as unread")
                                ) {
                                    store.toggleContactUnread(target.id)
                                    longPressedChat = null
                                    onRefresh()
                                }
                                WdsContextMenuItem(
                                    pal,
                                    if (target.favourite) Icons.Default.Favorite else Icons.Default.FavoriteBorder,
                                    if (target.favourite) tr("حذف از علاقه‌مندی‌ها", "Remove from Favourites") else tr("افزودن به علاقه‌مندی‌ها", "Add to Favourites")
                                ) {
                                    store.toggleContactFavourite(target.id)
                                    longPressedChat = null
                                    onRefresh()
                                }
                                WdsContextMenuItem(
                                    pal,
                                    if (target.muted) Icons.Default.NotificationsActive else Icons.Default.NotificationsOff,
                                    if (target.muted) tr("فعال کردن اعلان‌ها", "Unmute notifications") else tr("بی‌صدا کردن اعلان‌ها", "Mute notifications")
                                ) {
                                    store.toggleContactMute(target.id)
                                    longPressedChat = null
                                    onRefresh()
                                }
                            }
                            HorizontalDivider(color = pal.border, thickness = 0.6.dp, modifier = Modifier.padding(vertical = 3.dp, horizontal = 8.dp))
                            WdsContextMenuItem(pal, Icons.Default.RemoveCircleOutline, tr("پاک کردن گفتگو", "Clear chat")) {
                                val t = target
                                longPressedChat = null
                                onClearChat(t)
                            }
                            if (!target.isSelf) {
                                WdsContextMenuItem(pal, Icons.Default.Delete, tr("حذف گفتگو", "Delete chat"), isDanger = true) {
                                    val t = target
                                    longPressedChat = null
                                    onDeleteContact(t)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun WdsChatListRow(
    pal: SottoPalette,
    contact: ContactRecord,
    myDisplayName: String? = null,
    lastMsg: MessageRecord?,
    online: Boolean,
    typing: Boolean,
    onClick: () -> Unit,
    onLongPress: () -> Unit
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .height(74.dp)
            .combinedClickable(onClick = onClick, onLongClick = onLongPress)
            .padding(horizontal = 16.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        val lang = LocalAppLang.current
        val shownName = displayContactName(contact, myDisplayName, lang)
        WaAvatar(pal, contact.id, shownName, 50.dp, contact.avatarB64, contact.isSelf, online)
        Spacer(Modifier.width(14.dp))
        Column(modifier = Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    text = shownName,
                    color = pal.text,
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 16.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f)
                )
                if (lastMsg != null) {
                    Text(
                        text = formatChatListTime(lastMsg.timestamp, lang),
                        color = if (contact.unread > 0) pal.accent else pal.muted,
                        fontSize = 12.sp,
                        fontWeight = if (contact.unread > 0) FontWeight.SemiBold else FontWeight.Normal
                    )
                }
            }
            Spacer(Modifier.height(3.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (typing) {
                    Text(tr("در حال نوشتن...", "Typing..."), color = pal.accent, fontSize = 13.5.sp, fontWeight = FontWeight.Medium, modifier = Modifier.weight(1f))
                } else {
                    if (lastMsg != null && lastMsg.fromMe && !lastMsg.deleted) {
                        WaTickIcon(lastMsg.delivered, lastMsg.acked, lastMsg.read, pal, 16.dp)
                        Spacer(Modifier.width(4.dp))
                    }
                    val preview = when {
                        lastMsg == null -> if (contact.isSelf) tr("پیام به خودتان", "Message yourself") else tr("برای شروع گفتگو لمس کنید", "Tap to start chatting")
                        lastMsg.deleted -> tr("این پیام حذف شد", "This message was deleted")
                        lastMsg.kind == "image" -> tr("📷 تصویر", "📷 Photo")
                        lastMsg.kind == "voice" -> tr("🎤 پیام صوتی (${lastMsg.durationSec.coerceAtLeast(1)} ثانیه)", "🎤 Voice message (${lastMsg.durationSec.coerceAtLeast(1)}s)")
                        lastMsg.kind == "file" -> "📎 ${lastMsg.fileName}"
                        else -> lastMsg.body
                    }
                    Text(
                        text = preview,
                        color = pal.muted,
                        fontSize = 13.5.sp,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f)
                    )
                }
                if (contact.favourite) {
                    Icon(Icons.Default.Favorite, null, tint = pal.muted.copy(alpha = 0.7f), modifier = Modifier.size(14.dp))
                    Spacer(Modifier.width(4.dp))
                }
                if (contact.muted) {
                    Icon(Icons.Default.NotificationsOff, null, tint = pal.muted, modifier = Modifier.size(15.dp))
                    Spacer(Modifier.width(4.dp))
                }
                if (contact.pinned && !contact.isSelf) {
                    Icon(Icons.Default.PushPin, null, tint = pal.muted, modifier = Modifier.size(15.dp))
                    Spacer(Modifier.width(4.dp))
                }
                if (contact.unread > 0) {
                    Box(
                        modifier = Modifier
                            .defaultMinSize(minWidth = 21.dp, minHeight = 21.dp)
                            .clip(CircleShape)
                            .background(pal.accent)
                            .padding(horizontal = 6.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Text(
                            contact.unread.toString(),
                            color = if (pal.isDark) Color(0xFF0A1014) else Color.White,
                            fontSize = 11.5.sp,
                            fontWeight = FontWeight.Bold
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun WdsCallContactRow(
    pal: SottoPalette,
    contact: ContactRecord,
    online: Boolean,
    onOpenChat: () -> Unit,
    onCall: () -> Unit
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onOpenChat)
            .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        WaAvatar(pal, contact.id, contact.name, 48.dp, contact.avatarB64, false, online)
        Spacer(Modifier.width(14.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(contact.name, color = pal.text, fontWeight = FontWeight.SemiBold, fontSize = 15.5.sp)
            Text(if (online) tr("آنلاین — آمادهٔ تماس صوتی", "Online — ready for voice call") else tr("تماس صوتی سرتاسری رمزنگاری‌شده", "End-to-end encrypted voice call"), color = if (online) pal.ok else pal.muted, fontSize = 12.5.sp)
        }
        IconButton(onClick = onCall) {
            Icon(Icons.Default.Call, "تماس", tint = pal.accent, modifier = Modifier.size(22.dp))
        }
    }
}

@Composable
private fun WaBottomTab(pal: SottoPalette, icon: ImageVector, label: String, active: Boolean, badge: Int, onClick: () -> Unit) {
    val pillScale by animateFloatAsState(
        targetValue = if (active) 1f else 0.75f,
        animationSpec = spring(dampingRatio = Spring.DampingRatioMediumBouncy, stiffness = Spring.StiffnessMediumLow),
        label = "tab-pill"
    )
    Column(
        modifier = Modifier
            .clip(RoundedCornerShape(14.dp))
            .bouncyClick(pressedScale = 0.92f, onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 3.dp),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Box(contentAlignment = Alignment.Center) {
            Box(
                modifier = Modifier
                    .width(56.dp)
                    .height(30.dp)
                    .graphicsLayer { scaleX = pillScale }
                    .clip(RoundedCornerShape(15.dp))
                    .background(if (active) pal.accentSoft else Color.Transparent)
            )
            Icon(icon, label, tint = if (active) pal.accentEmph else pal.muted, modifier = Modifier.size(22.dp))
            if (badge > 0) {
                Box(
                    modifier = Modifier
                        .align(Alignment.TopEnd)
                        .offset(x = (-5).dp, y = (-2).dp)
                        .defaultMinSize(minWidth = 17.dp, minHeight = 17.dp)
                        .clip(CircleShape)
                        .background(pal.accent)
                        .padding(horizontal = 4.dp),
                    contentAlignment = Alignment.Center
                ) {
                    Text(
                        if (badge > 99) "99+" else badge.toString(),
                        color = if (pal.isDark) Color(0xFF0A1014) else Color.White,
                        fontSize = 10.sp,
                        fontWeight = FontWeight.Bold
                    )
                }
            }
        }
        Spacer(Modifier.height(2.dp))
        Text(label, color = if (active) pal.text else pal.muted, fontSize = 11.5.sp, fontWeight = if (active) FontWeight.Bold else FontWeight.Medium)
    }
}

@Composable
private fun WaGreenCircleActionRow(
    pal: SottoPalette,
    icon: ImageVector,
    title: String,
    subtitle: String? = null,
    trailingIcon: ImageVector? = null,
    onTrailingClick: (() -> Unit)? = null,
    onClick: () -> Unit
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(modifier = Modifier.size(48.dp).clip(CircleShape).background(pal.accent), contentAlignment = Alignment.Center) {
            Icon(icon, null, tint = Color.White, modifier = Modifier.size(23.dp))
        }
        Spacer(Modifier.width(14.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(title, color = pal.text, fontWeight = FontWeight.SemiBold, fontSize = 15.5.sp)
            if (!subtitle.isNullOrBlank()) {
                Text(subtitle, color = pal.muted, fontSize = 12.5.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        if (trailingIcon != null && onTrailingClick != null) {
            IconButton(onClick = onTrailingClick) {
                Icon(trailingIcon, null, tint = pal.muted, modifier = Modifier.size(22.dp))
            }
        }
    }
}

@Composable
private fun WaSettingsRow(pal: SottoPalette, icon: ImageVector, title: String, subtitle: String, onClick: () -> Unit) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 22.dp, vertical = 15.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(icon, null, tint = pal.muted, modifier = Modifier.size(24.dp))
        Spacer(Modifier.width(20.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(title, color = pal.text, fontSize = 15.5.sp, fontWeight = FontWeight.Medium)
            Spacer(Modifier.height(2.dp))
            Text(subtitle, color = pal.muted, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

/* ==================== ARCHIVED CHATS SCREEN ==================== */

@Composable
private fun SottoArchivedScreen(
    pal: SottoPalette,
    store: LocalStore,
    node: PeerNode,
    tick: Int,
    onBack: () -> Unit,
    onOpenChat: (String) -> Unit,
    onUnarchive: (String) -> Unit
) {
    val archived = remember(tick) { store.contacts.filter { it.archived && !it.isSelf } }
    Column(modifier = Modifier.fillMaxSize().background(pal.bg)) {
        Row(
            modifier = Modifier.fillMaxWidth().background(pal.header).statusBarsPadding().height(60.dp).padding(horizontal = 6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "بازگشت", tint = pal.headerText) }
            Text(tr("گفتگوهای بایگانی‌شده", "Archived Chats"), color = pal.headerText, fontSize = 18.sp, fontWeight = FontWeight.Bold)
        }
        HorizontalDivider(color = pal.border, thickness = 0.6.dp)
        if (archived.isEmpty()) {
            Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Text(tr("گفتگوی بایگانی‌شده‌ای وجود ندارد", "No archived chats"), color = pal.muted, fontSize = 14.5.sp)
            }
        } else {
            LazyColumn(modifier = Modifier.fillMaxSize().navigationBarsPadding()) {
                items(archived, key = { it.id }) { c ->
                    Row(
                        modifier = Modifier.fillMaxWidth().clickable { onOpenChat(c.id) }.padding(horizontal = 16.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        WaAvatar(pal, c.id, c.name, 49.dp, c.avatarB64, false, node.isPeerConnected(c.id))
                        Spacer(Modifier.width(14.dp))
                        Column(modifier = Modifier.weight(1f)) {
                            Text(c.name, color = pal.text, fontWeight = FontWeight.SemiBold, fontSize = 15.5.sp)
                            Text(store.getLastMessage(c.id)?.body ?: tr("بایگانی‌شده", "Archived"), color = pal.muted, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                        TextButton(onClick = { onUnarchive(c.id) }) {
                            Text(tr("خروج از بایگانی", "Unarchive"), color = pal.accent, fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold)
                        }
                    }
                }
            }
        }
    }
}

/* ==================== EXACT 2026 WDS "NEW CHAT / SELECT CONTACT" SCREEN (wa_03_new_chat) ==================== */

@Composable
private fun SottoSelectContactScreen(
    pal: SottoPalette,
    store: LocalStore,
    node: PeerNode,
    tick: Int,
    onBack: () -> Unit,
    onSelectContact: (String) -> Unit,
    onAddNewContact: () -> Unit,
    onOpenNearby: () -> Unit,
    onScanQr: () -> Unit
) {
    var q by remember { mutableStateOf("") }
    var createType by remember { mutableStateOf<String?>(null) } // "group" or "channel"
    var createName by remember { mutableStateOf("") }
    val peers = remember(tick, q) {
        store.contacts.filter { !it.isSelf && it.chatType == "dm" && (q.isBlank() || it.name.contains(q.trim(), ignoreCase = true)) }
            .sortedBy { it.name.lowercase() }
    }
    val selfContact = remember(tick) { store.contacts.firstOrNull { it.isSelf } }

    Box(modifier = Modifier.fillMaxSize().background(pal.bg)) {
    Column(modifier = Modifier.fillMaxSize().background(pal.bg)) {
        // Header: ← گفتگوی جدید
        Row(
            modifier = Modifier.fillMaxWidth().background(pal.header).statusBarsPadding().height(60.dp).padding(horizontal = 6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            IconButton(onClick = onBack) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, "بازگشت", tint = pal.headerText)
            }
            Text(tr("گفتگوی جدید", "New Chat"), color = pal.headerText, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
            IconButton(onClick = onScanQr) {
                Icon(Icons.Default.QrCodeScanner, "اسکن QR", tint = pal.headerText)
            }
        }

        // Focused Green-Outlined Search Pill (exact match to wa_03_new_chat!)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 6.dp)
                .height(42.dp)
                .clip(RoundedCornerShape(999.dp))
                .background(pal.bg)
                .border(1.4.dp, pal.accent, RoundedCornerShape(999.dp))
                .padding(horizontal = 14.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Icon(Icons.Default.Search, null, tint = pal.muted, modifier = Modifier.size(19.dp))
            Spacer(Modifier.width(10.dp))
            BasicTextField(
                value = q,
                onValueChange = { q = it },
                singleLine = true,
                textStyle = TextStyle(color = pal.text, fontSize = 14.sp, fontFamily = VazirmatnFamily),
                cursorBrush = SolidColor(pal.accent),
                modifier = Modifier.weight(1f),
                decorationBox = { inner ->
                    if (q.isEmpty()) Text(tr("جست و جو در مخاطبین", "Search contacts"), color = pal.muted, fontSize = 14.sp)
                    inner()
                }
            )
            if (q.isNotEmpty()) {
                Icon(Icons.Default.Close, "پاک", tint = pal.muted, modifier = Modifier.size(18.dp).clickable { q = "" })
            }
        }

        LazyColumn(modifier = Modifier.fillMaxSize().navigationBarsPadding()) {
            item {
                WaGreenCircleActionRow(pal, Icons.Default.PersonAdd, tr("مخاطب جدید", "New Contact"), trailingIcon = Icons.Default.QrCode, onTrailingClick = onScanQr) {
                    onAddNewContact()
                }
                WaGreenCircleActionRow(pal, Icons.Default.Wifi, tr("دستگاه‌های نزدیک در شبکهٔ محلی", "Nearby Devices on Wi-Fi")) {
                    onOpenNearby()
                }
                if (selfContact != null) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { onSelectContact(selfContact.id) }
                            .padding(horizontal = 16.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        WaAvatar(pal, selfContact.id, store.me?.displayName ?: tr("من", "Me"), 49.dp, store.prefs.avatarB64, true, false)
                        Spacer(Modifier.width(14.dp))
                        Column(modifier = Modifier.weight(1f)) {
                            Text(tr("${store.me?.displayName ?: "یادداشت‌های من"} (شما)", "${store.me?.displayName ?: "Saved Messages"} (You)"), color = pal.text, fontWeight = FontWeight.SemiBold, fontSize = 15.5.sp)
                            Text(tr("پیام به خودتان", "Message yourself"), color = pal.muted, fontSize = 13.sp)
                        }
                    }
                }
                Text(tr("مخاطبین در سوتو", "Contacts on Sotto"), color = pal.muted, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp))
            }
            if (peers.isEmpty()) {
                item {
                    Column(modifier = Modifier.fillMaxWidth().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                        Text(tr("مخاطبی یافت نشد", "No contacts found"), color = pal.muted, fontSize = 14.sp)
                        Spacer(Modifier.height(12.dp))
                        Button(onClick = onAddNewContact, colors = ButtonDefaults.buttonColors(containerColor = pal.accent), shape = RoundedCornerShape(24.dp)) {
                            Text(tr("افزودن مخاطب جدید", "Add New Contact"), color = Color.White, fontWeight = FontWeight.Bold)
                        }
                    }
                }
            } else {
                items(peers, key = { it.id }) { c ->
                    val online = node.isPeerConnected(c.id)
                    val lang = LocalAppLang.current
                    Row(
                        modifier = Modifier.fillMaxWidth().clickable { onSelectContact(c.id) }.padding(horizontal = 16.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        WaAvatar(pal, c.id, c.name, 49.dp, c.avatarB64, false, online)
                        Spacer(Modifier.width(14.dp))
                        Column(modifier = Modifier.weight(1f)) {
                            Text(c.name, color = pal.text, fontWeight = FontWeight.SemiBold, fontSize = 15.5.sp)
                            Text(if (online) tr("آنلاین", "Online") else formatLastSeen(c.lastSeen, lang), color = if (online) pal.ok else pal.muted, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                }
            }
        }
    }
    createType?.let { cType ->
        Box(
            modifier = Modifier
                .fillMaxSize()
                .background(Color.Black.copy(alpha = 0.45f))
                .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { createType = null }
                .padding(horizontal = 28.dp),
            contentAlignment = Alignment.Center
        ) {
            BubblyPopoverBox(origin = TransformOrigin(0.5f, 0.5f), initialOffsetY = 14f) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .shadow(18.dp, RoundedCornerShape(24.dp))
                        .clip(RoundedCornerShape(24.dp))
                        .background(pal.surface)
                        .border(1.dp, pal.border, RoundedCornerShape(24.dp))
                        .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) {}
                        .padding(24.dp)
                ) {
                    Text(
                        if (cType == "channel") tr("ایجاد کانال جدید", "Create New Channel") else tr("ایجاد گروه جدید", "Create New Group"),
                        color = pal.text, fontSize = 18.sp, fontWeight = FontWeight.Bold
                    )
                    Spacer(Modifier.height(12.dp))
                    OutlinedTextField(
                        value = createName,
                        onValueChange = { createName = it },
                        singleLine = true,
                        placeholder = { Text(if (cType == "channel") tr("نام کانال...", "Channel name...") else tr("نام گروه...", "Group name...")) },
                        shape = RoundedCornerShape(14.dp),
                        modifier = Modifier.fillMaxWidth()
                    )
                    Spacer(Modifier.height(18.dp))
                    Button(
                        onClick = {
                            val created = store.createLocalGroupOrChannel(createName, cType)
                            createType = null
                            onSelectContact(created.id)
                        },
                        colors = ButtonDefaults.buttonColors(containerColor = pal.accent),
                        shape = RoundedCornerShape(24.dp),
                        modifier = Modifier.fillMaxWidth().height(44.dp)
                    ) {
                        Text(tr("ایجاد", "Create"), color = Color.White, fontWeight = FontWeight.Bold)
                    }
                    Spacer(Modifier.height(4.dp))
                    TextButton(onClick = { createType = null }, modifier = Modifier.fillMaxWidth()) {
                        Text(tr("انصراف", "Cancel"), color = pal.muted)
                    }
                }
            }
        }
    }
    }
}

/* ==================== SOTTO CHAT SCREEN ==================== */

@Composable
private fun SottoChatScreen(
    pal: SottoPalette,
    store: LocalStore,
    node: PeerNode,
    audio: AndroidAudio,
    contact: ContactRecord,
    tick: Int,
    onBack: () -> Unit,
    onOpenProfile: () -> Unit,
    onStartCall: () -> Unit,
    onForward: (MessageRecord) -> Unit,
    onClearChat: () -> Unit,
    onDeleteContact: () -> Unit,
    onOpenAppearance: () -> Unit,
    onOpenAddContact: () -> Unit,
    onPickFile: () -> Unit,
    onPickBytes: (String, (ByteArray) -> Unit) -> Unit,
    onCaptureCameraPhoto: ((ByteArray) -> Unit) -> Unit,
    onOpenPhotoEditor: (ByteArray, MessageRecord?) -> Unit,
    onRequestMicPermission: ((Boolean) -> Unit) -> Unit,
    onOpenImage: (String) -> Unit,
    onRefresh: () -> Unit
) {
    val ctx = LocalContext.current
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()

    var inChatSearchOpen by remember { mutableStateOf(false) }
    var inChatSearch by remember { mutableStateOf("") }

    // Item 22: Never render deleted placeholders
    val allMessages = remember(contact.id, tick) { store.getMessages(contact.id).filter { !it.deleted } }
    val pinnedMsg = remember(allMessages) { allMessages.lastOrNull { it.pinned && !it.deleted } }
    val messages = remember(allMessages, inChatSearch) {
        val q = inChatSearch.trim().lowercase()
        if (q.isEmpty()) allMessages else allMessages.filter { it.body.lowercase().contains(q) || it.fileName.lowercase().contains(q) }
    }
    val online = remember(contact.id, tick) { !contact.isSelf && node.isPeerConnected(contact.id) }
    val typing = remember(contact.id, tick) { !contact.isSelf && node.isPeerTyping(contact.id) }
    // Item 11: Open directly at the bottom on frame 1 (no jump from top to bottom)
    val listState = rememberLazyListState(initialFirstVisibleItemIndex = allMessages.size.coerceAtLeast(0))

    // Items 8, 9, 20: Clear unread & notification when entering or leaving this chat
    DisposableEffect(contact.id) {
        clearUnreadCount(store, contact.id)
        ir.sotto.messenger.SottoRuntime.cancelPeerNotification(contact.id)
        onDispose {
            clearUnreadCount(store, contact.id)
            ir.sotto.messenger.SottoRuntime.cancelPeerNotification(contact.id)
        }
    }

    var inputText by remember { mutableStateOf("") }
    var headerMenuOpen by remember { mutableStateOf(false) }
    var attachMenuOpen by remember { mutableStateOf(false) }
    var emojiStripOpen by remember { mutableStateOf(false) }

    // Long-press Message Context Overlay & Multi-Select (Item 7) & Reply Jump Highlight (Item 4)
    var selectedMsg by remember { mutableStateOf<MessageRecord?>(null) }
    val multiSelectIds = remember(contact.id) { mutableStateListOf<String>() }
    val isMultiSelect = multiSelectIds.isNotEmpty()
    var highlightedMsgId by remember { mutableStateOf<String?>(null) }
    var extraEmojisOpen by remember { mutableStateOf(false) }
    var deleteDialogMsg by remember { mutableStateOf<MessageRecord?>(null) }
    var replyingTo by remember { mutableStateOf<MessageRecord?>(null) }
    var editingMsg by remember { mutableStateOf<MessageRecord?>(null) }

    LaunchedEffect(highlightedMsgId) {
        if (highlightedMsgId != null) {
            delay(1500)
            highlightedMsgId = null
        }
    }

    // Hold-to-Record + Slide-Up-to-Lock + Slide-to-Cancel Voice state
    var holdingVoice by remember { mutableStateOf(false) }
    var voiceLocked by remember { mutableStateOf(false) }
    var voiceDragCancel by remember { mutableStateOf(false) }
    var lockDragProgress by remember { mutableFloatStateOf(0f) }
    var recSec by remember { mutableIntStateOf(0) }

    // Voice Playback state (with live scrubbing/seeking!)
    var playingMsgId by remember { mutableStateOf<String?>(null) }
    var playProgress by remember { mutableFloatStateOf(0f) }

    // Track known IDs so newly arrived/sent messages play the bubbly entrance pop!
    val seenMsgIds = remember(contact.id) {
        mutableStateMapOf<String, Boolean>().apply { allMessages.forEach { put(it.id, true) } }
    }

    val showScrollDown by remember {
        derivedStateOf {
            val lastVis = listState.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: 0
            messages.size > 4 && lastVis < messages.size - 1
        }
    }

    BackHandler(enabled = isMultiSelect || selectedMsg != null || attachMenuOpen || headerMenuOpen || emojiStripOpen || inChatSearchOpen) {
        when {
            isMultiSelect -> multiSelectIds.clear()
            selectedMsg != null -> { selectedMsg = null; extraEmojisOpen = false }
            attachMenuOpen -> attachMenuOpen = false
            headerMenuOpen -> headerMenuOpen = false
            emojiStripOpen -> emojiStripOpen = false
            inChatSearchOpen -> { inChatSearchOpen = false; inChatSearch = "" }
        }
    }

    // Item 10: Telegram-style smart auto-scroll (stay at bottom if already near bottom or I sent it; never yank user down if reading older messages)
    var prevMsgCount by remember(contact.id) { mutableIntStateOf(messages.size) }
    LaunchedEffect(messages.size) {
        val grew = messages.size > prevMsgCount
        prevMsgCount = messages.size
        if (grew && messages.isNotEmpty() && inChatSearch.isEmpty()) {
            val lastIsMine = messages.lastOrNull()?.fromMe == true
            if (!showScrollDown || lastIsMine) {
                listState.animateScrollToItem(messages.size)
            }
        }
    }
    LaunchedEffect(holdingVoice || voiceLocked) {
        if (holdingVoice || voiceLocked) {
            if (recSec == 0 || (!holdingVoice && !voiceLocked)) recSec = 0
            while (holdingVoice || voiceLocked) { delay(1000); recSec++ }
        } else {
            recSec = 0
        }
    }

    val pulse = rememberInfiniteTransition(label = "rec-pulse").animateFloat(
        initialValue = 0.35f, targetValue = 1f,
        animationSpec = infiniteRepeatable(tween(460), RepeatMode.Reverse),
        label = "rec-alpha"
    )
    val micScale by animateFloatAsState(
        targetValue = if (holdingVoice) 1.38f else 1f,
        animationSpec = spring(dampingRatio = 0.56f, stiffness = 420f),
        label = "mic-scale"
    )

    Box(modifier = Modifier.fillMaxSize().background(pal.chatBg).imePadding()) {
        // FULL-BLEED 2026 WDS DOODLE WALLPAPER BEHIND MESSAGES & FLOATING COMPOSER!
        SottoWallpaper(pal, Modifier.fillMaxSize())

        Column(modifier = Modifier.fillMaxSize()) {
            // 2026 WDS CHAT HEADER (62dp, soft shadow, zero harsh bottom border — exact match to wa_04_chat_view!)
            Surface(
                color = pal.header,
                shadowElevation = 2.5.dp,
                modifier = Modifier.fillMaxWidth()
            ) {
                Column {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .statusBarsPadding()
                            .height(62.dp)
                            .padding(horizontal = 4.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        IconButton(onClick = { if (inChatSearchOpen) { inChatSearchOpen = false; inChatSearch = "" } else onBack() }) {
                            Icon(Icons.AutoMirrored.Filled.ArrowBack, "بازگشت", tint = pal.headerText)
                        }
                        if (isMultiSelect) {
                            IconButton(onClick = { multiSelectIds.clear() }) {
                                Icon(Icons.Default.Close, tr("لغو", "Cancel"), tint = pal.headerText)
                            }
                            Text(
                                text = tr("${multiSelectIds.size} پیام انتخاب‌شده", "${multiSelectIds.size} selected"),
                                color = pal.headerText,
                                fontSize = 16.sp,
                                fontWeight = FontWeight.Bold,
                                modifier = Modifier.weight(1f)
                            )
                            IconButton(onClick = {
                                val selected = messages.filter { multiSelectIds.contains(it.id) }
                                val joined = selected.mapNotNull { it.body.takeIf { b -> b.isNotBlank() } }.joinToString("\n")
                                if (joined.isNotBlank()) {
                                    copyToClipboard(ctx, "msgs", joined, trLang(store.prefs.language, "پیام‌ها کپی شدند", "Messages copied"))
                                }
                                multiSelectIds.clear()
                            }) {
                                Icon(Icons.Default.ContentCopy, tr("رونوشت", "Copy"), tint = pal.headerText, modifier = Modifier.size(20.dp))
                            }
                            IconButton(onClick = {
                                multiSelectIds.forEach { mid -> store.toggleMessageStar(mid) }
                                multiSelectIds.clear()
                                onRefresh()
                            }) {
                                Icon(Icons.Default.Star, tr("ستاره‌دار", "Star"), tint = pal.headerText, modifier = Modifier.size(21.dp))
                            }
                            IconButton(onClick = {
                                val first = messages.firstOrNull { multiSelectIds.contains(it.id) }
                                multiSelectIds.clear()
                                if (first != null) onForward(first)
                            }) {
                                Icon(Icons.AutoMirrored.Filled.Forward, tr("هدایت", "Forward"), tint = pal.headerText, modifier = Modifier.size(21.dp))
                            }
                            IconButton(onClick = {
                                val ids = multiSelectIds.toList()
                                multiSelectIds.clear()
                                ids.forEach { mid ->
                                    val m = messages.firstOrNull { it.id == mid }
                                    if (m != null && m.fromMe) node.deleteMessageForEveryone(contact, mid)
                                    else store.removeMessage(mid)
                                }
                                onRefresh()
                            }) {
                                Icon(Icons.Default.Delete, tr("حذف", "Delete"), tint = pal.dangerEmph, modifier = Modifier.size(21.dp))
                            }
                        } else if (inChatSearchOpen) {
                            BasicTextField(
                                value = inChatSearch,
                                onValueChange = { inChatSearch = it },
                                singleLine = true,
                                textStyle = TextStyle(color = pal.headerText, fontSize = 15.5.sp, fontFamily = VazirmatnFamily),
                                cursorBrush = SolidColor(pal.accent),
                                modifier = Modifier.weight(1f),
                                decorationBox = { inner ->
                                    if (inChatSearch.isEmpty()) Text(tr("جست و جو در این گفتگو...", "Search in this chat..."), color = pal.headerSub, fontSize = 15.5.sp)
                                    inner()
                                }
                            )
                            if (inChatSearch.isNotEmpty()) {
                                IconButton(onClick = { inChatSearch = "" }) { Icon(Icons.Default.Close, "پاک", tint = pal.headerText) }
                            }
                        } else {
                            Row(
                                modifier = Modifier
                                    .weight(1f)
                                    .clip(RoundedCornerShape(12.dp))
                                    .clickable { onOpenProfile() }
                                    .padding(vertical = 4.dp, horizontal = 4.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                WaAvatar(pal, contact.id, contact.name, 40.dp, contact.avatarB64, contact.isSelf, online)
                                Spacer(Modifier.width(10.dp))
                                val lang = LocalAppLang.current
                                val headerName = displayContactName(contact, store.me?.displayName, lang)
                                Column(modifier = Modifier.weight(1f)) {
                                    Text(
                                        text = headerName,
                                        color = pal.headerText,
                                        fontWeight = FontWeight.SemiBold,
                                        fontSize = 16.sp,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                    Text(
                                        text = when {
                                            contact.isSelf -> tr("پیام به خودتان", "Message yourself")
                                            contact.chatType == "group" -> tr("گروه", "Group")
                                            contact.chatType == "channel" -> tr("کانال", "Channel")
                                            typing -> tr("در حال نوشتن...", "Typing...")
                                            online -> tr("آنلاین", "Online")
                                            else -> formatLastSeen(contact.lastSeen, lang)
                                        },
                                        color = if (typing || online) pal.accent else pal.headerSub,
                                        fontSize = 12.5.sp,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                }
                            }
                            if (!contact.isSelf) {
                                IconButton(onClick = onStartCall, modifier = Modifier.size(40.dp)) {
                                    Icon(Icons.Default.Call, "تماس صوتی", tint = pal.headerText, modifier = Modifier.size(21.dp))
                                }
                            }
                            IconButton(onClick = { inChatSearchOpen = true }, modifier = Modifier.size(40.dp)) {
                                Icon(Icons.Default.Search, "جستجو", tint = pal.headerText, modifier = Modifier.size(22.dp))
                            }
                            IconButton(onClick = { headerMenuOpen = !headerMenuOpen }, modifier = Modifier.size(40.dp)) {
                                Icon(Icons.Default.MoreVert, "منو", tint = pal.headerText, modifier = Modifier.size(22.dp))
                            }
                        }
                    }

                    // Pinned Message Banner (when a message in this chat is pinned)
                    if (pinnedMsg != null && !inChatSearchOpen) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .background(pal.card.copy(alpha = 0.92f))
                                .clickable {
                                    val idx = messages.indexOfFirst { it.id == pinnedMsg.id }
                                    if (idx >= 0) scope.launch { listState.animateScrollToItem(idx) }
                                }
                                .padding(horizontal = 14.dp, vertical = 7.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Icon(Icons.Default.PushPin, null, tint = pal.accent, modifier = Modifier.size(16.dp))
                            Spacer(Modifier.width(8.dp))
                            Text(
                                text = pinnedMsg.body.ifBlank { tr("پیام سنجاق‌شده", "Pinned message") },
                                color = pal.text,
                                fontSize = 12.5.sp,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f)
                            )
                            IconButton(onClick = { store.toggleMessagePin(pinnedMsg.id); onRefresh() }, modifier = Modifier.size(24.dp)) {
                                Icon(Icons.Default.Close, "برداشتن سنجاق", tint = pal.muted, modifier = Modifier.size(15.dp))
                            }
                        }
                    }
                }
            }

            // MESSAGE STREAM
            Box(modifier = Modifier.weight(1f).fillMaxWidth()) {
                LazyColumn(
                    state = listState,
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(top = 10.dp, bottom = 10.dp)
                ) {
                    // Calm editorial E2EE notice at top of chat
                    item(key = "e2ee_pill") {
                        Box(modifier = Modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 6.dp), contentAlignment = Alignment.Center) {
                            Row(
                                modifier = Modifier
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(pal.card)
                                    .border(1.dp, pal.border, RoundedCornerShape(10.dp))
                                    .padding(horizontal = 12.dp, vertical = 6.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.Center
                            ) {
                                Icon(
                                    Icons.Default.Lock,
                                    null,
                                    tint = pal.muted,
                                    modifier = Modifier.size(13.dp)
                                )
                                Spacer(Modifier.width(6.dp))
                                Text(
                                    tr("پیام‌ها و تماس‌ها به‌صورت سرتاسری رمزنگاری شده‌اند.", "Messages and calls are end-to-end encrypted."),
                                    color = pal.muted,
                                    fontSize = 11.5.sp,
                                    textAlign = TextAlign.Center
                                )
                            }
                        }
                    }

                    items(messages.size, key = { idx -> messages[idx].id }) { idx ->
                        val m = messages[idx]
                        val lang = LocalAppLang.current
                        val prevLabel = if (idx > 0) formatDateLabel(messages[idx - 1].timestamp, lang) else ""
                        val curLabel = formatDateLabel(m.timestamp, lang)
                        if (curLabel != prevLabel) {
                            // Exact 2026 WDS Date Pill (6dp radius, rgba(255,255,255,0.90) / #1D1F1F, soft shadow)
                            Box(modifier = Modifier.fillMaxWidth().padding(vertical = 8.dp), contentAlignment = Alignment.Center) {
                                Box(
                                    modifier = Modifier
                                        .shadow(1.dp, RoundedCornerShape(6.dp))
                                        .clip(RoundedCornerShape(6.dp))
                                        .background(pal.datePillBg)
                                        .padding(horizontal = 12.dp, vertical = 4.dp)
                                ) {
                                    Text(curLabel, color = pal.muted, fontSize = 11.5.sp, fontWeight = FontWeight.Medium)
                                }
                            }
                        }

                        val isFirstInGroup = idx == 0 || messages[idx - 1].fromMe != m.fromMe || curLabel != prevLabel
                        val isNewArrival = remember(m.id) {
                            val fresh = !seenMsgIds.containsKey(m.id)
                            seenMsgIds[m.id] = true
                            fresh
                        }
                        val voiceAvId = if (m.fromMe) Pc3Engine.toHex(store.me?.pubKey ?: ByteArray(0)) else contact.id
                        val voiceAvName = if (m.fromMe) (store.me?.displayName ?: tr("من", "Me")) else contact.name
                        val voiceAvB64 = if (m.fromMe) store.prefs.avatarB64 else contact.avatarB64

                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(
                                    horizontal = 10.dp,
                                    vertical = if (store.prefs.compactMode) 1.dp else (if (isFirstInGroup) 3.dp else 1.5.dp)
                                )
                        ) {
                            BubblyMessageEntrance(fromMe = m.fromMe, animate = isNewArrival) {
                                SottoMessageBubble(
                                    pal = pal,
                                    msg = m,
                                    store = store,
                                    hasTail = isFirstInGroup,
                                    isHighlighted = highlightedMsgId == m.id,
                                    isMultiSelectMode = isMultiSelect,
                                    isSelected = multiSelectIds.contains(m.id),
                                    voiceAvatarId = voiceAvId,
                                    voiceAvatarName = voiceAvName,
                                    voiceAvatarB64 = voiceAvB64,
                                    isPlayingVoice = playingMsgId == m.id,
                                    voiceProgress = if (playingMsgId == m.id) playProgress else 0f,
                                    onTap = {
                                        if (isMultiSelect) {
                                            if (multiSelectIds.contains(m.id)) multiSelectIds.remove(m.id)
                                            else multiSelectIds.add(m.id)
                                        } else if (m.kind == "image" && m.localPath.isNotBlank() && File(m.localPath).exists() && !m.deleted) {
                                            onOpenImage(m.localPath)
                                        } else if (m.kind == "file" && m.localPath.isNotBlank() && File(m.localPath).exists() && !m.deleted) {
                                            val logicalName = m.fileName.ifBlank { File(m.localPath).name }
                                            if (isAllowedAndroidFileExt(logicalName)) {
                                                val tmp = store.materializeTempMedia(m.localPath, logicalName)
                                                if (tmp != null) {
                                                    Toast.makeText(ctx, if (store.prefs.language == "en") "Safe file ready: ${tmp.name}" else "فایل ایمن آماده شد: ${tmp.name}", Toast.LENGTH_SHORT).show()
                                                }
                                            } else {
                                                Toast.makeText(ctx, if (store.prefs.language == "en") "Direct opening of this file type is blocked for security." else "باز کردن مستقیم این نوع فایل برای امنیت مسدود شده است.", Toast.LENGTH_SHORT).show()
                                            }
                                        }
                                    },
                                    onLongPress = {
                                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                        if (isMultiSelect) {
                                            if (multiSelectIds.contains(m.id)) multiSelectIds.remove(m.id)
                                            else multiSelectIds.add(m.id)
                                        } else {
                                            extraEmojisOpen = false
                                            selectedMsg = m
                                        }
                                    },
                                    onTapReplyQuote = { targetId ->
                                        val targetIdx = messages.indexOfFirst { it.id == targetId }
                                        if (targetIdx >= 0) {
                                            scope.launch {
                                                listState.animateScrollToItem(targetIdx + 1)
                                                highlightedMsgId = targetId
                                            }
                                        }
                                    },
                                    onTogglePlayVoice = { path ->
                                        if (playingMsgId == m.id) {
                                            audio.stopPlayback()
                                            playingMsgId = null
                                            playProgress = 0f
                                        } else {
                                            val bytes = try { store.readMediaBytes(path) ?: ByteArray(0) } catch (_: Exception) { ByteArray(0) }
                                            if (bytes.size > 44) {
                                                playingMsgId = m.id
                                                playProgress = 0f
                                                audio.playWavBytes(
                                                    bytes,
                                                    onProgress = { p -> playProgress = p },
                                                    onDone = { if (playingMsgId == m.id) { playingMsgId = null; playProgress = 0f } },
                                                    startFraction = 0f
                                                )
                                            }
                                        }
                                    },
                                    onSeekVoice = { path, frac ->
                                        val bytes = try { store.readMediaBytes(path) ?: ByteArray(0) } catch (_: Exception) { ByteArray(0) }
                                        if (bytes.size > 44) {
                                            playingMsgId = m.id
                                            playProgress = frac
                                            audio.playWavBytes(
                                                bytes,
                                                onProgress = { p -> playProgress = p },
                                                onDone = { if (playingMsgId == m.id) { playingMsgId = null; playProgress = 0f } },
                                                startFraction = frac
                                            )
                                        }
                                    },
                                    onCancelUpload = {
                                        node.cancelPendingMessage(contact.id, m.id)
                                        onRefresh()
                                    },
                                    onSwipeReply = {
                                        if (!m.deleted) {
                                            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                            replyingTo = m
                                            editingMsg = null
                                        }
                                    },
                                    onTapReaction = {
                                        node.sendReaction(contact, m.id, "")
                                        onRefresh()
                                    }
                                )
                            }
                        }
                    }
                }

                // Floating Scroll-to-Bottom Button
                androidx.compose.animation.AnimatedVisibility(
                    visible = showScrollDown && selectedMsg == null,
                    enter = scaleIn(spring(dampingRatio = 0.6f, stiffness = 420f)) + fadeIn(),
                    exit = scaleOut() + fadeOut(),
                    modifier = Modifier.align(Alignment.BottomEnd).padding(14.dp)
                ) {
                    Box(
                        modifier = Modifier
                            .size(38.dp)
                            .shadow(5.dp, CircleShape)
                            .clip(CircleShape)
                            .background(pal.surface)
                            .bouncyClick { scope.launch { if (messages.isNotEmpty()) listState.animateScrollToItem(messages.size - 1) } },
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(Icons.Default.KeyboardArrowDown, "پایین", tint = pal.muted, modifier = Modifier.size(24.dp))
                    }
                }
            }

            // REPLY / EDIT FLOATING BANNER ABOVE COMPOSER
            AnimatedVisibility(
                visible = replyingTo != null || editingMsg != null,
                enter = expandVertically(spring(dampingRatio = 0.72f, stiffness = 430f)) + fadeIn(tween(130)),
                exit = shrinkVertically(tween(140)) + fadeOut(tween(120))
            ) {
                val isEdit = editingMsg != null
                val titleTxt = if (isEdit) tr("ویرایش پیام", "Edit message") else (if (replyingTo?.fromMe == true) tr("پاسخ به خودتان", "Replying to yourself") else tr("پاسخ به ${contact.name}", "Replying to ${contact.name}"))
                val bodyTxt = if (isEdit) (editingMsg?.body ?: "") else (replyingTo?.body?.ifBlank {
                    when (replyingTo?.kind) { "image" -> tr("📷 تصویر", "📷 Photo"); "voice" -> tr("🎤 پیام صوتی", "🎤 Voice message"); else -> replyingTo?.fileName ?: "" }
                } ?: "")
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 12.dp, vertical = 2.dp)
                        .shadow(4.dp, RoundedCornerShape(16.dp))
                        .clip(RoundedCornerShape(16.dp))
                        .background(pal.inputBg)
                        .padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Box(modifier = Modifier.width(4.dp).height(34.dp).clip(RoundedCornerShape(2.dp)).background(pal.accent))
                    Spacer(Modifier.width(10.dp))
                    Column(modifier = Modifier.weight(1f)) {
                        Text(titleTxt, color = pal.accent, fontWeight = FontWeight.Bold, fontSize = 12.5.sp)
                        Text(bodyTxt, color = pal.muted, fontSize = 12.5.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    IconButton(onClick = { replyingTo = null; if (isEdit) { editingMsg = null; inputText = "" } }, modifier = Modifier.size(28.dp)) {
                        Icon(Icons.Default.Close, "بستن", tint = pal.muted, modifier = Modifier.size(17.dp))
                    }
                }
            }

            // QUICK BUBBLY EMOJI STRIP (when smiley button inside composer is tapped)
            AnimatedVisibility(
                visible = emojiStripOpen,
                enter = expandVertically(spring(dampingRatio = 0.68f, stiffness = 420f)) + fadeIn(tween(120)),
                exit = shrinkVertically(tween(130)) + fadeOut(tween(100))
            ) {
                LazyRow(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 12.dp, vertical = 4.dp)
                        .shadow(4.dp, RoundedCornerShape(22.dp))
                        .clip(RoundedCornerShape(22.dp))
                        .background(pal.inputBg)
                        .padding(horizontal = 10.dp, vertical = 6.dp),
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    val quickEmojis = listOf("😊", "😂", "❤️", "👍", "🙏", "😍", "🔥", "🎉", "👏", "😢", "😮", "✅", "🌹", "✨")
                    items(quickEmojis) { em ->
                        Box(
                            modifier = Modifier
                                .size(36.dp)
                                .clip(CircleShape)
                                .bouncyClick(pressedScale = 0.82f) { inputText += em },
                            contentAlignment = Alignment.Center
                        ) {
                            Text(em, fontSize = 20.sp)
                        }
                    }
                }
            }

            // 2026 WDS FLOATING COMPOSER PILL OVER DOODLE WALLPAPER (exact match to wa_04_chat_view!)
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .navigationBarsPadding()
                    .padding(start = 10.dp, end = 10.dp, top = 4.dp, bottom = 10.dp),
                verticalAlignment = Alignment.Bottom
            ) {
                Row(
                    modifier = Modifier
                        .weight(1f)
                        .defaultMinSize(minHeight = 50.dp)
                        .shadow(4.dp, RoundedCornerShape(26.dp))
                        .clip(RoundedCornerShape(26.dp))
                        .background(pal.inputBg)
                        .padding(horizontal = 6.dp, vertical = 4.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    if (voiceLocked) {
                        Icon(Icons.Default.Mic, null, tint = pal.danger, modifier = Modifier.alpha(pulse.value).padding(horizontal = 8.dp).size(22.dp))
                        Text(String.format(Locale.US, "%d:%02d", recSec / 60, recSec % 60), color = pal.text, fontWeight = FontWeight.Bold, fontSize = 15.sp)
                        Spacer(Modifier.width(10.dp))
                        Text(
                            tr("ضبط قفل شد", "Recording locked"),
                            color = pal.accent,
                            fontWeight = FontWeight.Medium,
                            fontSize = 13.sp,
                            modifier = Modifier.weight(1f)
                        )
                        IconButton(
                            onClick = {
                                voiceLocked = false
                                audio.stopVoiceRecordingWav()
                                Toast.makeText(ctx, trLang(store.prefs.language, "ضبط صدا لغو شد", "Recording canceled"), Toast.LENGTH_SHORT).show()
                            },
                            modifier = Modifier.size(38.dp)
                        ) {
                            Icon(Icons.Default.Delete, tr("لغو", "Cancel"), tint = pal.danger, modifier = Modifier.size(22.dp))
                        }
                    } else if (holdingVoice) {
                        Icon(Icons.Default.Mic, null, tint = pal.danger, modifier = Modifier.alpha(pulse.value).padding(horizontal = 8.dp).size(22.dp))
                        Text(String.format(Locale.US, "%d:%02d", recSec / 60, recSec % 60), color = pal.text, fontWeight = FontWeight.Bold, fontSize = 15.sp)
                        Spacer(Modifier.width(12.dp))
                        Text(
                            if (voiceDragCancel) tr("رها کنید تا لغو شود", "Release to cancel") else tr("◀ برای لغو به کنار یا ▲ بالا برای قفل بکشید", "◀ Slide to cancel • ▲ Up to lock"),
                            color = if (voiceDragCancel) pal.danger else pal.muted,
                            fontWeight = if (voiceDragCancel) FontWeight.Bold else FontWeight.Normal,
                            fontSize = 12.5.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f).padding(vertical = 8.dp)
                        )
                    } else {
                        IconButton(
                            onClick = { attachMenuOpen = !attachMenuOpen; emojiStripOpen = false },
                            modifier = Modifier.size(38.dp)
                        ) {
                            Icon(Icons.Default.AttachFile, "پیوست", tint = if (attachMenuOpen) pal.accent else pal.muted, modifier = Modifier.size(22.dp))
                        }
                        IconButton(
                            onClick = { emojiStripOpen = !emojiStripOpen; attachMenuOpen = false },
                            modifier = Modifier.size(36.dp)
                        ) {
                            Icon(Icons.Default.SentimentSatisfiedAlt, "ایموجی", tint = if (emojiStripOpen) pal.accent else pal.muted, modifier = Modifier.size(22.dp))
                        }
                        BasicTextField(
                            value = inputText,
                            onValueChange = { v ->
                                inputText = v
                                if (v.isNotBlank() && editingMsg == null) node.sendTypingPulse(contact)
                            },
                            maxLines = 5,
                            textStyle = TextStyle(color = pal.text, fontSize = 15.sp, fontFamily = VazirmatnFamily),
                            cursorBrush = SolidColor(pal.accent),
                            modifier = Modifier.weight(1f).padding(vertical = 9.dp, horizontal = 4.dp),
                            decorationBox = { inner ->
                                if (inputText.isEmpty()) Text(tr("نوشتن پیام", "Type a message"), color = pal.muted, fontSize = 15.sp)
                                inner()
                            }
                        )
                        if (inputText.isBlank()) {
                            IconButton(
                                onClick = {
                                    val rep = replyingTo
                                    onCaptureCameraPhoto { bytes ->
                                        replyingTo = null
                                        onOpenPhotoEditor(bytes, rep)
                                    }
                                },
                                modifier = Modifier.size(38.dp)
                            ) {
                                Icon(Icons.Default.PhotoCamera, tr("دوربین", "Camera"), tint = pal.muted, modifier = Modifier.size(21.dp))
                            }
                        }
                    }
                }

                Spacer(Modifier.width(7.dp))

                if (voiceLocked) {
                    Box(
                        modifier = Modifier
                            .size(50.dp)
                            .shadow(5.dp, CircleShape)
                            .clip(CircleShape)
                            .background(pal.accent)
                            .bouncyClick(pressedScale = 0.88f) {
                                voiceLocked = false
                                val (wav, dur) = audio.stopVoiceRecordingWav()
                                if (wav.size > 44) {
                                    node.sendBytesAsFileFast(contact, "voice_${System.currentTimeMillis()}.wav", "audio/wav", "voice", wav, "", dur.coerceAtLeast(1))
                                    onRefresh()
                                }
                            },
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(Icons.AutoMirrored.Filled.Send, tr("ارسال", "Send"), tint = Color.White, modifier = Modifier.size(22.dp))
                    }
                } else if (inputText.isNotBlank()) {
                    Box(
                        modifier = Modifier
                            .size(50.dp)
                            .shadow(5.dp, CircleShape)
                            .clip(CircleShape)
                            .background(pal.accent)
                            .bouncyClick(pressedScale = 0.88f) {
                                val t = inputText.trim()
                                inputText = ""
                                emojiStripOpen = false
                                val ed = editingMsg
                                if (ed != null) {
                                    editingMsg = null
                                    node.editSentMessage(contact, ed.id, t)
                                } else {
                                    if (contact.keyChangedWarning) {
                                        Toast.makeText(ctx, if (store.prefs.language == "en") "Security key changed — verify & acknowledge in Contact Info before sending." else "کلید امنیتی مخاطب تغییر کرده است — ابتدا در پروفایل مخاطب تأیید کنید.", Toast.LENGTH_LONG).show()
                                    } else {
                                        val rep = replyingTo
                                        replyingTo = null
                                        node.sendTextFast(contact, t, rep)
                                    }
                                }
                                onRefresh()
                            },
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(if (editingMsg != null) Icons.Default.Check else Icons.AutoMirrored.Filled.Send, "ارسال", tint = Color.White, modifier = Modifier.size(22.dp))
                    }
                } else {
                    // HOLD-TO-RECORD + SLIDE-UP-TO-LOCK + SLIDE-TO-CANCEL VOICE BUTTON!
                    Box(contentAlignment = Alignment.Center) {
                        // Floating Slide-Up Lock Pill above Mic while holding
                        androidx.compose.animation.AnimatedVisibility(
                            visible = holdingVoice && !voiceLocked && !voiceDragCancel,
                            enter = slideInVertically(spring(dampingRatio = 0.62f, stiffness = 420f)) { it / 2 } + fadeIn(tween(140)),
                            exit = fadeOut(tween(120)),
                            modifier = Modifier.align(Alignment.TopCenter).offset(y = (-78 - (lockDragProgress * 18f)).dp)
                        ) {
                            Column(
                                modifier = Modifier
                                    .width(42.dp)
                                    .shadow(8.dp, RoundedCornerShape(21.dp))
                                    .clip(RoundedCornerShape(21.dp))
                                    .background(pal.surface)
                                    .border(1.dp, if (lockDragProgress > 0.6f) pal.accent else pal.border, RoundedCornerShape(21.dp))
                                    .padding(vertical = 8.dp),
                                horizontalAlignment = Alignment.CenterHorizontally
                            ) {
                                Icon(
                                    Icons.Default.Lock,
                                    null,
                                    tint = if (lockDragProgress > 0.6f) pal.accent else pal.muted,
                                    modifier = Modifier.size(18.dp).scale(1f + lockDragProgress * 0.25f)
                                )
                                Spacer(Modifier.height(3.dp))
                                Icon(Icons.Default.KeyboardArrowUp, null, tint = pal.muted, modifier = Modifier.size(15.dp))
                            }
                        }

                        if (holdingVoice) {
                            Box(
                                modifier = Modifier
                                    .size(72.dp)
                                    .scale(0.92f + pulse.value * 0.16f)
                                    .clip(CircleShape)
                                    .background((if (voiceDragCancel) pal.danger else pal.accent).copy(alpha = 0.24f))
                            )
                        }
                        Box(
                            modifier = Modifier
                                .size(50.dp)
                                .scale(micScale)
                                .shadow(5.dp, CircleShape)
                                .clip(CircleShape)
                                .background(if (voiceDragCancel) pal.danger else pal.accent)
                                .pointerInput(contact.id) {
                                    awaitEachGesture {
                                        val down = awaitFirstDown(requireUnconsumed = false)
                                        val startX = down.position.x
                                        val startY = down.position.y
                                        val downTime = System.currentTimeMillis()
                                        val hasPerm = ContextCompat.checkSelfPermission(ctx, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
                                        if (!hasPerm) {
                                            onRequestMicPermission { ok ->
                                                if (ok) Toast.makeText(ctx, trLang(store.prefs.language, "میکروفون فعال شد — برای ضبط نگه دارید", "Microphone enabled — hold to record"), Toast.LENGTH_SHORT).show()
                                            }
                                            while (true) {
                                                val ev = awaitPointerEvent()
                                                if (ev.changes.none { it.pressed }) break
                                            }
                                            return@awaitEachGesture
                                        }

                                        val started = audio.startVoiceRecording()
                                        if (started) {
                                            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                            holdingVoice = true
                                            voiceLocked = false
                                            voiceDragCancel = false
                                            lockDragProgress = 0f
                                        }
                                        var canceled = false
                                        var lockedNow = false
                                        while (true) {
                                            val ev = awaitPointerEvent()
                                            val ch = ev.changes.firstOrNull() ?: break
                                            if (!ch.pressed) break
                                            val upDelta = startY - ch.position.y
                                            lockDragProgress = (upDelta / 110f).coerceIn(0f, 1f)
                                            if (upDelta > 105f && !canceled) {
                                                lockedNow = true
                                                voiceLocked = true
                                                holdingVoice = false
                                                voiceDragCancel = false
                                                lockDragProgress = 0f
                                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                                ch.consume()
                                                break
                                            }
                                            if (abs(ch.position.x - startX) > 125f) {
                                                canceled = true
                                                voiceDragCancel = true
                                            }
                                            ch.consume()
                                        }

                                        if (lockedNow) return@awaitEachGesture

                                        val heldMs = System.currentTimeMillis() - downTime
                                        holdingVoice = false
                                        voiceDragCancel = false
                                        lockDragProgress = 0f
                                        if (started) {
                                            val (wav, dur) = audio.stopVoiceRecordingWav()
                                            if (canceled) {
                                                Toast.makeText(ctx, trLang(store.prefs.language, "ضبط صدا لغو شد", "Recording canceled"), Toast.LENGTH_SHORT).show()
                                            } else if (heldMs < 350L) {
                                                Toast.makeText(ctx, trLang(store.prefs.language, "برای ضبط پیام صوتی دکمه را نگه دارید", "Hold the mic button to record a voice message"), Toast.LENGTH_SHORT).show()
                                            } else if (wav.size > 44) {
                                                node.sendBytesAsFileFast(contact, "voice_${System.currentTimeMillis()}.wav", "audio/wav", "voice", wav, "", dur.coerceAtLeast(1))
                                                onRefresh()
                                            }
                                        }
                                    }
                                },
                            contentAlignment = Alignment.Center
                        ) {
                            Icon(if (voiceDragCancel) Icons.Default.Delete else Icons.Default.Mic, tr("پیام صوتی", "Voice message"), tint = Color.White, modifier = Modifier.size(22.dp))
                        }
                    }
                }
            }
        }

        // BUBBLY 2026 WDS CHAT HEADER `⋮` MENU CARD
        if (headerMenuOpen) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { headerMenuOpen = false }
                    .statusBarsPadding()
                    .padding(top = 54.dp, end = 12.dp, start = 12.dp),
                contentAlignment = Alignment.TopEnd
            ) {
                BubblyPopoverBox(origin = TransformOrigin(0f, 0f), initialOffsetY = -12f) {
                    Column(
                        modifier = Modifier
                            .width(214.dp)
                            .shadow(16.dp, RoundedCornerShape(16.dp))
                            .clip(RoundedCornerShape(16.dp))
                            .background(pal.surface)
                            .border(1.dp, pal.border, RoundedCornerShape(16.dp))
                            .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) {}
                            .padding(vertical = 4.dp)
                    ) {
                        WdsContextMenuItem(pal, Icons.Default.Info, tr("اطلاعات مخاطب", "Contact Info")) { headerMenuOpen = false; onOpenProfile() }
                        WdsContextMenuItem(pal, Icons.Default.Search, tr("جست و جو", "Search")) { headerMenuOpen = false; inChatSearchOpen = true }
                        if (!contact.isSelf) {
                            WdsContextMenuItem(
                                pal,
                                if (contact.muted) Icons.Default.NotificationsActive else Icons.Default.NotificationsOff,
                                if (contact.muted) tr("فعال کردن اعلان‌ها", "Unmute notifications") else tr("بی‌صدا کردن اعلان‌ها", "Mute notifications")
                            ) { headerMenuOpen = false; store.toggleContactMute(contact.id); onRefresh() }
                            WdsContextMenuItem(
                                pal,
                                if (contact.favourite) Icons.Default.Favorite else Icons.Default.FavoriteBorder,
                                if (contact.favourite) tr("حذف از علاقه‌مندی‌ها", "Remove from Favourites") else tr("افزودن به علاقه‌مندی‌ها", "Add to Favourites")
                            ) { headerMenuOpen = false; store.toggleContactFavourite(contact.id); onRefresh() }
                        }
                        WdsContextMenuItem(pal, Icons.Default.Palette, tr("پوستهٔ گفتگو", "Chat Theme")) { headerMenuOpen = false; onOpenAppearance() }
                        HorizontalDivider(color = pal.border, thickness = 0.6.dp, modifier = Modifier.padding(vertical = 3.dp, horizontal = 8.dp))
                        WdsContextMenuItem(pal, Icons.Default.RemoveCircleOutline, tr("پاک کردن گفتگو", "Clear Chat")) { headerMenuOpen = false; onClearChat() }
                        if (!contact.isSelf) {
                            WdsContextMenuItem(pal, Icons.Default.Delete, tr("حذف گفتگو", "Delete Chat"), isDanger = true) { headerMenuOpen = false; onDeleteContact() }
                        }
                    }
                }
            }
        }

        // EXACT 2026 WDS UPWARD `+` ATTACH POPOVER MENU (wa_06_attach — direct colored icons, 16dp card, bottom-anchored spring!)
        if (attachMenuOpen) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { attachMenuOpen = false }
                    .navigationBarsPadding()
                    .padding(bottom = 68.dp, start = 14.dp, end = 14.dp),
                contentAlignment = Alignment.BottomStart
            ) {
                BubblyPopoverBox(origin = TransformOrigin(1f, 1f), initialOffsetY = 18f) {
                    Column(
                        modifier = Modifier
                            .width(196.dp)
                            .shadow(16.dp, RoundedCornerShape(16.dp))
                            .clip(RoundedCornerShape(16.dp))
                            .background(pal.surface)
                            .border(1.dp, pal.border, RoundedCornerShape(16.dp))
                            .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) {}
                            .padding(vertical = 5.dp)
                    ) {
                        // Items 13, 17, 18, 19: Clean 4-item Attach Menu ONLY (Photo, Document, Music, Camera)
                        WdsContextMenuItem(pal, Icons.Default.PhotoLibrary, tr("عکس", "Photo"), iconTint = pal.text) {
                            attachMenuOpen = false
                            val rep = replyingTo
                            onPickBytes("image/*") { bytes ->
                                replyingTo = null
                                onOpenPhotoEditor(bytes, rep)
                            }
                        }
                        WdsContextMenuItem(pal, Icons.Default.Description, tr("سند", "Document"), iconTint = pal.text) {
                            attachMenuOpen = false; onPickFile()
                        }
                        WdsContextMenuItem(pal, Icons.Default.MusicNote, tr("موسیقی", "Music"), iconTint = pal.text) {
                            attachMenuOpen = false
                            val rep = replyingTo
                            onPickBytes("audio/*") { bytes ->
                                replyingTo = null
                                node.sendBytesAsFileFast(contact, "music_${System.currentTimeMillis()}.mp3", "audio/mpeg", "file", bytes, "", 0, replyTo = rep)
                                onRefresh()
                            }
                        }
                        WdsContextMenuItem(pal, Icons.Default.PhotoCamera, tr("دوربین", "Camera"), iconTint = pal.accent) {
                            attachMenuOpen = false
                            val rep = replyingTo
                            onCaptureCameraPhoto { bytes ->
                                replyingTo = null
                                onOpenPhotoEditor(bytes, rep)
                            }
                        }
                    }
                }
            }
        }

        // EXACT 2026 WDS LONG-PRESS MESSAGE OVERLAY: BUBBLY STAGGERED EMOJI PILL + FOCUSED BUBBLE + 16DP CONTEXT CARD (wa_05_msg_rc!)
        selectedMsg?.let { sm ->
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(Color.Black.copy(alpha = 0.50f))
                    .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) {
                        selectedMsg = null; extraEmojisOpen = false
                    }
                    .padding(horizontal = 16.dp, vertical = 20.dp),
                contentAlignment = if (sm.fromMe) Alignment.CenterStart else Alignment.CenterEnd
            ) {
                Column(
                    horizontalAlignment = if (sm.fromMe) Alignment.Start else Alignment.End,
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) {}
                ) {
                    // 1) Staggered Bubbly Floating Emoji Reaction Pill (👍 ❤️ 😂 😮 😢 🙏 +)
                    if (!sm.deleted) {
                        BubblyPopoverBox(origin = TransformOrigin(0.5f, 1f), initialOffsetY = 12f) {
                            Column(
                                horizontalAlignment = if (sm.fromMe) Alignment.Start else Alignment.End,
                                verticalArrangement = Arrangement.spacedBy(6.dp)
                            ) {
                                Row(
                                    modifier = Modifier
                                        .shadow(14.dp, RoundedCornerShape(999.dp))
                                        .clip(RoundedCornerShape(999.dp))
                                        .background(pal.surface)
                                        .border(1.dp, pal.border, RoundedCornerShape(999.dp))
                                        .padding(horizontal = 6.dp, vertical = 4.dp),
                                    horizontalArrangement = Arrangement.spacedBy(2.dp),
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    listOf("👍", "❤️", "😂", "😮", "😢", "🙏").forEachIndexed { idx, em ->
                                        val picked = sm.reaction == em
                                        StaggeredEmojiItem(
                                            emoji = em,
                                            index = idx,
                                            picked = picked,
                                            pal = pal
                                        ) {
                                            haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                            node.sendReaction(contact, sm.id, if (picked) "" else em)
                                            selectedMsg = null
                                            extraEmojisOpen = false
                                            onRefresh()
                                        }
                                    }
                                    // "+" button to expand extra reaction emojis
                                    Box(
                                        modifier = Modifier
                                            .size(34.dp)
                                            .clip(CircleShape)
                                            .background(if (extraEmojisOpen) pal.rowHover else Color.Transparent)
                                            .bouncyClick(pressedScale = 0.85f) { extraEmojisOpen = !extraEmojisOpen },
                                        contentAlignment = Alignment.Center
                                    ) {
                                        Icon(Icons.Default.Add, "واکنش بیشتر", tint = pal.muted, modifier = Modifier.size(20.dp))
                                    }
                                }

                                androidx.compose.animation.AnimatedVisibility(
                                    visible = extraEmojisOpen,
                                    enter = scaleIn(spring(dampingRatio = 0.58f, stiffness = 430f)) + fadeIn(tween(120)),
                                    exit = scaleOut() + fadeOut()
                                ) {
                                    Row(
                                        modifier = Modifier
                                            .shadow(12.dp, RoundedCornerShape(999.dp))
                                            .clip(RoundedCornerShape(999.dp))
                                            .background(pal.surface)
                                            .border(1.dp, pal.border, RoundedCornerShape(999.dp))
                                            .padding(horizontal = 6.dp, vertical = 4.dp),
                                        horizontalArrangement = Arrangement.spacedBy(2.dp)
                                    ) {
                                        listOf("🔥", "🎉", "😍", "👏", "💯", "🤔", "🌹").forEachIndexed { idx, em ->
                                            StaggeredEmojiItem(
                                                emoji = em,
                                                index = idx,
                                                picked = sm.reaction == em,
                                                pal = pal
                                            ) {
                                                node.sendReaction(contact, sm.id, if (sm.reaction == em) "" else em)
                                                selectedMsg = null
                                                extraEmojisOpen = false
                                                onRefresh()
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // 2) Focused Message Bubble Preview
                    val previewTxt = sm.body.ifBlank {
                        when (sm.kind) {
                            "image" -> tr("📷 تصویر", "📷 Photo")
                            "voice" -> tr("🎤 پیام صوتی (${sm.durationSec.coerceAtLeast(1)} ثانیه)", "🎤 Voice message (${sm.durationSec.coerceAtLeast(1)}s)")
                            else -> sm.fileName
                        }
                    }
                    Box(
                        modifier = Modifier
                            .widthIn(min = 120.dp, max = 280.dp)
                            .shadow(10.dp, RoundedCornerShape(10.dp))
                            .clip(RoundedCornerShape(10.dp))
                            .background(if (sm.fromMe) pal.bubbleOut else pal.bubbleIn)
                            .padding(horizontal = 12.dp, vertical = 8.dp)
                    ) {
                        Text(
                            text = if (sm.deleted) tr("این پیام حذف شد", "This message was deleted") else previewTxt,
                            color = if (sm.fromMe) pal.bubbleOutText else pal.text,
                            fontSize = 14.5.sp,
                            maxLines = 3,
                            overflow = TextOverflow.Ellipsis
                        )
                    }

                    // 3) Exact 2026 WDS 16dp Rounded Message Context Card (wa_05_msg_rc: Reply, Copy, React, Forward, Pin, Star, Edit/Cancel, Delete!)
                    BubblyPopoverBox(
                        origin = TransformOrigin(if (sm.fromMe) 1f else 0f, 0f),
                        initialOffsetY = -14f
                    ) {
                        Column(
                            modifier = Modifier
                                .width(204.dp)
                                .shadow(18.dp, RoundedCornerShape(16.dp))
                                .clip(RoundedCornerShape(16.dp))
                                .background(pal.surface)
                                .border(1.dp, pal.border, RoundedCornerShape(16.dp))
                                .padding(vertical = 4.dp)
                        ) {
                            if (!sm.deleted) {
                                WdsContextMenuItem(pal, Icons.AutoMirrored.Filled.Reply, tr("پاسخ", "Reply")) {
                                    replyingTo = sm; editingMsg = null; selectedMsg = null
                                }
                                WdsContextMenuItem(pal, Icons.Default.CheckCircleOutline, tr("انتخاب چندتایی", "Select")) {
                                    if (!multiSelectIds.contains(sm.id)) multiSelectIds.add(sm.id)
                                    selectedMsg = null
                                }
                                if (sm.body.isNotBlank()) {
                                    WdsContextMenuItem(pal, Icons.Default.ContentCopy, tr("رونوشت", "Copy")) {
                                        copyToClipboard(ctx, "msg", sm.body, trLang(store.prefs.language, "پیام کپی شد", "Message copied"))
                                        selectedMsg = null
                                    }
                                }
                                WdsContextMenuItem(pal, Icons.Default.SentimentSatisfiedAlt, tr("واکنش", "React")) {
                                    extraEmojisOpen = !extraEmojisOpen
                                }
                                WdsContextMenuItem(pal, Icons.AutoMirrored.Filled.Forward, tr("هدایت", "Forward")) {
                                    val t = sm; selectedMsg = null; onForward(t)
                                }
                                WdsContextMenuItem(pal, Icons.Default.PushPin, if (sm.pinned) tr("برداشتن سنجاق", "Unpin") else tr("سنجاق", "Pin")) {
                                    store.toggleMessagePin(sm.id); selectedMsg = null; onRefresh()
                                }
                                WdsContextMenuItem(
                                    pal,
                                    if (sm.starred) Icons.Default.Star else Icons.Default.StarBorder,
                                    if (sm.starred) tr("حذف ستاره", "Unstar") else tr("ستاره‌دار", "Star")
                                ) {
                                    store.toggleMessageStar(sm.id); selectedMsg = null; onRefresh()
                                }
                                if (sm.fromMe && sm.kind == "text") {
                                    WdsContextMenuItem(pal, Icons.Default.Edit, tr("ویرایش", "Edit")) {
                                        editingMsg = sm; replyingTo = null; inputText = sm.body; selectedMsg = null
                                    }
                                }
                                if (sm.fromMe && !sm.delivered) {
                                    WdsContextMenuItem(pal, Icons.Default.Close, tr("لغو ارسال", "Cancel sending"), isDanger = true) {
                                        node.cancelPendingMessage(contact.id, sm.id); selectedMsg = null; onRefresh()
                                    }
                                }
                                HorizontalDivider(color = pal.border, thickness = 0.6.dp, modifier = Modifier.padding(vertical = 3.dp, horizontal = 8.dp))
                            }
                            WdsContextMenuItem(pal, Icons.Default.Delete, tr("حذف", "Delete"), isDanger = true) {
                                deleteDialogMsg = sm; selectedMsg = null
                            }
                        }
                    }
                }
            }
        }

        // Authentic Sotto Delete Message Modal (حذف برای همه / حذف برای من)
        deleteDialogMsg?.let { dm ->
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(Color.Black.copy(alpha = 0.45f))
                    .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { deleteDialogMsg = null }
                    .padding(horizontal = 28.dp),
                contentAlignment = Alignment.Center
            ) {
                BubblyPopoverBox(origin = TransformOrigin(0.5f, 0.5f), initialOffsetY = 14f) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .shadow(18.dp, RoundedCornerShape(24.dp))
                            .clip(RoundedCornerShape(24.dp))
                            .background(pal.surface)
                            .border(1.dp, pal.border, RoundedCornerShape(24.dp))
                            .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) {}
                            .padding(22.dp)
                    ) {
                        Text(tr("حذف پیام؟", "Delete message?"), color = pal.text, fontWeight = FontWeight.Bold, fontSize = 18.sp)
                        Spacer(Modifier.height(14.dp))
                        if (dm.fromMe && !dm.deleted) {
                            Button(
                                onClick = { deleteDialogMsg = null; node.deleteMessageForEveryone(contact, dm.id); onRefresh() },
                                colors = ButtonDefaults.buttonColors(containerColor = pal.danger),
                                shape = RoundedCornerShape(22.dp),
                                modifier = Modifier.fillMaxWidth().height(42.dp)
                            ) {
                                Text(tr("حذف برای همه", "Delete for everyone"), color = Color.White, fontWeight = FontWeight.Bold)
                            }
                            Spacer(Modifier.height(8.dp))
                        }
                        OutlinedButton(
                            onClick = { deleteDialogMsg = null; store.removeMessage(dm.id); onRefresh() },
                            shape = RoundedCornerShape(22.dp),
                            modifier = Modifier.fillMaxWidth().height(42.dp)
                        ) {
                            Text(tr("حذف برای من", "Delete for me"), color = pal.dangerEmph, fontWeight = FontWeight.SemiBold)
                        }
                        Spacer(Modifier.height(4.dp))
                        TextButton(onClick = { deleteDialogMsg = null }, modifier = Modifier.fillMaxWidth()) {
                            Text(tr("انصراف", "Cancel"), color = pal.muted)
                        }
                    }
                }
            }
        }
    }
}

/* ==================== 2026 WDS MESSAGE BUBBLE WITH REAL OUTWARD CURVED TAIL ==================== */

@Composable
private fun WaTickIcon(delivered: Boolean, acked: Boolean, read: Boolean, pal: SottoPalette, size: Dp = 16.dp) {
    when {
        read -> Icon(Icons.Default.DoneAll, "خوانده‌شده", tint = pal.blueTick, modifier = Modifier.size(size))
        acked -> Icon(Icons.Default.DoneAll, "تحویل‌شده", tint = pal.muted, modifier = Modifier.size(size))
        delivered -> Icon(Icons.Default.Done, "ارسال‌شده", tint = pal.muted, modifier = Modifier.size(size))
        else -> Icon(Icons.Default.Schedule, "در حال ارسال", tint = pal.muted, modifier = Modifier.size(size - 2.dp))
    }
}

@Composable
private fun WaBubbleMetaRow(pal: SottoPalette, msg: MessageRecord, metaFg: Color, onCancelUpload: () -> Unit, modifier: Modifier = Modifier) {
    Row(modifier = modifier, verticalAlignment = Alignment.CenterVertically) {
        if (msg.pinned && !msg.deleted) {
            Icon(Icons.Default.PushPin, null, tint = metaFg, modifier = Modifier.size(11.dp))
            Spacer(Modifier.width(3.dp))
        }
        if (msg.starred && !msg.deleted) {
            Icon(Icons.Default.Star, null, tint = metaFg, modifier = Modifier.size(11.dp))
            Spacer(Modifier.width(3.dp))
        }
        if (msg.edited && !msg.deleted) {
            Text(tr("ویرایش‌شده", "Edited"), color = metaFg, fontSize = 10.sp)
            Spacer(Modifier.width(4.dp))
        }
        Text(formatTimeHm(msg.timestamp), color = metaFg, fontSize = 11.sp)
        if (msg.fromMe && !msg.deleted) {
            Spacer(Modifier.width(3.dp))
            Box(modifier = Modifier.clickable(enabled = !msg.delivered) { onCancelUpload() }) {
                WaTickIcon(msg.delivered, msg.acked, msg.read, pal, 15.dp)
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun SottoMessageBubble(
    pal: SottoPalette,
    msg: MessageRecord,
    store: LocalStore,
    hasTail: Boolean,
    isHighlighted: Boolean = false,
    isMultiSelectMode: Boolean = false,
    isSelected: Boolean = false,
    voiceAvatarId: String,
    voiceAvatarName: String,
    voiceAvatarB64: String,
    isPlayingVoice: Boolean,
    voiceProgress: Float,
    onTap: () -> Unit,
    onLongPress: () -> Unit,
    onTapReplyQuote: (String) -> Unit = {},
    onTogglePlayVoice: (String) -> Unit,
    onSeekVoice: (String, Float) -> Unit,
    onCancelUpload: () -> Unit,
    onSwipeReply: () -> Unit,
    onTapReaction: () -> Unit
) {
    val bg = if (msg.fromMe) pal.bubbleOut else pal.bubbleIn
    val fg = if (msg.fromMe) pal.bubbleOutText else pal.text
    val metaFg = if (msg.fromMe) pal.bubbleOutText.copy(alpha = 0.62f) else pal.muted
    val textDir = if (hasRtlChars(msg.body)) TextDirection.Rtl else TextDirection.Ltr

    val isEn = isEnglish()
    // Editorial Minimalist bubble geometry (16dp radius, 5dp subtle tail corner, hairline on incoming)
    val shape = when {
        msg.fromMe -> if (isEn) RoundedCornerShape(topStart = 16.dp, topEnd = 16.dp, bottomStart = 16.dp, bottomEnd = 5.dp)
            else RoundedCornerShape(topStart = 16.dp, topEnd = 16.dp, bottomStart = 5.dp, bottomEnd = 16.dp)
        else -> if (isEn) RoundedCornerShape(topStart = 16.dp, topEnd = 16.dp, bottomStart = 5.dp, bottomEnd = 16.dp)
            else RoundedCornerShape(topStart = 16.dp, topEnd = 16.dp, bottomStart = 16.dp, bottomEnd = 5.dp)
    }

    val isShortSingleLineText = msg.kind == "text" && !msg.deleted && msg.replyToBody.isBlank() &&
        msg.body.length <= 20 && !msg.body.contains('\n') && msg.body.isNotBlank()

    // Items 3 & 6: Smooth spring swipe-to-reply with intentional dead-zone (22px) and threshold (120px)
    var rawSwipeX by remember { mutableFloatStateOf(0f) }
    val animSwipeX by animateFloatAsState(
        targetValue = rawSwipeX,
        animationSpec = spring(dampingRatio = 0.68f, stiffness = 460f),
        label = "swipe-reply"
    )
    val rowBgColor = when {
        isSelected -> pal.accent.copy(alpha = 0.20f)
        isHighlighted -> pal.accent.copy(alpha = 0.28f)
        else -> Color.Transparent
    }

    Box(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(rowBgColor)
            .offset { IntOffset(animSwipeX.roundToInt(), 0) }
            .pointerInput(msg.id, isMultiSelectMode) {
                if (!isMultiSelectMode) {
                    var accum = 0f
                    detectHorizontalDragGestures(
                        onDragStart = { accum = 0f },
                        onDragEnd = {
                            if (abs(accum) >= 120f) onSwipeReply()
                            rawSwipeX = 0f
                            accum = 0f
                        },
                        onDragCancel = { rawSwipeX = 0f; accum = 0f },
                        onHorizontalDrag = { _, dragAmount ->
                            accum += dragAmount
                            val effective = if (abs(accum) < 22f) 0f else (accum - kotlin.math.sign(accum) * 22f) * 0.45f
                            rawSwipeX = effective.coerceIn(-96f, 96f)
                        }
                    )
                }
            },
        contentAlignment = if (isEn) {
            if (msg.fromMe) Alignment.CenterEnd else Alignment.CenterStart
        } else {
            if (msg.fromMe) Alignment.CenterStart else Alignment.CenterEnd
        }
    ) {
        if (abs(animSwipeX) > 16f) {
            Box(
                modifier = Modifier
                    .align(if (animSwipeX > 0f) Alignment.CenterStart else Alignment.CenterEnd)
                    .padding(horizontal = 12.dp)
                    .size(30.dp)
                    .clip(CircleShape)
                    .background(pal.accent.copy(alpha = (abs(animSwipeX) / 80f).coerceIn(0.15f, 0.85f))),
                contentAlignment = Alignment.Center
            ) {
                Icon(Icons.AutoMirrored.Filled.Reply, null, tint = Color.White, modifier = Modifier.size(16.dp))
            }
        }
        Column(
            horizontalAlignment = if (isEn) {
                if (msg.fromMe) Alignment.End else Alignment.Start
            } else {
                if (msg.fromMe) Alignment.Start else Alignment.End
            }
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (isMultiSelectMode) {
                    Icon(
                        imageVector = if (isSelected) Icons.Default.CheckCircle else Icons.Default.RadioButtonUnchecked,
                        contentDescription = null,
                        tint = if (isSelected) pal.accent else pal.muted,
                        modifier = Modifier.padding(horizontal = 6.dp).size(22.dp).clickable { onTap() }
                    )
                }
                Box(
                    modifier = Modifier
                        .widthIn(min = 96.dp, max = 312.dp)
                        .clip(shape)
                        .background(bg)
                        .then(if (!msg.fromMe) Modifier.border(1.dp, pal.border, shape) else Modifier)
                        .combinedClickable(onClick = onTap, onLongClick = onLongPress)
                        .padding(
                            horizontal = if (msg.kind == "image" && !msg.deleted) 6.dp else 14.dp,
                            vertical = if (msg.kind == "image" && !msg.deleted) 6.dp else 10.dp
                        )
                ) {
                    if (isShortSingleLineText) {
                        Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            Text(
                                text = msg.body,
                                color = fg,
                                fontSize = 15.5.sp,
                                lineHeight = 23.sp,
                                style = LocalTextStyle.current.copy(textDirection = textDir)
                            )
                            WaBubbleMetaRow(pal, msg, metaFg, onCancelUpload, Modifier.padding(bottom = 1.dp))
                        }
                    } else {
                        Column {
                            if (msg.deleted) {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Icon(Icons.Default.Block, null, tint = metaFg, modifier = Modifier.size(15.dp))
                                    Spacer(Modifier.width(5.dp))
                                    Text(tr("این پیام حذف شد", "This message was deleted"), color = metaFg, fontSize = 13.5.sp, fontStyle = FontStyle.Italic)
                                }
                            } else {
                                if (msg.replyToBody.isNotBlank()) {
                                    Row(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .padding(bottom = 5.dp)
                                            .clip(RoundedCornerShape(6.dp))
                                            .background(Color.Black.copy(alpha = if (pal.isDark) 0.25f else 0.06f))
                                            .clickable(enabled = msg.replyToId.isNotBlank()) { onTapReplyQuote(msg.replyToId) }
                                            .padding(horizontal = 8.dp, vertical = 5.dp),
                                        verticalAlignment = Alignment.CenterVertically
                                    ) {
                                        Box(modifier = Modifier.width(3.5.dp).height(30.dp).clip(RoundedCornerShape(2.dp)).background(pal.accent))
                                        Spacer(Modifier.width(7.dp))
                                        Column {
                                            if (msg.replyToSender.isNotBlank()) {
                                                Text(msg.replyToSender, color = pal.accent, fontWeight = FontWeight.Bold, fontSize = 11.5.sp, maxLines = 1)
                                            }
                                            Text(
                                                text = msg.replyToBody,
                                                color = metaFg,
                                                fontSize = 12.sp,
                                                maxLines = 2,
                                                overflow = TextOverflow.Ellipsis,
                                                style = LocalTextStyle.current.copy(textDirection = if (hasRtlChars(msg.replyToBody)) TextDirection.Rtl else TextDirection.Ltr)
                                            )
                                        }
                                    }
                                }

                                // Item 14: Reliable photo loading with clear Loading & Error states
                                if (msg.kind == "image") {
                                    var imgReloadKey by remember(msg.id) { mutableIntStateOf(0) }
                                    val imgLoadState by produceState<Pair<Boolean, Bitmap?>>(
                                        initialValue = true to null,
                                        key1 = msg.localPath,
                                        key2 = imgReloadKey
                                    ) {
                                        val loaded = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                                            if (msg.localPath.isNotBlank() && File(msg.localPath).exists()) decodeStoredBitmap(store, msg.localPath) else null
                                        }
                                        value = false to loaded
                                    }
                                    val isLoadingImg = imgLoadState.first
                                    val bmp = imgLoadState.second
                                    Box(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .heightIn(min = 120.dp, max = 260.dp)
                                            .clip(RoundedCornerShape(6.dp))
                                            .background(Color.Black.copy(alpha = 0.08f)),
                                        contentAlignment = Alignment.Center
                                    ) {
                                        when {
                                            isLoadingImg -> {
                                                CircularProgressIndicator(color = pal.accent, strokeWidth = 2.4.dp, modifier = Modifier.size(30.dp))
                                            }
                                            bmp != null -> {
                                                Image(bitmap = bmp.asImageBitmap(), contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxWidth())
                                                if (msg.fromMe && !msg.delivered) {
                                                    Box(
                                                        modifier = Modifier
                                                            .align(Alignment.Center)
                                                            .size(48.dp)
                                                            .clip(CircleShape)
                                                            .background(Color.Black.copy(alpha = 0.62f))
                                                            .bouncyClick { onCancelUpload() },
                                                        contentAlignment = Alignment.Center
                                                    ) {
                                                        CircularProgressIndicator(color = Color.White, strokeWidth = 2.4.dp, modifier = Modifier.size(34.dp))
                                                        Icon(Icons.Default.Close, "لغو ارسال", tint = Color.White, modifier = Modifier.size(18.dp))
                                                    }
                                                }
                                            }
                                            else -> {
                                                Column(
                                                    horizontalAlignment = Alignment.CenterHorizontally,
                                                    modifier = Modifier.clickable { imgReloadKey++ }.padding(18.dp)
                                                ) {
                                                    Icon(Icons.Default.BrokenImage, null, tint = metaFg, modifier = Modifier.size(28.dp))
                                                    Spacer(Modifier.height(4.dp))
                                                    Text(tr("خطا در بارگذاری تصویر — لمس برای تلاش مجدد", "Image failed to load — tap to retry"), color = metaFg, fontSize = 11.5.sp, textAlign = TextAlign.Center)
                                                }
                                            }
                                        }
                                    }
                                }

                                if (msg.kind == "voice" && msg.localPath.isNotBlank()) {
                                    CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
                                        Row(
                                            modifier = Modifier.widthIn(min = 236.dp).padding(vertical = 3.dp),
                                            verticalAlignment = Alignment.CenterVertically
                                        ) {
                                            if (msg.fromMe && !msg.delivered) {
                                                Box(
                                                    modifier = Modifier
                                                        .size(38.dp)
                                                        .clip(CircleShape)
                                                        .background(Color.Black.copy(alpha = 0.12f))
                                                        .bouncyClick { onCancelUpload() },
                                                    contentAlignment = Alignment.Center
                                                ) {
                                                    CircularProgressIndicator(color = pal.accent, strokeWidth = 2.2.dp, modifier = Modifier.size(28.dp))
                                                    Icon(Icons.Default.Close, tr("لغو ارسال", "Cancel"), tint = fg, modifier = Modifier.size(15.dp))
                                                }
                                            } else {
                                                IconButton(onClick = { onTogglePlayVoice(msg.localPath) }, modifier = Modifier.size(38.dp)) {
                                                    Icon(
                                                        if (isPlayingVoice) Icons.Default.Pause else Icons.Default.PlayArrow,
                                                        tr("پخش", "Play"),
                                                        tint = if (isPlayingVoice) pal.accent else metaFg,
                                                        modifier = Modifier.size(30.dp)
                                                    )
                                                }
                                            }
                                            Spacer(Modifier.width(6.dp))
                                            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.Center) {
                                                val bars = remember(msg.id) {
                                                    val h = msg.id.hashCode()
                                                    List(28) { i ->
                                                        val wave = kotlin.math.sin((i + 1) * 0.55) * 0.35 + 0.5
                                                        val jitter = (((h ushr (i % 20)) + i * 11) and 0x07) / 14.0
                                                        (0.22f + (wave * 0.45 + jitter * 0.35).toFloat()).coerceIn(0.20f, 1.0f)
                                                    }
                                                }
                                                val activeFrac = if (isPlayingVoice) voiceProgress.coerceIn(0f, 1f) else 0f
                                                val activeBarColor = if (msg.read) pal.blueTick else pal.accent
                                                val idleBarColor = metaFg.copy(alpha = 0.38f)

                                                // Sotto-style centered, scrubbable/seekable waveform with circular thumb!
                                                Canvas(
                                                    modifier = Modifier
                                                        .fillMaxWidth()
                                                        .height(28.dp)
                                                        .pointerInput(msg.id) {
                                                            detectTapGestures { offset ->
                                                                val f = (offset.x / size.width.coerceAtLeast(1)).coerceIn(0f, 0.96f)
                                                                onSeekVoice(msg.localPath, f)
                                                            }
                                                        }
                                                        .pointerInput(msg.id) {
                                                            detectHorizontalDragGestures { change, _ ->
                                                                change.consume()
                                                                val f = (change.position.x / size.width.coerceAtLeast(1)).coerceIn(0f, 0.96f)
                                                                onSeekVoice(msg.localPath, f)
                                                            }
                                                        }
                                                ) {
                                                    val n = bars.size
                                                    val midY = size.height / 2f
                                                    val slotW = size.width / n
                                                    val barW = (slotW * 0.56f).coerceIn(2.2.dp.toPx(), 3.6.dp.toPx())
                                                    val maxH = size.height * 0.78f
                                                    for (bi in 0 until n) {
                                                        val bh = (maxH * bars[bi]).coerceAtLeast(4.dp.toPx())
                                                        val cx = bi * slotW + slotW / 2f
                                                        val frac = bi.toFloat() / n
                                                        drawRoundRect(
                                                            color = if (isPlayingVoice && frac <= activeFrac) activeBarColor else idleBarColor,
                                                            topLeft = Offset(cx - barW / 2f, midY - bh / 2f),
                                                            size = Size(barW, bh),
                                                            cornerRadius = CornerRadius(barW / 2f, barW / 2f)
                                                        )
                                                    }
                                                    val thumbX = (size.width * activeFrac).coerceIn(5.dp.toPx(), size.width - 5.dp.toPx())
                                                    drawCircle(color = activeBarColor, radius = 5.5.dp.toPx(), center = Offset(thumbX, midY))
                                                }
                                                Spacer(Modifier.height(2.dp))
                                                val d = msg.durationSec.coerceAtLeast(1)
                                                val curSec = if (isPlayingVoice) (d * activeFrac).roundToInt().coerceIn(0, d) else d
                                                Text(
                                                    text = if (msg.fromMe && !msg.delivered) tr("در حال ارسال... (✕ لغو)", "Sending... (✕ Cancel)")
                                                    else String.format(Locale.US, "%d:%02d", curSec / 60, curSec % 60),
                                                    color = metaFg,
                                                    fontSize = 11.sp
                                                )
                                            }
                                            Spacer(Modifier.width(8.dp))
                                            Box(modifier = Modifier.size(40.dp)) {
                                                WaAvatar(pal, voiceAvatarId, voiceAvatarName, 38.dp, voiceAvatarB64, false, false)
                                                Box(
                                                    modifier = Modifier.align(Alignment.BottomEnd).size(17.dp).clip(CircleShape).background(bg).padding(1.dp),
                                                    contentAlignment = Alignment.Center
                                                ) {
                                                    Icon(Icons.Default.Mic, null, tint = if (msg.read) pal.blueTick else pal.accent, modifier = Modifier.size(13.dp))
                                                }
                                            }
                                        }
                                    }
                                }

                                if (msg.kind == "file" && msg.fileName.isNotBlank()) {
                                    Row(
                                        modifier = Modifier
                                            .clip(RoundedCornerShape(7.dp))
                                            .background(Color.Black.copy(alpha = if (pal.isDark) 0.22f else 0.06f))
                                            .padding(horizontal = 10.dp, vertical = 8.dp),
                                        verticalAlignment = Alignment.CenterVertically
                                    ) {
                                        if (msg.fromMe && !msg.delivered) {
                                            Box(
                                                modifier = Modifier
                                                    .size(34.dp)
                                                    .clip(CircleShape)
                                                    .background(pal.accent.copy(alpha = 0.20f))
                                                    .bouncyClick { onCancelUpload() },
                                                contentAlignment = Alignment.Center
                                            ) {
                                                CircularProgressIndicator(color = pal.accent, strokeWidth = 2.dp, modifier = Modifier.size(26.dp))
                                                Icon(Icons.Default.Close, "لغو", tint = fg, modifier = Modifier.size(14.dp))
                                            }
                                        } else {
                                            Icon(Icons.Default.Description, null, tint = pal.accent, modifier = Modifier.size(24.dp))
                                        }
                                        Spacer(Modifier.width(8.dp))
                                        Column {
                                            Text(msg.fileName, color = fg, fontWeight = FontWeight.Medium, fontSize = 13.5.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                            Text(formatFileSize(msg.fileSize), color = metaFg, fontSize = 11.sp)
                                        }
                                    }
                                }

                                if (msg.body.isNotBlank()) {
                                    Text(
                                        text = msg.body,
                                        color = fg,
                                        fontSize = 15.5.sp,
                                        lineHeight = 24.sp,
                                        style = LocalTextStyle.current.copy(textDirection = textDir),
                                        modifier = Modifier.padding(
                                            top = if (msg.kind == "image") 6.dp else 0.dp,
                                            start = if (msg.kind == "image") 6.dp else 0.dp,
                                            end = if (msg.kind == "image") 6.dp else 0.dp
                                        )
                                    )
                                }
                            }
                            WaBubbleMetaRow(pal, msg, metaFg, onCancelUpload, Modifier.align(Alignment.End).padding(top = 4.dp, start = 4.dp, end = 2.dp))
                        }
                    }
                }
            }

            // Bubbly Spring Reaction Badge Under Bubble
            if (msg.reaction.isNotBlank() && !msg.deleted) {
                val badgeScale = remember(msg.reaction) { Animatable(0.35f) }
                LaunchedEffect(msg.reaction) {
                    badgeScale.animateTo(1f, spring(dampingRatio = 0.48f, stiffness = 460f))
                }
                Box(
                    modifier = Modifier
                        .offset(y = (-5).dp)
                        .padding(horizontal = 10.dp)
                        .graphicsLayer { scaleX = badgeScale.value; scaleY = badgeScale.value }
                        .shadow(2.dp, RoundedCornerShape(999.dp))
                        .clip(RoundedCornerShape(999.dp))
                        .background(pal.surface)
                        .border(1.dp, pal.border, RoundedCornerShape(999.dp))
                        .bouncyClick(pressedScale = 0.85f) { onTapReaction() }
                        .padding(horizontal = 7.dp, vertical = 2.dp)
                ) {
                    Text(msg.reaction, fontSize = 13.5.sp)
                }
            }
        }
    }
}

/* ==================== EXACT 2026 WDS CONTACT INFO SCREEN (wa_07_contact_info — ZERO JARGON!) ==================== */

@Composable
private fun SottoContactProfileScreen(
    pal: SottoPalette,
    store: LocalStore,
    node: PeerNode,
    contact: ContactRecord,
    tick: Int,
    onBack: () -> Unit,
    onCall: () -> Unit,
    onOpenStarred: () -> Unit,
    onOpenAppearance: () -> Unit,
    onOpenImage: (String) -> Unit,
    onOpenAvatar: (String) -> Unit = {},
    onClearChat: () -> Unit,
    onDelete: () -> Unit,
    onRefresh: () -> Unit
) {
    val online = remember(contact.id, tick) { !contact.isSelf && node.isPeerConnected(contact.id) }
    val allChatMsgs = remember(contact.id, tick) { store.getMessages(contact.id) }
    val sharedImgs = remember(allChatMsgs) {
        allChatMsgs.filter { it.kind == "image" && !it.deleted && it.localPath.isNotBlank() && File(it.localPath).exists() }.reversed()
    }
    val mediaCount = remember(allChatMsgs) {
        allChatMsgs.count { (it.kind == "image" || it.kind == "file" || it.kind == "voice") && !it.deleted }
    }

    Column(modifier = Modifier.fillMaxSize().background(pal.bg).verticalScroll(rememberScrollState())) {
        // Header: ✕ اطلاعات مخاطب
        Row(
            modifier = Modifier.fillMaxWidth().background(pal.header).statusBarsPadding().height(60.dp).padding(horizontal = 6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            IconButton(onClick = onBack) { Icon(Icons.Default.Close, tr("بستن", "Close"), tint = pal.headerText) }
            Text(tr("اطلاعات مخاطب", "Contact Info"), color = pal.headerText, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
        }

        // Centered 120dp Hero Avatar & 24sp Name (exact match to wa_07_contact_info!)
        val lang = LocalAppLang.current
        Column(
            modifier = Modifier.fillMaxWidth().padding(vertical = 20.dp, horizontal = 16.dp),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Box(
                modifier = Modifier.bouncyClick {
                    if (contact.avatarB64.isNotBlank()) onOpenAvatar(contact.avatarB64)
                }
            ) {
                WaAvatar(pal, contact.id, contact.name, 120.dp, contact.avatarB64, contact.isSelf, online)
            }
            Spacer(Modifier.height(14.dp))
            Text(displayContactName(contact, store.me?.displayName, lang), color = pal.text, fontSize = 23.sp, fontWeight = FontWeight.Normal)
            Spacer(Modifier.height(4.dp))
            Text(
                text = when {
                    contact.isSelf -> tr("یادداشت‌های شخصی", "Saved Messages")
                    contact.chatType == "group" -> tr("گروه", "Group")
                    contact.chatType == "channel" -> tr("کانال", "Channel")
                    online -> tr("آنلاین", "Online")
                    else -> formatLastSeen(contact.lastSeen, lang)
                },
                color = if (online) pal.ok else pal.muted,
                fontSize = 13.5.sp
            )
            if (!contact.isSelf) {
                Spacer(Modifier.height(18.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    WaProfileActionBtn(pal, Icons.Default.Call, tr("تماس صوتی", "Voice Call"), onCall)
                    WaProfileActionBtn(
                        pal,
                        if (contact.muted) Icons.Default.NotificationsActive else Icons.Default.NotificationsOff,
                        if (contact.muted) tr("باصدا", "Unmute") else tr("بی‌صدا", "Mute")
                    ) { store.toggleContactMute(contact.id); onRefresh() }
                    WaProfileActionBtn(
                        pal,
                        if (contact.favourite) Icons.Default.Favorite else Icons.Default.FavoriteBorder,
                        tr("علاقه‌مندی", "Favourite")
                    ) { store.toggleContactFavourite(contact.id); onRefresh() }
                }
            }
        }

        HorizontalDivider(color = pal.border, thickness = 0.8.dp, modifier = Modifier.padding(horizontal = 16.dp))

        // Media, links and docs Row + Thumbnails
        Row(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 16.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Icon(Icons.Default.PhotoLibrary, null, tint = pal.muted, modifier = Modifier.size(22.dp))
            Spacer(Modifier.width(18.dp))
            Text(tr("رسانه، فایل‌ها و صداها", "Media, links, and docs"), color = pal.text, fontSize = 15.sp, modifier = Modifier.weight(1f))
            Text(mediaCount.toString(), color = pal.muted, fontSize = 14.sp)
        }
        if (sharedImgs.isNotEmpty()) {
            LazyRow(
                contentPadding = PaddingValues(horizontal = 20.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.padding(bottom = 14.dp)
            ) {
                items(sharedImgs.take(8)) { m ->
                    val bmp = remember(m.localPath) { decodeStoredBitmap(store, m.localPath) }
                    if (bmp != null) {
                        Image(
                            bitmap = bmp.asImageBitmap(),
                            contentDescription = null,
                            contentScale = ContentScale.Crop,
                            modifier = Modifier.size(74.dp).clip(RoundedCornerShape(10.dp)).bouncyClick { onOpenImage(m.localPath) }
                        )
                    }
                }
            }
        }

        HorizontalDivider(color = pal.border, thickness = 0.8.dp, modifier = Modifier.padding(horizontal = 16.dp))

        // Starred Messages, Chat Theme, Mute Switch, Encryption
        WdsProfileRow(pal, Icons.Default.StarBorder, tr("پیام‌های ستاره‌دار", "Starred messages"), null, onOpenStarred)
        WdsProfileRow(pal, Icons.Default.Palette, tr("پوستهٔ گفتگو", "Chat theme"), localizedThemeTitle(pal.id, LocalAppLang.current), onOpenAppearance)
        if (!contact.isSelf && contact.chatType == "dm" && store.me != null && contact.pubHex.length == 64) {
            if (contact.keyChangedWarning) {
                WdsProfileRow(
                    pal,
                    Icons.Default.Warning,
                    tr("⚠️ کلید امنیتی مخاطب تغییر کرده است", "⚠️ Contact security key changed"),
                    tr("کلمات ایمنی را بررسی کرده و برای تأیید لمس کنید", "Verify Safety Words and tap to acknowledge"),
                    onClick = { store.acknowledgeKeyChange(contact.id) }
                )
            }
            val safety = remember(contact.pubHex) {
                try { Pc3Engine.computeSafetyWords(store.me!!.pubKey, Pc3Engine.fromHex(contact.pubHex)).joinToString(" · ") } catch (_: Exception) { "" }
            }
            if (safety.isNotBlank()) {
                WdsProfileRow(pal, Icons.Default.VerifiedUser, tr("کلمات ایمنی (تطبیق هویت)", "Safety Words (Verify Identity)"), safety) {}
            }
        }
        if (!contact.isSelf) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clickable { store.toggleContactMute(contact.id); onRefresh() }
                    .padding(horizontal = 20.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(Icons.Default.NotificationsNone, null, tint = pal.muted, modifier = Modifier.size(22.dp))
                Spacer(Modifier.width(18.dp))
                Text(tr("بی‌صدا کردن اعلان‌ها", "Mute notifications"), color = pal.text, fontSize = 15.sp, modifier = Modifier.weight(1f))
                Switch(checked = contact.muted, onCheckedChange = { store.toggleContactMute(contact.id); onRefresh() })
            }
        }
        WdsProfileRow(
            pal,
            Icons.Default.Lock,
            tr("رمزنگاری", "Encryption"),
            tr("پیام‌ها و تماس‌های این گفتگو به‌صورت سرتاسری رمزنگاری شده‌اند.", "Messages and calls in this chat are end-to-end encrypted.")
        ) {}

        HorizontalDivider(color = pal.border, thickness = 0.8.dp, modifier = Modifier.padding(horizontal = 16.dp))

        if (!contact.isSelf) {
            WdsProfileRow(
                pal,
                if (contact.favourite) Icons.Default.Favorite else Icons.Default.FavoriteBorder,
                if (contact.favourite) tr("حذف از علاقه‌مندی‌ها", "Remove from Favourites") else tr("افزودن به علاقه‌مندی‌ها", "Add to Favourites"),
                null
            ) { store.toggleContactFavourite(contact.id); onRefresh() }
        }

        // Danger Rows (#B80531 / #FA99A4 matching wa_07_contact_info!)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 8.dp, vertical = 2.dp)
                .clip(RoundedCornerShape(12.dp))
                .clickable { onClearChat() }
                .padding(horizontal = 14.dp, vertical = 15.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Icon(Icons.Default.RemoveCircleOutline, null, tint = pal.dangerEmph, modifier = Modifier.size(22.dp))
            Spacer(Modifier.width(18.dp))
            Text(tr("پاک کردن گفتگو", "Clear chat"), color = pal.dangerEmph, fontSize = 15.sp, fontWeight = FontWeight.Medium)
        }
        if (!contact.isSelf) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 8.dp, vertical = 2.dp)
                    .clip(RoundedCornerShape(12.dp))
                    .clickable { onDelete() }
                    .padding(horizontal = 14.dp, vertical = 15.dp)
                    .navigationBarsPadding(),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(Icons.Default.Delete, null, tint = pal.dangerEmph, modifier = Modifier.size(22.dp))
                Spacer(Modifier.width(18.dp))
                Text(tr("حذف گفتگو", "Delete chat"), color = pal.dangerEmph, fontSize = 15.sp, fontWeight = FontWeight.Medium)
            }
        }
        Spacer(Modifier.height(24.dp))
    }
}

@Composable
private fun WdsProfileRow(pal: SottoPalette, icon: ImageVector, title: String, subtitle: String?, onClick: () -> Unit) {
    Row(
        modifier = Modifier.fillMaxWidth().clickable(onClick = onClick).padding(horizontal = 20.dp, vertical = 15.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(icon, null, tint = pal.muted, modifier = Modifier.size(22.dp))
        Spacer(Modifier.width(18.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(title, color = pal.text, fontSize = 15.sp)
            if (!subtitle.isNullOrBlank()) {
                Spacer(Modifier.height(2.dp))
                Text(subtitle, color = pal.muted, fontSize = 12.5.sp)
            }
        }
    }
}

@Composable
private fun WaProfileActionBtn(pal: SottoPalette, icon: ImageVector, label: String, onClick: () -> Unit) {
    Column(
        modifier = Modifier
            .width(96.dp)
            .clip(RoundedCornerShape(14.dp))
            .border(1.dp, pal.border, RoundedCornerShape(14.dp))
            .background(pal.surface)
            .bouncyClick(onClick = onClick)
            .padding(vertical = 11.dp),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Icon(icon, label, tint = pal.accent, modifier = Modifier.size(22.dp))
        Spacer(Modifier.height(5.dp))
        Text(label, color = pal.text, fontSize = 12.sp, maxLines = 1)
    }
}

/* ==================== EXACT 2026 WDS EDIT PROFILE SUB-PAGE (wa_09_profile) ==================== */

@Composable
private fun SottoMyProfileScreen(
    pal: SottoPalette,
    store: LocalStore,
    node: PeerNode,
    onBack: () -> Unit,
    onPickAvatar: () -> Unit,
    onShowMyQr: () -> Unit,
    onSaved: () -> Unit
) {
    val ctx = LocalContext.current
    val me = store.me
    val myId = if (me != null) Pc3Engine.toHex(me.pubKey) else ""
    val myInvite = remember(myId) {
        if (me != null) node.createInviteLink(false, false).ifBlank {
            SottoId.encodeUniversal(me.pubKey, null, node.listenPort, null) ?: ""
        } else ""
    }

    var name by remember { mutableStateOf(me?.displayName ?: "") }
    var bio by remember { mutableStateOf(store.prefs.bio) }

    Column(modifier = Modifier.fillMaxSize().background(pal.bg)) {
        Row(
            modifier = Modifier.fillMaxWidth().background(pal.header).statusBarsPadding().height(60.dp).padding(horizontal = 6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, tr("بازگشت", "Back"), tint = pal.headerText) }
            Text(tr("ویرایش پروفایل", "Edit Profile"), color = pal.headerText, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
            TextButton(onClick = {
                store.updateProfile(name.trim().ifBlank { trLang(store.prefs.language, "کاربر", "User") }, bio.trim(), null)
                Toast.makeText(ctx, trLang(store.prefs.language, "پروفایل ذخیره شد", "Profile saved"), Toast.LENGTH_SHORT).show()
                onSaved()
            }) {
                Text(tr("ذخیره", "Save"), color = pal.accent, fontWeight = FontWeight.Bold, fontSize = 15.sp)
            }
        }

        Column(
            modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 24.dp, vertical = 18.dp).navigationBarsPadding(),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            // Centered 120dp Avatar + Camera Badge
            Box(modifier = Modifier.bouncyClick { onPickAvatar() }) {
                WaAvatar(pal, myId, name.ifBlank { tr("من", "Me") }, 120.dp, store.prefs.avatarB64)
                Box(
                    modifier = Modifier.align(Alignment.BottomStart).size(38.dp).shadow(4.dp, CircleShape).clip(CircleShape).background(pal.accent),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(Icons.Default.PhotoCamera, tr("تغییر تصویر", "Change photo"), tint = Color.White, modifier = Modifier.size(19.dp))
                }
            }
            Spacer(Modifier.height(10.dp))
            OutlinedButton(
                onClick = onPickAvatar,
                shape = RoundedCornerShape(22.dp)
            ) {
                Icon(Icons.Default.PhotoCamera, null, tint = pal.accent, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(8.dp))
                Text(tr("تغییر تصویر پروفایل", "Change Profile Photo"), color = pal.accent, fontWeight = FontWeight.SemiBold, fontSize = 13.5.sp)
            }

            Spacer(Modifier.height(22.dp))

            // Name Field
            Column(modifier = Modifier.fillMaxWidth()) {
                Text(tr("نام نمایشی", "Display Name"), color = pal.muted, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(6.dp))
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it },
                    singleLine = true,
                    placeholder = { Text(tr("نام شما", "Your name")) },
                    shape = RoundedCornerShape(14.dp),
                    modifier = Modifier.fillMaxWidth()
                )
            }

            Spacer(Modifier.height(16.dp))

            // About / Bio Field
            Column(modifier = Modifier.fillMaxWidth()) {
                Text(tr("درباره / وضعیت", "About / Status"), color = pal.muted, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(6.dp))
                OutlinedTextField(
                    value = bio,
                    onValueChange = { bio = it },
                    singleLine = true,
                    placeholder = { Text(tr("وضعیت یا یادداشت کوتاه...", "Add a short status...")) },
                    shape = RoundedCornerShape(14.dp),
                    modifier = Modifier.fillMaxWidth()
                )
            }

            Spacer(Modifier.height(20.dp))

            // Prominent Save Button
            Button(
                onClick = {
                    store.updateProfile(name.trim().ifBlank { trLang(store.prefs.language, "کاربر", "User") }, bio.trim(), null)
                    Toast.makeText(ctx, trLang(store.prefs.language, "تغییرات پروفایل ذخیره شد", "Profile changes saved"), Toast.LENGTH_SHORT).show()
                    onSaved()
                },
                colors = ButtonDefaults.buttonColors(containerColor = pal.accent),
                shape = RoundedCornerShape(24.dp),
                modifier = Modifier.fillMaxWidth().height(48.dp)
            ) {
                Icon(Icons.Default.Check, null, tint = Color.White, modifier = Modifier.size(19.dp))
                Spacer(Modifier.width(8.dp))
                Text(tr("ذخیرهٔ تغییرات", "Save Changes"), color = Color.White, fontWeight = FontWeight.Bold, fontSize = 15.sp)
            }

            Spacer(Modifier.height(24.dp))

            // Short Invite ID Section (matching Phone + Copy row in wa_09_profile!)
            Column(modifier = Modifier.fillMaxWidth()) {
                Text(tr("شناسهٔ دعوت مستقیم", "Direct Invite ID"), color = pal.muted, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(8.dp))
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable { copyToClipboard(ctx, "id", myInvite, trLang(store.prefs.language, "شناسهٔ دعوت کپی شد", "Invite ID copied")) }
                        .padding(vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Icon(Icons.Default.Link, null, tint = pal.muted, modifier = Modifier.size(20.dp))
                    Spacer(Modifier.width(12.dp))
                    Text(myInvite, color = pal.text, fontSize = 13.5.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                    IconButton(onClick = { copyToClipboard(ctx, "id", myInvite, trLang(store.prefs.language, "شناسهٔ دعوت کپی شد", "Invite ID copied")) }, modifier = Modifier.size(36.dp)) {
                        Icon(Icons.Default.ContentCopy, tr("کپی", "Copy"), tint = pal.muted, modifier = Modifier.size(19.dp))
                    }
                    IconButton(onClick = onShowMyQr, modifier = Modifier.size(36.dp)) {
                        Icon(Icons.Default.QrCode, "QR", tint = pal.accent, modifier = Modifier.size(21.dp))
                    }
                }
            }
        }
    }
}

/* ==================== STARRED MESSAGES & SETTINGS SUB-SCREENS ==================== */

@Composable
private fun SottoStarredScreen(
    pal: SottoPalette,
    store: LocalStore,
    tick: Int,
    onBack: () -> Unit,
    onJumpToChat: (String) -> Unit,
    onUnstar: (String) -> Unit
) {
    val starred = remember(tick) { store.messages.filter { it.starred && !it.deleted }.reversed() }
    Column(modifier = Modifier.fillMaxSize().background(pal.bg)) {
        Row(
            modifier = Modifier.fillMaxWidth().background(pal.header).statusBarsPadding().height(60.dp).padding(horizontal = 6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, tr("بازگشت", "Back"), tint = pal.headerText) }
            Text(tr("پیام‌های ستاره‌دار", "Starred Messages"), color = pal.headerText, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
        }
        HorizontalDivider(color = pal.border, thickness = 0.6.dp)
        if (starred.isEmpty()) {
            Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Text(tr("هیچ پیام ستاره‌داری وجود ندارد", "No starred messages"), color = pal.muted, fontSize = 14.5.sp)
            }
        } else {
            val lang = LocalAppLang.current
            LazyColumn(modifier = Modifier.fillMaxSize().navigationBarsPadding(), contentPadding = PaddingValues(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                items(starred, key = { it.id }) { m ->
                    val c = store.findContact(m.peerId)
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(14.dp))
                            .background(pal.card)
                            .clickable { onJumpToChat(m.peerId) }
                            .padding(14.dp)
                    ) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(c?.name ?: tr("گفتگو", "Chat"), color = pal.accent, fontWeight = FontWeight.Bold, fontSize = 13.sp, modifier = Modifier.weight(1f))
                            Text(formatDateLabel(m.timestamp, lang), color = pal.muted, fontSize = 11.5.sp)
                            IconButton(onClick = { onUnstar(m.id) }, modifier = Modifier.size(28.dp)) {
                                Icon(Icons.Default.Star, tr("حذف ستاره", "Unstar"), tint = Color(0xFFF59E0B), modifier = Modifier.size(18.dp))
                            }
                        }
                        Spacer(Modifier.height(4.dp))
                        val preview = m.body.ifBlank { when (m.kind) { "image" -> tr("📷 تصویر", "📷 Photo"); "voice" -> tr("🎤 پیام صوتی", "🎤 Voice message"); else -> m.fileName } }
                        Text(preview, color = pal.text, fontSize = 14.sp)
                    }
                }
            }
        }
    }
}

@Composable
private fun SottoPrivacySettingsScreen(pal: SottoPalette, store: LocalStore, onBack: () -> Unit, onChanged: () -> Unit) {
    val ctx = LocalContext.current
    var shakeOn by remember { mutableStateOf(store.prefs.shakeToConnectEnabled) }
    var pin by remember { mutableStateOf("") }

    Column(modifier = Modifier.fillMaxSize().background(pal.bg)) {
        Row(
            modifier = Modifier.fillMaxWidth().background(pal.header).statusBarsPadding().height(60.dp).padding(horizontal = 6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, tr("بازگشت", "Back"), tint = pal.headerText) }
            Text(tr("حریم خصوصی", "Privacy"), color = pal.headerText, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
        }
        HorizontalDivider(color = pal.border, thickness = 0.6.dp)

        Column(modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(20.dp).navigationBarsPadding()) {
            Row(modifier = Modifier.fillMaxWidth().padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(tr("جستجوی اطراف با تکان دادن گوشی", "Shake to discover nearby devices"), color = pal.text, fontSize = 15.sp, fontWeight = FontWeight.Medium)
                    Text(tr("با تکان دادن گوشی پنجرهٔ دستگاه‌های نزدیک باز می‌شود", "Shake your phone to open Nearby Discovery"), color = pal.muted, fontSize = 12.5.sp)
                }
                Switch(checked = shakeOn, onCheckedChange = {
                    shakeOn = it; store.prefs.shakeToConnectEnabled = it; store.save(); onChanged()
                })
            }
            HorizontalDivider(color = pal.border, thickness = 0.6.dp, modifier = Modifier.padding(vertical = 14.dp))
            var bioOn by remember { mutableStateOf(store.prefs.biometricUnlockEnabled) }
            Text(tr("قفل برنامه", "App Lock"), color = pal.text, fontSize = 15.sp, fontWeight = FontWeight.Medium)
            Text(tr("در صورت خالی بودن، برنامه بدون رمز عبور باز می‌شود.", "Leave empty to open the app without a passcode."), color = pal.muted, fontSize = 12.5.sp, modifier = Modifier.padding(top = 2.dp, bottom = 12.dp))
            OutlinedTextField(
                value = pin, onValueChange = { pin = it }, singleLine = true,
                label = { Text(tr("رمز عبور ورود", "Passcode")) }, shape = RoundedCornerShape(14.dp), modifier = Modifier.fillMaxWidth()
            )
            Spacer(Modifier.height(14.dp))
            Row(modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Default.Fingerprint, null, tint = pal.accent, modifier = Modifier.size(22.dp))
                Spacer(Modifier.width(10.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text(tr("ورود با اثر انگشت", "Fingerprint unlock"), color = pal.text, fontSize = 15.sp, fontWeight = FontWeight.Medium)
                    Text(tr("باز کردن قفل برنامه با حسگر اثر انگشت گوشی", "Unlock the app using your device fingerprint sensor"), color = pal.muted, fontSize = 12.5.sp)
                }
                Switch(checked = bioOn, onCheckedChange = {
                    bioOn = it
                    store.prefs.biometricUnlockEnabled = it
                    store.save()
                    onChanged()
                })
            }
            Spacer(Modifier.height(14.dp))
            Button(
                onClick = { store.setPin(pin.trim()); pin = ""; onChanged(); Toast.makeText(ctx, trLang(store.prefs.language, "تنظیمات ذخیره شد", "Settings saved"), Toast.LENGTH_SHORT).show() },
                colors = ButtonDefaults.buttonColors(containerColor = pal.accent),
                shape = RoundedCornerShape(24.dp)
            ) { Text(tr("ذخیره", "Save"), color = pal.onAccent, fontWeight = FontWeight.Bold) }

            HorizontalDivider(color = pal.border, thickness = 0.6.dp, modifier = Modifier.padding(vertical = 16.dp))
            var curPinInput by remember { mutableStateOf("") }
            var wipePinInput by remember { mutableStateOf("") }
            var showWipeConfirm by remember { mutableStateOf(false) }
            Text(tr("رمز نابودی اضطراری", "Emergency Wipe Passcode"), color = pal.danger, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
            Text(
                tr("⚠️ هشدار برگشت‌ناپذیر: وارد کردن این رمز در صفحه قفل، تمام داده‌ها، کلیدها، مخاطبین، پیام‌ها و رسانه‌ها را فوراً و بدون پیام تأیید برای همیشه پاک می‌کند.", "⚠️ Irreversible Warning: Entering this code on the lock screen immediately and permanently erases all data, keys, contacts, messages, and media with no confirmation."),
                color = pal.muted, fontSize = 12.sp, modifier = Modifier.padding(top = 4.dp, bottom = 10.dp)
            )
            OutlinedTextField(
                value = curPinInput, onValueChange = { curPinInput = it }, singleLine = true,
                visualTransformation = PasswordVisualTransformation(),
                label = { Text(tr("رمز ورود اصلی فعلی (الزامی)", "Current normal passcode (required)")) },
                shape = RoundedCornerShape(14.dp), modifier = Modifier.fillMaxWidth()
            )
            Spacer(Modifier.height(8.dp))
            OutlinedTextField(
                value = wipePinInput, onValueChange = { wipePinInput = it }, singleLine = true,
                visualTransformation = PasswordVisualTransformation(),
                label = { Text(tr("رمز نابودی جدید (متفاوت از رمز اصلی)", "New wipe passcode (must differ)")) },
                shape = RoundedCornerShape(14.dp), modifier = Modifier.fillMaxWidth()
            )
            Spacer(Modifier.height(10.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(
                    onClick = { showWipeConfirm = true },
                    colors = ButtonDefaults.buttonColors(containerColor = pal.danger),
                    shape = RoundedCornerShape(20.dp)
                ) { Text(tr("تنظیم / تغییر", "Set / Change"), color = Color.White, fontWeight = FontWeight.Bold) }
                OutlinedButton(
                    onClick = {
                        val err = store.clearWipePin(curPinInput)
                        if (err == null) {
                            curPinInput = ""; wipePinInput = ""; onChanged()
                            Toast.makeText(ctx, trLang(store.prefs.language, "رمز نابودی حذف شد ✓", "Wipe passcode removed ✓"), Toast.LENGTH_SHORT).show()
                        } else {
                            Toast.makeText(ctx, err, Toast.LENGTH_LONG).show()
                        }
                    },
                    shape = RoundedCornerShape(20.dp)
                ) { Text(tr("حذف رمز نابودی", "Remove Wipe Code"), color = pal.text) }
            }
            if (showWipeConfirm) {
                WdsConfirmDialog(
                    pal = pal,
                    title = tr("تأیید رمز نابودی برگشت‌ناپذیر", "Confirm Irreversible Wipe Code"),
                    body = tr("با وارد کردن این رمز در صفحه قفل، تمامی اطلاعات برنامه بدون هیچ پیام تأییدی و بدون امکان بازیابی پاک خواهد شد. ادامه می‌دهید؟", "Entering this code on the lock screen will permanently destroy all app data with no confirmation and no recovery. Continue?"),
                    confirmLabel = tr("بله، ثبت شود", "Yes, Save"),
                    isDanger = true,
                    onConfirm = {
                        showWipeConfirm = false
                        val err = store.setWipePin(curPinInput, wipePinInput)
                        if (err == null) {
                            curPinInput = ""; wipePinInput = ""; onChanged()
                            Toast.makeText(ctx, trLang(store.prefs.language, "رمز نابودی ثبت شد ✓", "Wipe passcode saved ✓"), Toast.LENGTH_SHORT).show()
                        } else {
                            Toast.makeText(ctx, err, Toast.LENGTH_LONG).show()
                        }
                    },
                    onDismiss = { showWipeConfirm = false }
                )
            }
        }
    }
}

@Composable
private fun SottoAppearanceSettingsScreen(
    pal: SottoPalette,
    store: LocalStore,
    onBack: () -> Unit,
    onThemeChange: (String) -> Unit,
    onLanguageChange: (String) -> Unit,
    onChanged: () -> Unit
) {
    val curLang = LocalAppLang.current
    Column(modifier = Modifier.fillMaxSize().background(pal.bg)) {
        Row(
            modifier = Modifier.fillMaxWidth().background(pal.header).statusBarsPadding().height(60.dp).padding(horizontal = 6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, tr("بازگشت", "Back"), tint = pal.headerText) }
            Text(tr("گفتگوها و زبان", "Chats & Language"), color = pal.headerText, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
        }
        HorizontalDivider(color = pal.border, thickness = 0.6.dp)

        Column(modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(20.dp).navigationBarsPadding()) {
            // Language Selector (Persian RTL / English LTR)
            Text(tr("زبان برنامه", "App Language"), color = pal.muted, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(bottom = 10.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.fillMaxWidth().padding(bottom = 22.dp)) {
                listOf("fa" to "فارسی", "en" to "English").forEach { (code, label) ->
                    val sel = curLang == code
                    Box(
                        modifier = Modifier
                            .weight(1f)
                            .clip(RoundedCornerShape(16.dp))
                            .background(if (sel) pal.accentSoft else pal.card)
                            .border(if (sel) 2.dp else 1.dp, if (sel) pal.accent else pal.border, RoundedCornerShape(16.dp))
                            .bouncyClick { onLanguageChange(code) }
                            .padding(vertical = 13.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Text(label, color = if (sel) pal.accentEmph else pal.text, fontWeight = FontWeight.Bold, fontSize = 14.5.sp)
                    }
                }
            }

            Text(tr("انتخاب پوستهٔ گفتگو", "Chat Theme"), color = pal.muted, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(bottom = 12.dp))
            val sysDarkNow = androidx.compose.foundation.isSystemInDarkTheme()
            val themeIds = SottoThemes.allThemeIds
            themeIds.chunked(2).forEach { pair ->
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.fillMaxWidth().padding(bottom = 12.dp)) {
                    pair.forEach { tid ->
                        val t = SottoThemes.get(tid, store.prefs.accentHex, sysDarkNow)
                        val sel = (store.prefs.theme == tid) || (store.prefs.theme != "auto" && pal.id == t.id && tid != "auto")
                        Column(
                            modifier = Modifier
                                .weight(1f)
                                .clip(RoundedCornerShape(18.dp))
                                .background(t.chatBg)
                                .border(if (sel) 2.2.dp else 1.dp, if (sel) pal.accent else pal.border, RoundedCornerShape(18.dp))
                                .bouncyClick { onThemeChange(tid) }
                                .padding(12.dp)
                        ) {
                            // Mini preview bubbles
                            Box(
                                modifier = Modifier
                                    .align(Alignment.Start)
                                    .fillMaxWidth(0.72f)
                                    .height(14.dp)
                                    .clip(RoundedCornerShape(7.dp))
                                    .background(t.bubbleOut)
                            )
                            Spacer(Modifier.height(6.dp))
                            Box(
                                modifier = Modifier
                                    .align(Alignment.End)
                                    .fillMaxWidth(0.62f)
                                    .height(14.dp)
                                    .clip(RoundedCornerShape(7.dp))
                                    .background(t.bubbleIn)
                            )
                            Spacer(Modifier.height(12.dp))
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Box(modifier = Modifier.size(10.dp).clip(CircleShape).background(t.accent))
                                Spacer(Modifier.width(7.dp))
                                Text(localizedThemeTitle(tid, curLang), color = t.text, fontWeight = FontWeight.Bold, fontSize = 13.5.sp, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                                if (sel) Icon(Icons.Default.CheckCircle, null, tint = pal.accent, modifier = Modifier.size(16.dp))
                            }
                        }
                    }
                    if (pair.size == 1) Spacer(Modifier.weight(1f))
                }
            }
            Spacer(Modifier.height(14.dp))
            Text(tr("رنگ تأکیدی", "Accent Color"), color = pal.muted, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(bottom = 10.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                val curAcc = store.prefs.accentHex.ifBlank { "#1F4D3A" }.uppercase()
                SottoThemes.accentHexes.forEach { hex ->
                    val sel = curAcc == hex.uppercase()
                    val c = try { Color(("FF" + hex.removePrefix("#")).toLong(16)) } catch (_: Exception) { pal.accent }
                    Box(
                        modifier = Modifier
                            .size(40.dp)
                            .clip(CircleShape)
                            .border(if (sel) 2.dp else 0.dp, if (sel) pal.text else Color.Transparent, CircleShape)
                            .padding(3.dp)
                            .clip(CircleShape)
                            .background(c)
                            .bouncyClick {
                                store.prefs.accentHex = hex
                                store.save()
                                onChanged()
                            }
                    )
                }
            }
            Spacer(Modifier.height(22.dp))
            var compact by remember { mutableStateOf(store.prefs.compactMode) }
            Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(tr("چیدمان فشردهٔ پیام‌ها", "Compact message layout"), color = pal.text, fontSize = 15.sp, fontWeight = FontWeight.Medium)
                    Text(tr("فاصلهٔ کمتر میان حباب‌های گفتگو", "Reduce spacing between message bubbles"), color = pal.muted, fontSize = 12.5.sp)
                }
                Switch(checked = compact, onCheckedChange = {
                    compact = it; store.prefs.compactMode = it; store.save(); onChanged()
                })
            }
        }
    }
}

@Composable
private fun SottoNetworkSettingsScreen(
    pal: SottoPalette,
    store: LocalStore,
    node: PeerNode,
    btMesh: OfflineBluetoothMesh,
    tick: Int,
    onBack: () -> Unit,
    onRequestBluetoothPermission: ((Boolean) -> Unit) -> Unit,
    onChanged: () -> Unit
) {
    val ctx = LocalContext.current
    val connected = remember(tick) { node.relay.connectedCount > 0 || node.isBridgeConnected }
    var bridgeHost by remember { mutableStateOf(store.prefs.bridgeHost) }
    var bridgeSec by remember { mutableStateOf(store.prefs.bridgeSecret) }
    var btOn by remember { mutableStateOf(store.prefs.offlineBluetoothMesh) }

    Column(modifier = Modifier.fillMaxSize().background(pal.bg)) {
        Row(
            modifier = Modifier.fillMaxWidth().background(pal.header).statusBarsPadding().height(60.dp).padding(horizontal = 6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, tr("بازگشت", "Back"), tint = pal.headerText) }
            Text(tr("حساب و اتصال", "Account & Connection"), color = pal.headerText, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
        }
        HorizontalDivider(color = pal.border, thickness = 0.6.dp)

        Column(modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(20.dp).navigationBarsPadding()) {
            Row(
                modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(pal.card).padding(16.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Box(modifier = Modifier.size(11.dp).clip(CircleShape).background(if (connected) pal.ok else pal.muted))
                Spacer(Modifier.width(12.dp))
                Column {
                    Text(if (connected) tr("آمادهٔ ارسال و دریافت", "Connected & Ready") else tr("در حال برقراری ارتباط...", "Connecting..."), color = pal.text, fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                    Text(
                        if (node.isBridgeConnected) tr("متصل از طریق گرهٔ شخصی و شبکهٔ مستقیم", "Connected via Personal Bridge and direct network") else tr("ارتباط خودکار چندمسیره در پس‌زمینه فعال است", "Automatic multi-path routing active"),
                        color = pal.muted,
                        fontSize = 12.5.sp
                    )
                }
            }

            Spacer(Modifier.height(22.dp))
            var persistBg by remember { mutableStateOf(store.prefs.persistentOfflineBg) }
            Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(tr("اتصال پایدار در قطعی اینترنت", "Persistent Offline Background"), color = pal.text, fontSize = 15.sp, fontWeight = FontWeight.Medium)
                    Text(tr("فعال‌سازی سرویس دائمی فقط برای شبکهٔ محلی و زمان قطعی اینترنت (به صورت عادی خاموش و بدون اعلان اضافی)", "Keep a persistent foreground socket for local/blackout use (OFF by default for zero background notification)"), color = pal.muted, fontSize = 12.5.sp)
                }
                Switch(checked = persistBg, onCheckedChange = { enable ->
                    persistBg = enable
                    store.prefs.persistentOfflineBg = enable
                    store.save()
                    if (!enable) ir.sotto.messenger.SottoBackgroundService.stop(ctx)
                    onChanged()
                })
            }

            Spacer(Modifier.height(18.dp))
            Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(tr("پیام‌رسانی آفلاین بلوتوث", "Offline Bluetooth Messaging"), color = pal.text, fontSize = 15.sp, fontWeight = FontWeight.Medium)
                    Text(tr("ارتباط مستقیم با دستگاه‌های نزدیک بدون اینترنت", "Communicate directly with nearby devices without internet"), color = pal.muted, fontSize = 12.5.sp)
                }
                Switch(checked = btOn, onCheckedChange = { enable ->
                    if (enable) {
                        onRequestBluetoothPermission { ok ->
                            btOn = ok; store.prefs.offlineBluetoothMesh = ok; store.save()
                            if (ok) btMesh.start()
                            onChanged()
                        }
                    } else {
                        btOn = false; store.prefs.offlineBluetoothMesh = false; store.save(); btMesh.stop(); onChanged()
                    }
                })
            }

            HorizontalDivider(color = pal.border, thickness = 0.6.dp, modifier = Modifier.padding(vertical = 18.dp))
            Text(tr("گرهٔ شخصی (اختیاری)", "Personal Bridge (Optional)"), color = pal.text, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
            Text(tr("در صورت داشتن گره یا پل شخصی، نشانی آن را وارد نمایید.", "Enter your personal bridge address if you host one."), color = pal.muted, fontSize = 12.5.sp, modifier = Modifier.padding(top = 2.dp, bottom = 12.dp))
            OutlinedTextField(
                value = bridgeHost, onValueChange = { bridgeHost = it }, singleLine = true,
                label = { Text(tr("نشانی (IP:Port)", "Address (IP:Port)")) }, shape = RoundedCornerShape(14.dp), modifier = Modifier.fillMaxWidth()
            )
            Spacer(Modifier.height(10.dp))
            OutlinedTextField(
                value = bridgeSec, onValueChange = { bridgeSec = it }, singleLine = true,
                label = { Text(tr("کلید دسترسی (اختیاری)", "Access Key (Optional)")) }, shape = RoundedCornerShape(14.dp), modifier = Modifier.fillMaxWidth()
            )
            Spacer(Modifier.height(14.dp))
            Button(
                onClick = {
                    store.prefs.bridgeHost = bridgeHost.trim()
                    store.prefs.bridgeSecret = bridgeSec.trim()
                    store.save()
                    node.applyNetworkPrefs()
                    onChanged()
                    Toast.makeText(ctx, trLang(store.prefs.language, "تنظیمات اتصال ذخیره شد", "Connection settings saved"), Toast.LENGTH_SHORT).show()
                },
                colors = ButtonDefaults.buttonColors(containerColor = pal.accent),
                shape = RoundedCornerShape(24.dp)
            ) { Text(tr("ذخیره", "Save"), color = Color.White, fontWeight = FontWeight.Bold) }
        }
    }
}

@Composable
private fun SottoAboutScreen(pal: SottoPalette, onBack: () -> Unit) {
    val ctx = LocalContext.current
    val repoUrl = "https://github.com/ParshanRa/Sotto-Messenger"
    val tonAddr = "UQCRbvpLHdzU-xRklhdr8LOozGod1-9svUFxP2TRK5rElRJN"
    val isEn = LocalAppLang.current == "en"
    var updChecking by remember { mutableStateOf(false) }
    var updMsg by remember { mutableStateOf(if (isEn) "Current version: 1.0.0 — check directly from GitHub" else "نسخهٔ فعلی: 1.0.0 — بررسی مستقیم از گیت‌هاب") }
    var updUrl by remember { mutableStateOf<String?>(null) }
    var updErr by remember { mutableStateOf(false) }
    Column(modifier = Modifier.fillMaxSize().background(pal.bg)) {
        Row(
            modifier = Modifier.fillMaxWidth().background(pal.header).statusBarsPadding().height(60.dp).padding(horizontal = 6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, tr("بازگشت", "Back"), tint = pal.headerText) }
            Text(tr("دربارهٔ برنامه", "About App"), color = pal.headerText, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
        }
        HorizontalDivider(color = pal.border, thickness = 0.6.dp)
        Column(
            modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(24.dp),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Spacer(Modifier.height(10.dp))
            Box(
                modifier = Modifier
                    .size(76.dp)
                    .clip(RoundedCornerShape(20.dp))
                    .background(if (pal.isDark) Color(0xFF141311) else Color(0xFFFAF9F6))
                    .border(1.dp, pal.border, RoundedCornerShape(20.dp)),
                contentAlignment = Alignment.Center
            ) {
                androidx.compose.foundation.Canvas(modifier = Modifier.size(56.dp)) {
                    val fg = if (pal.isDark) Color(0xFFFAF9F6) else Color(0xFF141311)
                    val acc = if (pal.isDark) Color(0xFF7FB69E) else Color(0xFF1E4D3B)
                    val sw = size.minDimension * 0.095f
                    drawArc(
                        color = fg,
                        startAngle = 115f,
                        sweepAngle = 130f,
                        useCenter = false,
                        topLeft = androidx.compose.ui.geometry.Offset(size.width * 0.14f, size.height * 0.24f),
                        size = androidx.compose.ui.geometry.Size(size.width * 0.44f, size.height * 0.52f),
                        style = androidx.compose.ui.graphics.drawscope.Stroke(width = sw, cap = androidx.compose.ui.graphics.StrokeCap.Round)
                    )
                    drawArc(
                        color = acc,
                        startAngle = -65f,
                        sweepAngle = 130f,
                        useCenter = false,
                        topLeft = androidx.compose.ui.geometry.Offset(size.width * 0.42f, size.height * 0.24f),
                        size = androidx.compose.ui.geometry.Size(size.width * 0.44f, size.height * 0.52f),
                        style = androidx.compose.ui.graphics.drawscope.Stroke(width = sw, cap = androidx.compose.ui.graphics.StrokeCap.Round)
                    )
                    drawCircle(color = fg, radius = sw * 0.62f, center = androidx.compose.ui.geometry.Offset(size.width * 0.5f, size.height * 0.5f))
                }
            }
            Spacer(Modifier.height(14.dp))
            Text(tr("سوتو", "Sotto Messenger"), color = pal.text, fontSize = 22.sp, fontWeight = FontWeight.Bold)
            Spacer(Modifier.height(4.dp))
            Text(tr("نسخهٔ 1.0.0", "Version 1.0.0"), color = pal.muted, fontSize = 12.5.sp)
            Spacer(Modifier.height(14.dp))
            Text(
                tr(
                    "پیام‌رسان مستقیم، بدون سرور مرکزی و رمزنگاری‌شدهٔ سرتاسری برای ارسال امن پیام، تصویر، صدا و تماس.",
                    "Direct, serverless, end-to-end encrypted messenger for private messages, photos, voice notes, and calls."
                ),
                color = pal.muted,
                fontSize = 13.5.sp,
                lineHeight = 22.sp,
                textAlign = TextAlign.Center
            )
            Spacer(Modifier.height(22.dp))

            // GitHub Repository Card
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(16.dp))
                    .background(pal.card)
                    .border(1.dp, pal.border, RoundedCornerShape(16.dp))
                    .padding(16.dp)
            ) {
                Text(tr("مخزن گیت‌هاب", "GitHub Repository"), color = pal.text, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(4.dp))
                CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
                    Text(repoUrl, color = pal.accent, fontSize = 12.sp)
                }
                Spacer(Modifier.height(10.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(
                        onClick = {
                            try { ctx.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW, android.net.Uri.parse(repoUrl))) } catch (_: Exception) {}
                        },
                        colors = ButtonDefaults.buttonColors(containerColor = pal.accent, contentColor = Color.White),
                        shape = RoundedCornerShape(20.dp)
                    ) { Text(tr("باز کردن", "Open"), fontSize = 12.5.sp) }
                    OutlinedButton(
                        onClick = {
                            copyToClipboard(ctx, "GitHub", repoUrl, if (isEn) "GitHub link copied" else "لینک گیت‌هاب کپی شد")
                        },
                        shape = RoundedCornerShape(20.dp)
                    ) { Text(tr("کپی لینک", "Copy Link"), color = pal.text, fontSize = 12.5.sp) }
                }
            }

            Spacer(Modifier.height(14.dp))

            // TON Donation Card
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(16.dp))
                    .background(pal.card)
                    .border(1.dp, pal.border, RoundedCornerShape(16.dp))
                    .padding(16.dp)
            ) {
                Text(tr("حمایت از توسعه (شبکهٔ TON)", "Support Development (TON Network)"), color = pal.text, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(4.dp))
                CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
                    Text(tonAddr, color = pal.muted, fontSize = 11.5.sp)
                }
                Spacer(Modifier.height(10.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(
                        onClick = {
                            copyToClipboard(ctx, "TON", tonAddr, if (isEn) "TON wallet address copied" else "آدرس ولت TON کپی شد")
                        },
                        colors = ButtonDefaults.buttonColors(containerColor = pal.accent, contentColor = Color.White),
                        shape = RoundedCornerShape(20.dp)
                    ) { Text(tr("کپی آدرس ولت", "Copy Wallet"), fontSize = 12.5.sp) }
                    OutlinedButton(
                        onClick = {
                            try { ctx.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW, android.net.Uri.parse("ton://transfer/$tonAddr"))) } catch (_: Exception) {
                                copyToClipboard(ctx, "TON", tonAddr, if (isEn) "TON wallet address copied" else "آدرس ولت TON کپی شد")
                            }
                        },
                        shape = RoundedCornerShape(20.dp)
                    ) { Text(tr("کیف پول", "Open Wallet"), color = pal.text, fontSize = 12.5.sp) }
                }
            }

            Spacer(Modifier.height(14.dp))

            // In-App Update Card (GitHub Releases)
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(16.dp))
                    .background(pal.card)
                    .border(1.dp, pal.border, RoundedCornerShape(16.dp))
                    .padding(16.dp)
            ) {
                Text(tr("به‌روزرسانی برنامه", "App Updates"), color = pal.text, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(4.dp))
                Text(updMsg, color = if (updErr) pal.danger else pal.muted, fontSize = 12.5.sp)
                Spacer(Modifier.height(10.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(
                        enabled = !updChecking,
                        onClick = {
                            updChecking = true
                            updErr = false
                            updUrl = null
                            updMsg = if (isEn) "Checking GitHub..." else "در حال بررسی گیت‌هاب..."
                            Thread {
                                try {
                                    val conn = (java.net.URL("https://api.github.com/repos/ParshanRa/Sotto-Messenger/releases/latest").openConnection() as java.net.HttpURLConnection).apply {
                                        connectTimeout = 8000
                                        readTimeout = 8000
                                        setRequestProperty("User-Agent", "Sotto-Messenger/1.0.0")
                                        setRequestProperty("Accept", "application/vnd.github+json")
                                    }
                                    val json = conn.inputStream.bufferedReader().use { it.readText() }
                                    val obj = org.json.JSONObject(json)
                                    val tag = obj.optString("tag_name", "").trim()
                                    val clean = tag.removePrefix("v").removePrefix("V")
                                    val curParts = "1.0.0".split(".").map { it.toIntOrNull() ?: 0 }
                                    val newParts = clean.split(".").map { it.toIntOrNull() ?: 0 }
                                    var cmp = 0
                                    for (i in 0 until maxOf(curParts.size, newParts.size)) {
                                        val a = newParts.getOrElse(i) { 0 }
                                        val b = curParts.getOrElse(i) { 0 }
                                        if (a != b) { cmp = if (a > b) 1 else -1; break }
                                    }
                                    val primaryAbi = android.os.Build.SUPPORTED_ABIS.firstOrNull() ?: ""
                                    val wantedApk = when {
                                        primaryAbi.contains("arm64") -> "Sotto-arm64-v8a.apk"
                                        primaryAbi.contains("armeabi") -> "Sotto-armeabi-v7a.apk"
                                        else -> "Sotto-universal.apk"
                                    }
                                    var dl = obj.optString("html_url", "$repoUrl/releases/latest")
                                    val assets = obj.optJSONArray("assets")
                                    if (assets != null) {
                                        for (i in 0 until assets.length()) {
                                            val a = assets.getJSONObject(i)
                                            if (a.optString("name") == wantedApk) {
                                                dl = a.optString("browser_download_url", dl)
                                                break
                                            }
                                        }
                                    }
                                    android.os.Handler(android.os.Looper.getMainLooper()).post {
                                        updChecking = false
                                        if (cmp > 0) {
                                            updMsg = if (isEn) "New version $tag is available!" else "نسخهٔ جدید $tag موجود است!"
                                            updUrl = dl
                                        } else {
                                            updMsg = if (isEn) "You are on the latest version (v1.0.0) ✓" else "برنامه به‌روز است (نسخهٔ 1.0.0) ✓"
                                        }
                                    }
                                } catch (_: Exception) {
                                    android.os.Handler(android.os.Looper.getMainLooper()).post {
                                        updChecking = false
                                        updErr = true
                                        updMsg = if (isEn) "Could not reach GitHub." else "خطا در اتصال به گیت‌هاب."
                                    }
                                }
                            }.start()
                        },
                        shape = RoundedCornerShape(20.dp)
                    ) { Text(tr("بررسی به‌روزرسانی", "Check for Updates"), color = pal.text, fontSize = 12.5.sp) }
                    updUrl?.let { dlLink ->
                        Button(
                            onClick = {
                                try { ctx.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW, android.net.Uri.parse(dlLink))) } catch (_: Exception) {}
                            },
                            colors = ButtonDefaults.buttonColors(containerColor = pal.accent, contentColor = Color.White),
                            shape = RoundedCornerShape(20.dp)
                        ) { Text(tr("دانلود نسخهٔ جدید", "Download Update"), fontSize = 12.5.sp) }
                    }
                }
            }
            Spacer(Modifier.height(24.dp))
        }
    }
}

/* ==================== CLEAN 3-TAB ADD CONTACT HUB (QR/ID, NEARBY, ACOUSTIC CHIME ONLY!) ==================== */

@Composable
private fun ConnectHubSheet(
    pal: SottoPalette,
    store: LocalStore,
    node: PeerNode,
    audio: AndroidAudio,
    initialTab: Int,
    onRequestMicPermission: ((Boolean) -> Unit) -> Unit,
    onOpenQrScanner: () -> Unit,
    onConnected: (ContactRecord) -> Unit,
    onDismiss: () -> Unit
) {
    val ctx = LocalContext.current
    var tab by remember { mutableIntStateOf(initialTab.coerceIn(0, 2)) }
    var peerAddr by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var errMsg by remember { mutableStateOf("") }
    var listeningChime by remember { mutableStateOf(false) }

    val myInvite = remember(tab) {
        val me = store.me
        if (me != null) {
            node.createInviteLink(false, false).ifBlank {
                SottoId.encodeUniversal(me.pubKey, null, node.listenPort, null) ?: ""
            }
        } else ""
    }
    val qrBmp = remember(myInvite) {
        try {
            if (myInvite.isNotBlank()) {
                val m = QrGen.encode(myInvite)
                val sz = m.size
                val scale = (420 / maxOf(1, sz + 8)).coerceAtLeast(3)
                val dim = (sz + 8) * scale
                val bmp = Bitmap.createBitmap(dim, dim, Bitmap.Config.ARGB_8888)
                val pixels = IntArray(dim * dim) { android.graphics.Color.WHITE }
                for (y in 0 until sz) {
                    for (x in 0 until sz) {
                        if (m[y][x]) {
                            for (dy in 0 until scale) for (dx in 0 until scale) {
                                pixels[((y + 4) * scale + dy) * dim + ((x + 4) * scale + dx)] = android.graphics.Color.BLACK
                            }
                        }
                    }
                }
                bmp.setPixels(pixels, 0, dim, 0, 0, dim, dim)
                bmp
            } else null
        } catch (_: Exception) { null }
    }

    DisposableEffect(Unit) {
        onDispose { if (listeningChime) audio.stopAcousticListen() }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black.copy(alpha = 0.48f))
            .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { onDismiss() }
            .padding(horizontal = 20.dp),
        contentAlignment = Alignment.Center
    ) {
        BubblyPopoverBox(origin = TransformOrigin(0.5f, 0.5f), initialOffsetY = 22f) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .shadow(20.dp, RoundedCornerShape(24.dp))
                    .clip(RoundedCornerShape(24.dp))
                    .background(pal.surface)
                    .border(1.dp, pal.border, RoundedCornerShape(24.dp))
                    .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) {}
                    .padding(20.dp)
                    .verticalScroll(rememberScrollState())
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(tr("افزودن مخاطب", "Add Contact"), color = pal.text, fontWeight = FontWeight.Bold, fontSize = 18.sp, modifier = Modifier.weight(1f))
                    IconButton(onClick = onDismiss, modifier = Modifier.size(32.dp)) {
                        Icon(Icons.Default.Close, tr("بستن", "Close"), tint = pal.muted)
                    }
                }
                Spacer(Modifier.height(12.dp))

                // Clean 3-tab WDS pill selector: کد QR | اطراف من | نغمه صوتی
                Row(
                    modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(999.dp)).background(pal.card).padding(4.dp),
                    horizontalArrangement = Arrangement.spacedBy(4.dp)
                ) {
                    listOf(tr("کد QR", "QR Code"), tr("اطراف من", "Nearby"), tr("نغمه صوتی", "Chime")).forEachIndexed { idx, label ->
                        val active = tab == idx
                        Box(
                            modifier = Modifier
                                .weight(1f)
                                .clip(RoundedCornerShape(999.dp))
                                .background(if (active) pal.accent else Color.Transparent)
                                .bouncyClick { tab = idx; errMsg = "" }
                                .padding(vertical = 8.dp),
                            contentAlignment = Alignment.Center
                        ) {
                            Text(label, color = if (active) Color.White else pal.muted, fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold)
                        }
                    }
                }
                Spacer(Modifier.height(16.dp))

                when (tab) {
                    0 -> {
                        if (qrBmp != null) {
                            Box(
                                modifier = Modifier
                                    .align(Alignment.CenterHorizontally)
                                    .shadow(4.dp, RoundedCornerShape(18.dp))
                                    .clip(RoundedCornerShape(18.dp))
                                    .background(Color.White)
                                    .padding(10.dp)
                            ) {
                                Image(bitmap = qrBmp.asImageBitmap(), contentDescription = "QR", modifier = Modifier.size(176.dp))
                            }
                        }
                        Spacer(Modifier.height(12.dp))
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                            Button(
                                onClick = onOpenQrScanner,
                                colors = ButtonDefaults.buttonColors(containerColor = pal.accent),
                                shape = RoundedCornerShape(22.dp),
                                modifier = Modifier.weight(1f)
                            ) {
                                Icon(Icons.Default.QrCodeScanner, null, tint = Color.White, modifier = Modifier.size(18.dp))
                                Spacer(Modifier.width(6.dp))
                                Text(tr("اسکن QR", "Scan QR"), color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.Bold)
                            }
                            OutlinedButton(
                                onClick = { copyToClipboard(ctx, "id", myInvite, trLang(store.prefs.language, "شناسهٔ دعوت کپی شد", "Invite ID copied")) },
                                shape = RoundedCornerShape(22.dp),
                                modifier = Modifier.weight(1f)
                            ) {
                                Icon(Icons.Default.ContentCopy, null, tint = pal.accent, modifier = Modifier.size(17.dp))
                                Spacer(Modifier.width(6.dp))
                                Text(tr("کپی شناسه", "Copy ID"), color = pal.accent, fontSize = 13.sp)
                            }
                        }
                        Spacer(Modifier.height(14.dp))
                        OutlinedTextField(
                            value = peerAddr,
                            onValueChange = { peerAddr = it; errMsg = "" },
                            singleLine = true,
                            label = { Text(tr("شناسهٔ مخاطب را وارد کنید", "Enter contact invite ID")) },
                            placeholder = { Text("OBS-...") },
                            shape = RoundedCornerShape(14.dp),
                            modifier = Modifier.fillMaxWidth()
                        )
                        if (errMsg.isNotBlank()) {
                            Text(errMsg, color = pal.danger, fontSize = 12.sp, modifier = Modifier.padding(top = 6.dp))
                        }
                        Spacer(Modifier.height(12.dp))
                        Button(
                            enabled = !busy && peerAddr.isNotBlank(),
                            onClick = {
                                busy = true; errMsg = ""
                                Thread {
                                    val res = node.connectByAddress(peerAddr.trim())
                                    android.os.Handler(android.os.Looper.getMainLooper()).post {
                                        busy = false
                                        res.onSuccess { onConnected(it) }.onFailure { errMsg = it.message ?: trLang(store.prefs.language, "اتصال برقرار نشد", "Connection failed") }
                                    }
                                }.start()
                            },
                            colors = ButtonDefaults.buttonColors(containerColor = pal.accent),
                            shape = RoundedCornerShape(24.dp),
                            modifier = Modifier.fillMaxWidth().height(44.dp)
                        ) {
                            if (busy) CircularProgressIndicator(color = Color.White, strokeWidth = 2.dp, modifier = Modifier.size(18.dp))
                            else Text(tr("اتصال و شروع گفتگو", "Connect & Start Chat"), color = Color.White, fontWeight = FontWeight.Bold)
                        }
                    }

                    1 -> {
                        val nearby = node.getNearbyPeers()
                        LaunchedEffect(Unit) { node.triggerDiscoveryBurst() }
                        if (nearby.isEmpty()) {
                            Column(modifier = Modifier.fillMaxWidth().padding(vertical = 26.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                                Box(modifier = Modifier.size(56.dp).clip(CircleShape).background(pal.accentSoft), contentAlignment = Alignment.Center) {
                                    Icon(Icons.Default.Wifi, null, tint = pal.accent, modifier = Modifier.size(28.dp))
                                }
                                Spacer(Modifier.height(12.dp))
                                Text(tr("در حال جستجوی دستگاه‌های هم‌شبکه در وای‌فای...", "Searching for nearby devices on Wi-Fi..."), color = pal.muted, fontSize = 13.sp, textAlign = TextAlign.Center)
                            }
                        } else {
                            nearby.forEach { dp ->
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(vertical = 4.dp)
                                        .clip(RoundedCornerShape(14.dp))
                                        .background(pal.card)
                                        .bouncyClick {
                                            val c = store.upsertContact(Pc3Engine.fromHex(dp.pubHex), dp.name, dp.port, listOf(dp.ip))
                                            node.pingContactAsync(c)
                                            onConnected(c)
                                        }
                                        .padding(12.dp),
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    WaAvatar(pal, dp.pubHex, dp.name, 42.dp, null, false, true)
                                    Spacer(Modifier.width(10.dp))
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(dp.name, color = pal.text, fontWeight = FontWeight.SemiBold, fontSize = 14.5.sp)
                                        Text(tr("آمادهٔ اتصال در شبکهٔ محلی", "Ready to connect on local network"), color = pal.ok, fontSize = 12.sp)
                                    }
                                    Icon(Icons.AutoMirrored.Filled.Chat, null, tint = pal.accent, modifier = Modifier.size(20.dp))
                                }
                            }
                        }
                    }

                    else -> {
                        Text(tr("دو دستگاه را نزدیک یکدیگر قرار دهید؛ یکی نغمه را پخش کند و دیگری گوش دهد.", "Place both devices close together: one plays the chime while the other listens."), color = pal.muted, fontSize = 13.sp, lineHeight = 20.sp)
                        Spacer(Modifier.height(16.dp))
                        Button(
                            onClick = {
                                val shortAddr = node.createInviteLink(false, true)
                                val wav = AcousticChime.encodeToWav(shortAddr)
                                audio.playWavBytes(wav)
                                Toast.makeText(ctx, trLang(store.prefs.language, "در حال پخش نغمهٔ اتصال...", "Playing connection chime..."), Toast.LENGTH_SHORT).show()
                            },
                            colors = ButtonDefaults.buttonColors(containerColor = pal.accent),
                            shape = RoundedCornerShape(24.dp),
                            modifier = Modifier.fillMaxWidth().height(44.dp)
                        ) {
                            Icon(Icons.AutoMirrored.Filled.VolumeUp, null, tint = Color.White, modifier = Modifier.size(19.dp))
                            Spacer(Modifier.width(8.dp))
                            Text(tr("پخش نغمهٔ من", "Play My Chime"), color = Color.White, fontWeight = FontWeight.Bold)
                        }
                        Spacer(Modifier.height(10.dp))
                        OutlinedButton(
                            onClick = {
                                if (!listeningChime) {
                                    onRequestMicPermission { ok ->
                                        if (!ok) { errMsg = trLang(store.prefs.language, "اجازهٔ میکروفون لازم است", "Microphone permission is required"); return@onRequestMicPermission }
                                        listeningChime = true
                                        errMsg = ""
                                        val pcmAcc = ByteArrayOutputStream()
                                        audio.startAcousticListen { chunk -> synchronized(pcmAcc) { pcmAcc.write(chunk) } }
                                        Thread {
                                            Thread.sleep(4200)
                                            audio.stopAcousticListen()
                                            val rawWav = AndroidAudio.wrapWav(synchronized(pcmAcc) { pcmAcc.toByteArray() })
                                            val decoded = AcousticChime.decodeFromWav(rawWav)
                                            android.os.Handler(android.os.Looper.getMainLooper()).post {
                                                listeningChime = false
                                                if (!decoded.isNullOrBlank()) {
                                                    Thread {
                                                        val res = node.connectByAddress(decoded)
                                                        android.os.Handler(android.os.Looper.getMainLooper()).post {
                                                            res.onSuccess { onConnected(it) }.onFailure { errMsg = it.message ?: trLang(store.prefs.language, "اتصال برقرار نشد", "Connection failed") }
                                                        }
                                                    }.start()
                                                } else {
                                                    errMsg = trLang(store.prefs.language, "نغمه‌ای دریافت نشد — لطفاً نزدیک‌تر امتحان کنید", "No chime detected — try holding devices closer")
                                                }
                                            }
                                        }.start()
                                    }
                                }
                            },
                            shape = RoundedCornerShape(24.dp),
                            modifier = Modifier.fillMaxWidth().height(44.dp)
                        ) {
                            Icon(Icons.Default.Hearing, null, tint = pal.accent, modifier = Modifier.size(19.dp))
                            Spacer(Modifier.width(8.dp))
                            Text(if (listeningChime) tr("در حال شنیدن نغمه...", "Listening for chime...") else tr("شنیدن نغمهٔ مخاطب", "Listen for Contact Chime"), color = pal.accent, fontWeight = FontWeight.SemiBold)
                        }
                        if (errMsg.isNotBlank()) Text(errMsg, color = pal.danger, fontSize = 12.sp, modifier = Modifier.padding(top = 8.dp))
                    }
                }
            }
        }
    }
}

@Composable
private fun SottoForwardSheet(
    pal: SottoPalette,
    store: LocalStore,
    onPick: (ContactRecord) -> Unit,
    onDismiss: () -> Unit
) {
    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black.copy(alpha = 0.46f))
            .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { onDismiss() }
            .padding(horizontal = 24.dp),
        contentAlignment = Alignment.Center
    ) {
        BubblyPopoverBox(origin = TransformOrigin(0.5f, 0.5f), initialOffsetY = 18f) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .shadow(18.dp, RoundedCornerShape(24.dp))
                    .clip(RoundedCornerShape(24.dp))
                    .background(pal.surface)
                    .border(1.dp, pal.border, RoundedCornerShape(24.dp))
                    .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) {}
                    .padding(20.dp)
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(tr("هدایت پیام به...", "Forward message to..."), color = pal.text, fontWeight = FontWeight.Bold, fontSize = 17.sp, modifier = Modifier.weight(1f))
                    IconButton(onClick = onDismiss, modifier = Modifier.size(30.dp)) { Icon(Icons.Default.Close, tr("بستن", "Close"), tint = pal.muted) }
                }
                Spacer(Modifier.height(8.dp))
                Column(modifier = Modifier.fillMaxWidth().heightIn(max = 320.dp).verticalScroll(rememberScrollState())) {
                    store.contacts.forEach { c ->
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(12.dp))
                                .clickable { onPick(c) }
                                .padding(vertical = 9.dp, horizontal = 6.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            WaAvatar(pal, c.id, c.name, 42.dp, c.avatarB64, c.isSelf)
                            Spacer(Modifier.width(12.dp))
                            Text(if (c.isSelf) "${c.name} ${tr("(شما)", "(You)")}" else c.name, color = pal.text, fontSize = 15.sp, fontWeight = FontWeight.Medium)
                        }
                    }
                }
            }
        }
    }
}

/* ==================== SOTTO VOICE CALL OVERLAY ==================== */

@Composable
private fun SottoCallOverlay(
    pal: SottoPalette,
    callState: CallUiState,
    isMuted: Boolean,
    onAccept: () -> Unit,
    onToggleMute: () -> Unit,
    onHangup: () -> Unit
) {
    var elapsed by remember { mutableLongStateOf(0L) }
    LaunchedEffect(callState.connected, callState.startedAt) {
        while (callState.connected && callState.startedAt > 0L) {
            elapsed = (System.currentTimeMillis() - callState.startedAt) / 1000L
            delay(500)
        }
    }
    Column(
        modifier = Modifier.fillMaxSize().background(Color(0xFF161717)).systemBarsPadding().padding(32.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.SpaceBetween
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.padding(top = 40.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Default.Lock, null, tint = Color(0x99FFFFFF), modifier = Modifier.size(14.dp))
                Spacer(Modifier.width(5.dp))
                Text(tr("رمزنگاری سرتاسری", "End-to-end encrypted"), color = Color(0x99FFFFFF), fontSize = 12.sp)
            }
            Spacer(Modifier.height(26.dp))
            WaAvatar(pal, callState.peerId, callState.peerName, 114.dp)
            Spacer(Modifier.height(18.dp))
            Text(callState.peerName, color = Color.White, fontSize = 24.sp, fontWeight = FontWeight.Bold)
            Spacer(Modifier.height(6.dp))
            Text(
                text = when {
                    callState.connected -> String.format(Locale.US, "%02d:%02d", elapsed / 60, elapsed % 60)
                    callState.incoming -> tr("تماس صوتی ورودی...", "Incoming voice call...")
                    else -> tr("در حال برقراری تماس...", "Ringing...")
                },
                color = Color(0x99FFFFFF),
                fontSize = 15.sp
            )
        }

        Row(horizontalArrangement = Arrangement.spacedBy(28.dp), verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(bottom = 32.dp)) {
            if (callState.connected) {
                Box(
                    modifier = Modifier
                        .size(58.dp)
                        .clip(CircleShape)
                        .background(if (isMuted) Color.White else Color(0xFF242626))
                        .bouncyClick { onToggleMute() },
                    contentAlignment = Alignment.Center
                ) {
                    Icon(if (isMuted) Icons.Default.MicOff else Icons.Default.Mic, "بی‌صدا", tint = if (isMuted) Color.Black else Color.White, modifier = Modifier.size(26.dp))
                }
            }
            if (callState.incoming && !callState.connected) {
                Box(
                    modifier = Modifier
                        .size(64.dp)
                        .clip(CircleShape)
                        .background(Color(0xFF1DAA61))
                        .bouncyClick { onAccept() },
                    contentAlignment = Alignment.Center
                ) {
                    Icon(Icons.Default.Call, "پاسخ", tint = Color.White, modifier = Modifier.size(28.dp))
                }
            }
            Box(
                modifier = Modifier
                    .size(64.dp)
                    .clip(CircleShape)
                    .background(Color(0xFFEA0038))
                    .bouncyClick { onHangup() },
                contentAlignment = Alignment.Center
            ) {
                Icon(Icons.Default.CallEnd, "قطع تماس", tint = Color.White, modifier = Modifier.size(28.dp))
            }
        }
    }
}

/* ==================== PRE-SEND PHOTO EDITOR: MARKER, ZOOM, CROP (Item 17) ==================== */

private data class EditorStroke(val color: Color, val widthPx: Float, val points: List<Offset>)

@Composable
private fun SottoPhotoEditorOverlay(
    pal: SottoPalette,
    rawBytes: ByteArray,
    replyPreview: String,
    onCancel: () -> Unit,
    onSend: (ByteArray, String) -> Unit
) {
    val srcBmp = remember(rawBytes) {
        try { BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size) } catch (_: Exception) { null }
    }
    var caption by remember { mutableStateOf("") }
    var markerActive by remember { mutableStateOf(false) }
    var markerColor by remember { mutableStateOf(Color(0xFFFF3B30)) }
    var zoom by remember { mutableFloatStateOf(1f) }
    var cropMode by remember { mutableIntStateOf(0) } // 0=Original, 1=1:1, 2=4:3, 3=16:9
    val strokes = remember { mutableStateListOf<EditorStroke>() }
    var activePoints by remember { mutableStateOf<List<Offset>>(emptyList()) }
    var canvasW by remember { mutableFloatStateOf(1f) }
    var canvasH by remember { mutableFloatStateOf(1f) }

    val markerColors = listOf(Color(0xFFFF3B30), Color(0xFFFFCC00), Color(0xFF34C759), Color(0xFF0A84FF), Color.White)

    fun renderEditedBytes(): ByteArray {
        val bmp = srcBmp ?: return rawBytes
        return try {
            // 1. Apply crop aspect ratio
            val targetRatio = when (cropMode) {
                1 -> 1f
                2 -> 4f / 3f
                3 -> 16f / 9f
                else -> bmp.width.toFloat() / bmp.height.coerceAtLeast(1).toFloat()
            }
            val srcRatio = bmp.width.toFloat() / bmp.height.coerceAtLeast(1).toFloat()
            var cropW = bmp.width
            var cropH = bmp.height
            if (cropMode != 0) {
                if (srcRatio > targetRatio) {
                    cropW = (bmp.height * targetRatio).toInt().coerceIn(1, bmp.width)
                } else {
                    cropH = (bmp.width / targetRatio).toInt().coerceIn(1, bmp.height)
                }
            }
            // 2. Apply zoom (centered crop)
            val zW = (cropW / zoom).toInt().coerceIn(1, bmp.width)
            val zH = (cropH / zoom).toInt().coerceIn(1, bmp.height)
            val x0 = ((bmp.width - zW) / 2).coerceAtLeast(0)
            val y0 = ((bmp.height - zH) / 2).coerceAtLeast(0)
            val outBmp = Bitmap.createBitmap(bmp, x0, y0, zW, zH).copy(Bitmap.Config.ARGB_8888, true)

            // 3. Draw marker strokes mapped from canvas coordinates
            if (strokes.isNotEmpty() && canvasW > 1f && canvasH > 1f) {
                val c = android.graphics.Canvas(outBmp)
                val sx = outBmp.width.toFloat() / canvasW
                val sy = outBmp.height.toFloat() / canvasH
                val paint = android.graphics.Paint().apply {
                    isAntiAlias = true
                    style = android.graphics.Paint.Style.STROKE
                    strokeCap = android.graphics.Paint.Cap.ROUND
                    strokeJoin = android.graphics.Paint.Join.ROUND
                }
                for (st in strokes) {
                    if (st.points.size < 2) continue
                    paint.color = st.color.toArgb()
                    paint.strokeWidth = st.widthPx * ((sx + sy) / 2f)
                    val p = android.graphics.Path()
                    p.moveTo(st.points[0].x * sx, st.points[0].y * sy)
                    for (i in 1 until st.points.size) {
                        p.lineTo(st.points[i].x * sx, st.points[i].y * sy)
                    }
                    c.drawPath(p, paint)
                }
            }
            val baos = ByteArrayOutputStream()
            outBmp.compress(Bitmap.CompressFormat.JPEG, 88, baos)
            baos.toByteArray()
        } catch (_: Exception) {
            rawBytes
        }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(Color(0xFF0A0A0A))
            .systemBarsPadding()
            .imePadding()
    ) {
        // Top Toolbar: Close, Marker, Undo, Zoom-, Zoom+, Crop
        Row(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            IconButton(onClick = onCancel) {
                Icon(Icons.Default.Close, tr("انصراف", "Cancel"), tint = Color.White)
            }
            Spacer(Modifier.weight(1f))
            IconButton(
                onClick = { markerActive = !markerActive },
                modifier = Modifier.clip(CircleShape).background(if (markerActive) pal.accent else Color.Transparent)
            ) {
                Icon(Icons.Default.Brush, tr("ماژیک", "Marker"), tint = Color.White)
            }
            if (strokes.isNotEmpty()) {
                IconButton(onClick = { strokes.removeAt(strokes.lastIndex) }) {
                    Icon(Icons.Default.Undo, tr("بازگشت", "Undo"), tint = Color.White)
                }
            }
            IconButton(onClick = { zoom = (zoom - 0.25f).coerceAtLeast(1f) }) {
                Icon(Icons.Default.ZoomOut, tr("کوچک‌نمایی", "Zoom Out"), tint = Color.White)
            }
            Text("${String.format(Locale.US, "%.1f", zoom)}x", color = Color.White, fontSize = 12.sp)
            IconButton(onClick = { zoom = (zoom + 0.25f).coerceAtMost(3f) }) {
                Icon(Icons.Default.ZoomIn, tr("بزرگ‌نمایی", "Zoom In"), tint = Color.White)
            }
            IconButton(onClick = { cropMode = (cropMode + 1) % 4 }) {
                Icon(Icons.Default.Crop, tr("برش", "Crop"), tint = if (cropMode != 0) pal.accent else Color.White)
            }
        }

        // Crop ratio indicator + Marker color palette
        Row(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 2.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            val cropLabel = when (cropMode) {
                1 -> tr("برش: ۱:۱", "Crop: 1:1")
                2 -> tr("برش: ۴:۳", "Crop: 4:3")
                3 -> tr("برش: ۱۶:۹", "Crop: 16:9")
                else -> tr("برش: اصلی", "Crop: Original")
            }
            Text(cropLabel, color = Color.White.copy(alpha = 0.78f), fontSize = 12.sp)
            if (markerActive) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    markerColors.forEach { col ->
                        Box(
                            modifier = Modifier
                                .size(24.dp)
                                .clip(CircleShape)
                                .background(col)
                                .border(if (markerColor == col) 2.5.dp else 1.dp, Color.White, CircleShape)
                                .clickable { markerColor = col }
                        )
                    }
                }
            }
        }

        // Image Preview + Freehand Marker Canvas
        Box(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .padding(12.dp),
            contentAlignment = Alignment.Center
        ) {
            val aspectMod = when (cropMode) {
                1 -> Modifier.aspectRatio(1f)
                2 -> Modifier.aspectRatio(4f / 3f)
                3 -> Modifier.aspectRatio(16f / 9f)
                else -> Modifier.fillMaxSize()
            }
            Box(
                modifier = aspectMod
                    .clip(RoundedCornerShape(10.dp))
                    .background(Color.Black),
                contentAlignment = Alignment.Center
            ) {
                if (srcBmp != null) {
                    Image(
                        bitmap = srcBmp.asImageBitmap(),
                        contentDescription = null,
                        contentScale = if (cropMode == 0) ContentScale.Fit else ContentScale.Crop,
                        modifier = Modifier
                            .fillMaxSize()
                            .graphicsLayer { scaleX = zoom; scaleY = zoom }
                    )
                }
                Canvas(
                    modifier = Modifier
                        .fillMaxSize()
                        .pointerInput(markerActive, markerColor) {
                            if (markerActive) {
                                detectDragGestures(
                                    onDragStart = { offset -> activePoints = listOf(offset) },
                                    onDrag = { change, _ ->
                                        change.consume()
                                        activePoints = activePoints + change.position
                                    },
                                    onDragEnd = {
                                        if (activePoints.size >= 2) {
                                            strokes.add(EditorStroke(markerColor, 9f, activePoints))
                                        }
                                        activePoints = emptyList()
                                    },
                                    onDragCancel = { activePoints = emptyList() }
                                )
                            }
                        }
                ) {
                    canvasW = size.width
                    canvasH = size.height
                    for (st in strokes) {
                        if (st.points.size < 2) continue
                        val p = Path().apply {
                            moveTo(st.points[0].x, st.points[0].y)
                            for (i in 1 until st.points.size) lineTo(st.points[i].x, st.points[i].y)
                        }
                        drawPath(p, color = st.color, style = Stroke(width = st.widthPx, cap = StrokeCap.Round, join = StrokeJoin.Round))
                    }
                    if (activePoints.size >= 2) {
                        val p = Path().apply {
                            moveTo(activePoints[0].x, activePoints[0].y)
                            for (i in 1 until activePoints.size) lineTo(activePoints[i].x, activePoints[i].y)
                        }
                        drawPath(p, color = markerColor, style = Stroke(width = 9f, cap = StrokeCap.Round, join = StrokeJoin.Round))
                    }
                }
            }
        }

        // Reply indicator (Item 5)
        if (replyPreview.isNotBlank()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 14.dp, vertical = 2.dp)
                    .clip(RoundedCornerShape(10.dp))
                    .background(Color.White.copy(alpha = 0.12f))
                    .padding(horizontal = 10.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(Icons.AutoMirrored.Filled.Reply, null, tint = pal.accent, modifier = Modifier.size(15.dp))
                Spacer(Modifier.width(6.dp))
                Text(replyPreview, color = Color.White.copy(alpha = 0.85f), fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }

        // Caption + Send Button
        Row(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Row(
                modifier = Modifier
                    .weight(1f)
                    .height(46.dp)
                    .clip(RoundedCornerShape(23.dp))
                    .background(Color(0xFF1F2224))
                    .padding(horizontal = 16.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                BasicTextField(
                    value = caption,
                    onValueChange = { caption = it },
                    singleLine = true,
                    textStyle = TextStyle(color = Color.White, fontSize = 14.5.sp, fontFamily = VazirmatnFamily),
                    cursorBrush = SolidColor(pal.accent),
                    modifier = Modifier.weight(1f),
                    decorationBox = { inner ->
                        if (caption.isEmpty()) Text(tr("افزودن توضیح...", "Add a caption..."), color = Color.White.copy(alpha = 0.5f), fontSize = 14.5.sp)
                        inner()
                    }
                )
            }
            Spacer(Modifier.width(8.dp))
            Box(
                modifier = Modifier
                    .size(48.dp)
                    .clip(CircleShape)
                    .background(pal.accent)
                    .bouncyClick { onSend(renderEditedBytes(), caption.trim()) },
                contentAlignment = Alignment.Center
            ) {
                Icon(Icons.AutoMirrored.Filled.Send, tr("ارسال", "Send"), tint = Color.White, modifier = Modifier.size(22.dp))
            }
        }
    }
}
