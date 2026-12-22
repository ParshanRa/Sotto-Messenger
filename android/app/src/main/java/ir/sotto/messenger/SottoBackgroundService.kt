package ir.sotto.messenger

import android.app.Notification
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder

/**
 * Ultra-low-power background service keeping Obsidian's direct messaging socket alive
 * without showing an intrusive notification while the app is in foreground, and using
 * a silent, deferred IMPORTANCE_MIN channel in background so incoming messages still
 * deliver instant high-priority notifications.
 */
class SottoBackgroundService : Service() {
    companion object {
        private const val NOTIF_ID = 1001
        private const val ACTION_STOP = "ir.sotto.messenger.ACTION_STOP_BG"
        private const val ACTION_FG_QUIET = "ir.sotto.messenger.ACTION_FG_QUIET"
        private const val ACTION_HIDE_NOTIF = "ir.sotto.messenger.ACTION_HIDE_NOTIF"

        fun start(ctx: Context) {
            try {
                val i = Intent(ctx, SottoBackgroundService::class.java).apply {
                    action = if (SottoRuntime.uiForeground) ACTION_HIDE_NOTIF else ACTION_FG_QUIET
                }
                if (!SottoRuntime.uiForeground && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    ctx.startForegroundService(i)
                } else {
                    ctx.startService(i)
                }
            } catch (_: Exception) {}
        }

        fun setBackgroundActive(ctx: Context, inBackground: Boolean) {
            try {
                val i = Intent(ctx, SottoBackgroundService::class.java).apply {
                    action = if (inBackground) ACTION_FG_QUIET else ACTION_HIDE_NOTIF
                }
                if (inBackground && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    ctx.startForegroundService(i)
                } else {
                    ctx.startService(i)
                }
            } catch (_: Exception) {}
        }

        fun stop(ctx: Context) {
            try { ctx.stopService(Intent(ctx, SottoBackgroundService::class.java)) } catch (_: Exception) {}
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            SottoRuntime.node.stop()
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }

        SottoRuntime.ensureInit(applicationContext)
        if (SottoRuntime.store.hasIdentity) {
            SottoRuntime.node.start(SottoRuntime.store.prefs.listenPort)
        }

        if (intent?.action == ACTION_HIDE_NOTIF) {
            try { stopForeground(STOP_FOREGROUND_REMOVE) } catch (_: Exception) {}
            return START_STICKY
        }

        val isEn = SottoRuntime.store.prefs.language == "en"
        val openPi = PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java).apply { this.flags = Intent.FLAG_ACTIVITY_SINGLE_TOP },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val builder = Notification.Builder(this, SottoRuntime.CH_BG)
            .setSmallIcon(R.drawable.ic_stat_sotto)
            .setContentTitle(if (isEn) "Sotto" else "سوتو")
            .setContentText(if (isEn) "Listening for new messages" else "آماده برای دریافت پیام‌های جدید")
            .setOngoing(true)
            .setShowWhen(false)
            .setVisibility(Notification.VISIBILITY_SECRET)
            .setContentIntent(openPi)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_DEFERRED)
        }

        val notif = builder.build()

        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIF_ID, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            } else {
                startForeground(NOTIF_ID, notif)
            }
        } catch (_: Exception) {}

        return START_STICKY
    }
}
