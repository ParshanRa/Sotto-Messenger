package ir.sotto.messenger

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiManager
import android.os.Build
import ir.sotto.messenger.audio.AndroidAudio
import ir.sotto.messenger.data.LocalStore
import ir.sotto.messenger.net.CallSignal
import ir.sotto.messenger.net.OfflineBluetoothMesh
import ir.sotto.messenger.net.PeerNode

/**
 * Process-wide singleton runtime for Obsidian Android so PeerNode stays alive
 * cleanly in the background (via SottoBackgroundService) even when MainActivity is minimized or closed.
 */
object SottoRuntime {
    const val CH_BG = "obsidian_bg"
    const val CH_MSG = "obsidian_msg_v3"

    @Volatile private var initialized = false
    lateinit var appContext: Context; private set
    lateinit var store: LocalStore; private set
    lateinit var node: PeerNode; private set
    lateinit var btMesh: OfflineBluetoothMesh; private set
    val audio = AndroidAudio()

    @Volatile var uiForeground: Boolean = false
        private set
    private var multicastLock: WifiManager.MulticastLock? = null

    var onUiRefresh: (() -> Unit)? = null
    var onUiCallSignal: ((CallSignal) -> Unit)? = null

    fun ensureInit(context: Context) {
        if (initialized) return
        synchronized(this) {
            if (initialized) return
            appContext = context.applicationContext
            ir.sotto.messenger.crypto.WireCodec.init(appContext)
            ensureChannels(appContext)
            store = LocalStore(appContext)
            node = PeerNode(store)
            btMesh = OfflineBluetoothMesh(appContext, store, node)
            btMesh.onPeersChanged = { onUiRefresh?.invoke() }

            // Instant Wi-Fi <-> 4G <-> VPN switch detection (evicts stale TCP/Relay sockets & flushes outbox!)
            try {
                val cm = appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                val req = NetworkRequest.Builder()
                    .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                    .removeCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
                    .build()
                cm?.registerNetworkCallback(req, object : ConnectivityManager.NetworkCallback() {
                    override fun onAvailable(network: Network) {
                        if (!store.hasIdentity) return
                        Thread({
                            node.onNetworkChanged()
                            onUiRefresh?.invoke()
                        }, "obs-net-up").apply { isDaemon = true; start() }
                    }
                    override fun onLost(network: Network) {
                        if (!store.hasIdentity) return
                        Thread({
                            node.sendDiscoveryBye()
                            node.onNetworkChanged()
                            onUiRefresh?.invoke()
                        }, "obs-net-lost").apply { isDaemon = true; start() }
                    }
                })
            } catch (_: Exception) {}

            node.onMessageReceived = { m ->
                onUiRefresh?.invoke()
                val viewingThisChat = uiForeground && node.activeChatPeerId == m.peerId
                if (viewingThisChat) {
                    cancelPeerNotification(m.peerId)
                    store.findContact(m.peerId)?.let { if (it.unread > 0) { it.unread = 0; store.save() } }
                } else {
                    val sender = store.findContact(m.peerId)
                    if (sender == null || !sender.muted) {
                        val isEn = store.prefs.language == "en"
                        val title = sender?.name ?: if (isEn) "New message" else "پیام جدید"
                        val body = when (m.kind) {
                            "text" -> m.body
                            "voice" -> if (isEn) "Voice message" else "پیام صوتی"
                            "image" -> if (isEn) "Photo" else "تصویر"
                            "intro" -> if (isEn) "Contact shared: ${m.introName}" else "معرفی مخاطب: ${m.introName}"
                            else -> if (isEn) "File: ${m.fileName}" else "فایل: ${m.fileName}"
                        }
                        postAlertNotification(title, body, (m.peerId.hashCode() and 0x7FFF) + 100, m.peerId)
                    }
                }
            }
            node.onMessageUpdated = { onUiRefresh?.invoke() }
            node.onContactAdded = { c ->
                onUiRefresh?.invoke()
                if (!uiForeground) {
                    val isEn = store.prefs.language == "en"
                    postAlertNotification(
                        if (isEn) "New contact connected" else "مخاطب جدید متصل شد",
                        if (isEn) "${c.name} has been added to your contacts." else "${c.name} به فهرست مخاطبین شما اضافه شد.",
                        (c.id.hashCode() and 0x7FFF) + 500,
                        c.id
                    )
                }
            }
            node.onPeerDiscovered = { onUiRefresh?.invoke() }
            node.onPeerStatusChanged = { onUiRefresh?.invoke() }
            node.onCallAudioReceived = { pcm -> audio.playCallFrame(pcm) }
            node.onCallSignal = { sig ->
                onUiCallSignal?.invoke(sig)
                if (!uiForeground && sig.action == "ring") {
                    val isEn = store.prefs.language == "en"
                    postAlertNotification(
                        if (isEn) "Incoming voice call" else "تماس صوتی ورودی",
                        if (isEn) "Voice call from ${sig.peerName}" else "تماس صوتی از ${sig.peerName}",
                        9999,
                        sig.peerId
                    )
                }
            }

            initialized = true
        }
    }

    fun startNodeAndService() {
        if (!initialized || !store.hasIdentity) return
        node.start(store.prefs.listenPort)
        btMesh.start()
        SottoSyncJobService.schedule(appContext)
        if (store.prefs.persistentOfflineBg) {
            SottoBackgroundService.start(appContext)
        } else {
            SottoBackgroundService.stop(appContext)
        }
    }

    fun setUiForeground(fg: Boolean) {
        uiForeground = fg
        if (initialized) {
            node.backgroundMode = !fg
            try {
                if (fg) {
                    val wm = appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                    if (multicastLock == null && wm != null) {
                        multicastLock = wm.createMulticastLock("obsidian-radar").apply { setReferenceCounted(false) }
                    }
                    if (multicastLock?.isHeld == false) multicastLock?.acquire()
                } else {
                    if (multicastLock?.isHeld == true) multicastLock?.release()
                }
            } catch (_: Exception) {}
            if (fg && store.hasIdentity) {
                SottoBackgroundService.setBackgroundActive(appContext, false)
                node.broadcastPresence(true, 0L)
                node.triggerDiscoveryBurst()
                Thread({ node.flushPendingOutbox(null) }, "obs-fg-flush").apply { isDaemon = true; start() }
            } else if (!fg && store.hasIdentity) {
                node.activeChatPeerId = null
                node.broadcastPresence(false, 350L)
                SottoSyncJobService.schedule(appContext)
                if (store.prefs.persistentOfflineBg) {
                    SottoBackgroundService.setBackgroundActive(appContext, true)
                } else {
                    SottoBackgroundService.stop(appContext)
                }
            }
        }
    }

    fun ensureChannels(ctx: Context) {
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        if (nm.getNotificationChannel(CH_BG) == null) {
            nm.createNotificationChannel(
                NotificationChannel(CH_BG, "اتصال پس‌زمینه", NotificationManager.IMPORTANCE_MIN).apply {
                    description = "نگهداری اتصال کم‌مصرف برای دریافت پیام در پس‌زمینه"
                    setShowBadge(false)
                    setSound(null, null)
                    enableVibration(false)
                    lockscreenVisibility = Notification.VISIBILITY_SECRET
                }
            )
        }
        if (nm.getNotificationChannel(CH_MSG) == null) {
            val soundUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
            val audioAttrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build()
            nm.createNotificationChannel(
                NotificationChannel(CH_MSG, "Messages & Calls", NotificationManager.IMPORTANCE_HIGH).apply {
                    description = "Alerts for new messages, contacts, and voice calls"
                    setSound(soundUri, audioAttrs)
                    enableVibration(true)
                    vibrationPattern = longArrayOf(0L, 180L, 90L, 180L)
                    enableLights(true)
                    setShowBadge(true)
                    lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                }
            )
        }
    }

    fun cancelPeerNotification(peerId: String) {
        try {
            val nm = appContext.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            nm.cancel((peerId.hashCode() and 0x7FFF) + 100)
        } catch (_: Exception) {}
    }

    fun postAlertNotification(title: String, text: String, id: Int, openPeerId: String? = null) {
        try {
            ensureChannels(appContext)
            val nm = appContext.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            val openIntent = Intent(appContext, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
                if (!openPeerId.isNullOrBlank()) putExtra("open_peer_id", openPeerId)
            }
            val pi = PendingIntent.getActivity(
                appContext, id, openIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            val soundUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
            @Suppress("DEPRECATION")
            val notif = Notification.Builder(appContext, CH_MSG)
                .setSmallIcon(R.drawable.ic_stat_sotto)
                .setContentTitle(title)
                .setContentText(text)
                .setStyle(Notification.BigTextStyle().bigText(text))
                .setCategory(Notification.CATEGORY_MESSAGE)
                .setVisibility(Notification.VISIBILITY_PUBLIC)
                .setPriority(Notification.PRIORITY_HIGH)
                .setDefaults(Notification.DEFAULT_ALL)
                .setSound(soundUri)
                .setShowWhen(true)
                .setAutoCancel(true)
                .setContentIntent(pi)
                .build()
            nm.notify(id, notif)
        } catch (_: Exception) {}
    }

    fun shutdownCompletely() {
        if (!initialized) return
        audio.release()
        btMesh.stop()
        node.stop()
        SottoBackgroundService.stop(appContext)
    }
}
