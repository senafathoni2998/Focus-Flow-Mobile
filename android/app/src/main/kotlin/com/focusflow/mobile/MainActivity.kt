package com.focusflow.mobile

import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Receives text shared into the app from the Android share sheet and hands it to
 * Dart over a method channel.
 *
 * Written by hand rather than pulled in as a package: this is about thirty lines,
 * and the usual alternative (receive_sharing_intent) is a dependency with a
 * history of breaking changes, in a project that deliberately avoids codegen and
 * keeps its dependency list short.
 *
 * Two arrival paths, and both matter:
 *  - COLD START: the share launches the process. Dart is not listening yet, so
 *    the text is held in [pendingSharedText] and Dart pulls it with
 *    `getInitialSharedText` once it is ready. Pushing at this point would go
 *    nowhere and the share would be silently lost.
 *  - ALREADY RUNNING: the activity is launchMode="singleTask", so the share
 *    arrives at [onNewIntent] and is pushed straight to Dart rather than
 *    starting a second copy of the app. Two copies would keep their unsent
 *    changes in the same file, each without the other's.
 */
class MainActivity : FlutterActivity() {

    private val channelName = "focusflow/share"
    private val widgetChannelName = "focusflow/widget"
    private var channel: MethodChannel? = null

    /** Text that arrived before Dart was listening. Consumed exactly once. */
    private var pendingSharedText: String? = null

    /** Dart has asked for the first share, so it hears the next one. */
    private var dartListens = false

    /**
     * Opened again by Android, from the list of recent apps or after it had stopped
     * the app in the background. The intent is still the one that opened it first, and
     * what was shared then is a task by now.
     */
    private var openedAgain = false

    override fun onCreate(savedInstanceState: Bundle?) {
        openedAgain = savedInstanceState != null ||
            (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0
        super.onCreate(savedInstanceState)
    }

    override fun onStart() {
        super.onStart()
        onScreen = true
        RefreshJob.giveWay()
    }

    override fun onStop() {
        onScreen = false
        super.onStop()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName).also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "getInitialSharedText" -> {
                        // Cleared on read: otherwise every hot restart during
                        // development would re-open the editor with a task the
                        // user already created.
                        val text = pendingSharedText
                        pendingSharedText = null
                        dartListens = true
                        result.success(text)
                    }
                    else -> result.notImplemented()
                }
            }
        }

        // Home-screen widget: Dart hands over a small snapshot, which is written
        // to SharedPreferences and then rendered by FocusFlowWidgetProvider. The
        // widget never talks to the network — see that class for why.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, widgetChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "updateWidget" -> {
                        val payload = call.arguments as? String
                        getSharedPreferences(FocusFlowWidgetProvider.PREFS, MODE_PRIVATE)
                            .edit()
                            .putString(FocusFlowWidgetProvider.KEY_PAYLOAD, payload)
                            .apply()
                        FocusFlowWidgetProvider.refreshAll(applicationContext)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        // Settings says which version is installed, and whoever signs in has reminders.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "focusflow/app")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "version" -> {
                        val app = packageManager.getPackageInfo(packageName, 0)
                        @Suppress("DEPRECATION") // the long one needs Android 9
                        result.success("${app.versionName} (${app.versionCode})")
                    }
                    "refreshReminders" -> {
                        RefreshJob.plan(applicationContext, call.arguments == true)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        // The launch intent exists before Dart starts, so stash it now.
        if (!openedAgain) pendingSharedText = extractSharedText(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // Keep getIntent() in step, or a later cold-path read would see the
        // original launch intent instead of this one.
        setIntent(intent)

        val text = extractSharedText(intent) ?: return
        if (dartListens) {
            channel?.invokeMethod("sharedText", text)
        } else {
            // Android had stopped the app and starts it again for this share. Dart will
            // ask for it, as at a cold start.
            pendingSharedText = text
        }
    }

    private fun extractSharedText(intent: Intent?): String? {
        if (intent?.action != Intent.ACTION_SEND) return null
        if (intent.type?.startsWith("text/") != true) return null

        // EXTRA_TEXT is the body. EXTRA_SUBJECT is often the page title when a
        // browser shares a link, which makes a far better task title than the
        // bare URL — so keep both, subject first.
        val body = intent.getStringExtra(Intent.EXTRA_TEXT)?.trim()
        val subject = intent.getStringExtra(Intent.EXTRA_SUBJECT)?.trim()
        return when {
            !subject.isNullOrEmpty() && !body.isNullOrEmpty() -> "$subject\n$body"
            !body.isNullOrEmpty() -> body
            !subject.isNullOrEmpty() -> subject
            else -> null
        }
    }

    companion object {
        /** For [RefreshJob], which runs in the same process. */
        var onScreen = false
            private set
    }
}
