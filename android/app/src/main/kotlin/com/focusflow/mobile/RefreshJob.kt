package com.focusflow.mobile

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor.DartEntrypoint
import io.flutter.plugin.common.MethodChannel

/**
 * Asks the server what has changed while the app is closed, for reminders can be set, moved
 * and deleted on the web. Dart does the work (lib/background.dart), with the code that the
 * open app has for it.
 *
 * About once an hour, but Android decides: it waits for a network, does the jobs of all
 * apps together, and lets an app that is hardly opened wait for up to a day.
 */
class RefreshJob : JobService() {

    private var engine: FlutterEngine? = null
    private var job: JobParameters? = null

    override fun onStartJob(job: JobParameters): Boolean {
        // The app on the screen knows more: it has what is not sent yet.
        if (MainActivity.onScreen) return false
        this.job = job
        running = this

        val loader = FlutterInjector.instance().flutterLoader()
        loader.startInitialization(applicationContext)
        loader.ensureInitializationComplete(applicationContext, null)
        engine = FlutterEngine(applicationContext).also {
            MethodChannel(it.dartExecutor.binaryMessenger, "focusflow/refresh")
                .setMethodCallHandler { call, result ->
                    when (call.method) {
                        "done" -> {
                            result.success(null)
                            // Not from within its own call.
                            Handler(Looper.getMainLooper()).post { finish() }
                        }
                        else -> result.notImplemented()
                    }
                }
            it.dartExecutor.executeDartEntrypoint(
                DartEntrypoint(
                    loader.findAppBundlePath(),
                    "package:focusflow_mobile/background.dart",
                    "refreshReminders",
                ),
            )
        }
        return true
    }

    /** Android wants it to end, for want of a network for instance. The next one will do. */
    override fun onStopJob(job: JobParameters): Boolean {
        this.job = null
        finish()
        return false
    }

    private fun finish() {
        engine?.destroy()
        engine = null
        if (running === this) running = null
        job?.let { jobFinished(it, false) }
        job = null
    }

    companion object {
        private var running: RefreshJob? = null

        /** The app comes to the screen. An answer from before that must not undo what happens there. */
        fun giveWay() = running?.finish()

        private const val ID = 1
        private const val EVERY = 60 * 60 * 1000L

        fun plan(context: Context, on: Boolean) {
            val jobs = context.getSystemService(JobScheduler::class.java)
            if (!on) return jobs.cancel(ID)
            // Planned again, it would start to count from the beginning, each time the app opens.
            if (jobs.getPendingJob(ID)?.intervalMillis == EVERY) return
            jobs.schedule(
                JobInfo.Builder(ID, ComponentName(context, RefreshJob::class.java))
                    .setPeriodic(EVERY)
                    .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                    .setPersisted(true) // also after a restart of the phone
                    .build(),
            )
        }
    }
}
