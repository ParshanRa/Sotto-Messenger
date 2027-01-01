package ir.sotto.messenger

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat

/**
 * Serverless background P2P keep-alive & local encrypted notification helper.
 *
 * Uses Android's deferred dataSync foreground service + JobScheduler recovery
 * so Sotto's Flutter/Dart P2P + Blind Relay sockets stay reachable when the app
 * is backgrounded or closed — with ZERO central push servers (no FCM) and ZERO
 * metadata or plaintext ever shared with relays.
 */
class SottoBackgroundService : Service() {
    companion object {
        const val CHANNEL_BG = "sotto_bg_sync"
        const val CHANNEL_MSG = "sotto_messages"
        private const val FG_NOTIF_ID = 48201

        fun ensureChannels(ctx: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

            if (nm.getNotificationChannel(CHANNEL_BG) == null) {
                val bg = NotificationChannel(
                    CHANNEL_BG,
                    "Sotto Background Sync",
                    NotificationManager.IMPORTANCE_MIN
                ).apply {
                    description = "Keeps encrypted P2P and Blind Relay delivery active"
                    setShowBadge(false)
                    setSound(null, null)
                    enableVibration(false)
                }
                nm.createNotificationChannel(bg)
            }

            if (nm.getNotificationChannel(CHANNEL_MSG) == null) {
                val msg = NotificationChannel(
                    CHANNEL_MSG,
                    "Sotto Messages",
                    NotificationManager.IMPORTANCE_HIGH
                ).apply {
                    description = "Incoming encrypted messages"
                    enableVibration(true)
                    setShowBadge(true)
                }
                nm.createNotificationChannel(msg)
            }
        }

        fun start(ctx: Context) {
            ensureChannels(ctx)
            SottoSyncJobService.schedule(ctx)
            val intent = Intent(ctx, SottoBackgroundService::class.java)
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    ctx.startForegroundService(intent)
                } else {
                    ctx.startService(intent)
                }
            } catch (_: Exception) {
                // On Android 12+ background-start restrictions, JobScheduler handles wake-up cleanly
            }
        }

        fun stop(ctx: Context) {
            try {
                ctx.stopService(Intent(ctx, SottoBackgroundService::class.java))
            } catch (_: Exception) {}
        }

        fun showMessageNotification(ctx: Context, peerId: String, title: String, body: String) {
            ensureChannels(ctx)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val granted = ContextCompat.checkSelfPermission(
                    ctx,
                    Manifest.permission.POST_NOTIFICATIONS
                ) == PackageManager.PERMISSION_GRANTED
                if (!granted) return
            }

            val openIntent = Intent(ctx, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                putExtra("peerId", peerId)
            }
            val piFlags = PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
            val pi = PendingIntent.getActivity(ctx, peerId.hashCode(), openIntent, piFlags)

            val notif = NotificationCompat.Builder(ctx, CHANNEL_MSG)
                .setSmallIcon(R.mipmap.ic_launcher)
                .setContentTitle(title.ifBlank { "Sotto" })
                .setContentText(body)
                .setStyle(NotificationCompat.BigTextStyle().bigText(body))
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setCategory(NotificationCompat.CATEGORY_MESSAGE)
                .setAutoCancel(true)
                .setContentIntent(pi)
                .build()

            val notifId = 50000 + (peerId.hashCode() and 0x3FFF)
            try {
                NotificationManagerCompat.from(ctx).notify(notifId, notif)
            } catch (_: SecurityException) {}
        }

        fun clearNotification(ctx: Context, peerId: String) {
            val nm = NotificationManagerCompat.from(ctx)
            if (peerId.isBlank()) {
                nm.cancelAll()
            } else {
                val notifId = 50000 + (peerId.hashCode() and 0x3FFF)
                nm.cancel(notifId)
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        ensureChannels(this)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        ensureChannels(this)
        val openIntent = Intent(this, MainActivity::class.java).apply {
            this.flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val piFlags = PendingIntent.FLAG_UPDATE_CURRENT or
            (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
        val pi = PendingIntent.getActivity(this, 0, openIntent, piFlags)

        val builder = NotificationCompat.Builder(this, CHANNEL_BG)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("Sotto")
            .setContentText("Encrypted P2P & Blind Relay active")
            .setOngoing(true)
            .setSilent(true)
            .setPriority(NotificationCompat.PRIORITY_MIN)
            .setContentIntent(pi)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_DEFERRED)
        }
        val notif = builder.build()

        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    FG_NOTIF_ID,
                    notif,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
                )
            } else {
                startForeground(FG_NOTIF_ID, notif)
            }
        } catch (_: Exception) {}

        return START_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
