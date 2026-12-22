package ir.sotto.messenger

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.os.Build

/**
 * Silent, zero-notification Android JobScheduler background wake-up service.
 * Keeps battery usage near 0% and NEVER shows a persistent "Listening..." notification,
 * while waking up periodically and on network recovery to receive pending messages
 * and deliver real message notifications.
 */
class SottoSyncJobService : JobService() {
    companion object {
        private const val JOB_ID = 48291

        fun schedule(ctx: Context) {
            try {
                val js = ctx.getSystemService(Context.JOB_SCHEDULER_SERVICE) as? JobScheduler ?: return
                val comp = ComponentName(ctx, SottoSyncJobService::class.java)
                val b = JobInfo.Builder(JOB_ID, comp)
                    .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                    .setPersisted(true)
                    .setPeriodic(15L * 60L * 1000L)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    b.setRequiresBatteryNotLow(false)
                }
                js.schedule(b.build())
            } catch (_: Exception) {}
        }

        fun cancel(ctx: Context) {
            try {
                val js = ctx.getSystemService(Context.JOB_SCHEDULER_SERVICE) as? JobScheduler ?: return
                js.cancel(JOB_ID)
            } catch (_: Exception) {}
        }
    }

    override fun onStartJob(params: JobParameters?): Boolean {
        Thread({
            try {
                SottoRuntime.ensureInit(applicationContext)
                if (SottoRuntime.store.hasIdentity) {
                    SottoRuntime.node.backgroundMode = !SottoRuntime.uiForeground
                    SottoRuntime.node.start(SottoRuntime.store.prefs.listenPort)
                    SottoRuntime.node.flushPendingOutbox(null)
                    // Give relay/bridge 4 seconds to deliver any queued encrypted messages silently
                    Thread.sleep(4000)
                }
            } catch (_: Exception) {
            } finally {
                jobFinished(params, false)
            }
        }, "obs-bg-job").apply { isDaemon = true; start() }
        return true
    }

    override fun onStopJob(params: JobParameters?): Boolean = true
}
