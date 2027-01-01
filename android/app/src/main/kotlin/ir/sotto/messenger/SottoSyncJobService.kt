package ir.sotto.messenger

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context

/**
 * Periodic + network-recovery JobService that wakes SottoBackgroundService
 * after Doze/OEM kill or network reconnection — zero central servers required.
 */
class SottoSyncJobService : JobService() {
    companion object {
        private const val JOB_ID = 48291

        fun schedule(ctx: Context) {
            try {
                val js = ctx.getSystemService(Context.JOB_SCHEDULER_SERVICE) as? JobScheduler ?: return
                val info = JobInfo.Builder(
                    JOB_ID,
                    ComponentName(ctx, SottoSyncJobService::class.java)
                )
                    .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                    .setPeriodic(15L * 60L * 1000L)
                    .setPersisted(true)
                    .build()
                js.schedule(info)
            } catch (_: Exception) {}
        }
    }

    override fun onStartJob(params: JobParameters?): Boolean {
        SottoBackgroundService.start(applicationContext)
        jobFinished(params, false)
        return false
    }

    override fun onStopJob(params: JobParameters?): Boolean = false
}
