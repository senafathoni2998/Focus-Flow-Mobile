package com.focusflow.mobile

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.view.View
import android.widget.RemoteViews
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import org.json.JSONObject

/**
 * Home-screen widget showing what is due today.
 *
 * HOW IT GETS ITS DATA — the part that decides the whole design:
 *
 * An AppWidgetProvider is a BroadcastReceiver declared by this app, so its code
 * runs in THIS app's process; the launcher only hosts the RemoteViews it returns.
 * That means it can read app-private storage directly, and the obvious-looking
 * alternatives are both worse:
 *
 *  - Calling the API from the widget would need the bearer token out of
 *    flutter_secure_storage, which is Keystore-backed and deliberately awkward to
 *    reach outside the Flutter engine — and would put network latency on a
 *    surface that must draw instantly.
 *  - Spinning up a Flutter engine per update would cost far more than the handful
 *    of strings being displayed.
 *
 * So the app writes a small SNAPSHOT (see HomeWidgetService on the Dart side) and
 * the widget renders it. The widget is therefore always as fresh as the last time
 * the app had the data — which is honest, and is why it renders the snapshot's own
 * timestamp rather than implying it is live. What is due today changes at midnight
 * all the same, so the snapshot has the days to come in it as well.
 */
class FocusFlowWidgetProvider : AppWidgetProvider() {

    companion object {
        const val PREFS = "focusflow_widget"
        const val KEY_PAYLOAD = "payload"
        private const val NEW_DAY = "com.focusflow.mobile.NEW_DAY"

        /** Ask the launcher to redraw every instance of this widget. */
        fun refreshAll(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val component = android.content.ComponentName(context, FocusFlowWidgetProvider::class.java)
            val ids = manager.getAppWidgetIds(component)
            if (ids.isNotEmpty()) {
                FocusFlowWidgetProvider().onUpdate(context, manager, ids)
            }
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == NEW_DAY) refreshAll(context) else super.onReceive(context, intent)
    }

    override fun onUpdate(context: Context, manager: AppWidgetManager, appWidgetIds: IntArray) {
        for (id in appWidgetIds) {
            manager.updateAppWidget(id, buildViews(context))
        }
        drawAgainTomorrow(context)
    }

    /**
     * Another day has other tasks due. Android has a widget drawn again by itself, but
     * takes up to 52 minutes, and has been seen to forget about it. This takes ten at the
     * most, and does not wake the phone: at night it waits for whoever picks it up.
     */
    private fun drawAgainTomorrow(context: Context) {
        val midnight = Calendar.getInstance().run {
            add(Calendar.DAY_OF_YEAR, 1)
            set(Calendar.HOUR_OF_DAY, 0)
            set(Calendar.MINUTE, 0)
            set(Calendar.SECOND, 0)
            timeInMillis
        }
        val again = PendingIntent.getBroadcast(
            context,
            0,
            Intent(context, FocusFlowWidgetProvider::class.java).setAction(NEW_DAY),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        context.getSystemService(AlarmManager::class.java)
            .setWindow(AlarmManager.RTC, midnight, 10 * 60_000L, again)
    }

    /** What the app wrote down for today, which may be some days ago. */
    private fun pageFor(json: JSONObject): JSONObject {
        val today = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(Date())
        var page = json
        val later = json.optJSONArray("later") ?: return page
        for (i in 0 until later.length()) {
            val next = later.getJSONObject(i)
            // In their order, and written like this a later day is a greater text.
            if (next.getString("day") <= today) page = next
        }
        return page
    }

    private fun buildViews(context: Context): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.focusflow_widget)

        val raw = context
            .getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(KEY_PAYLOAD, null)

        if (raw.isNullOrEmpty()) {
            // Never been populated — the app has not run since the widget was
            // added. Say so plainly instead of showing a convincing "0 tasks".
            views.setTextViewText(R.id.widget_headline, "FocusFlow")
            views.setTextViewText(R.id.widget_subline, context.getString(R.string.widget_open_app))
            views.setViewVisibility(R.id.widget_line1, View.GONE)
            views.setViewVisibility(R.id.widget_line2, View.GONE)
            views.setViewVisibility(R.id.widget_line3, View.GONE)
        } else {
            try {
                val json = JSONObject(raw)
                val page = pageFor(json)
                val count = page.optInt("count", 0)
                val titles = page.optJSONArray("titles")

                // Written by the app, in the language that was chosen there.
                val headline = page.optString("headline", "")
                views.setTextViewText(
                    R.id.widget_headline,
                    headline.ifEmpty {
                        if (count == 0) {
                            context.getString(R.string.widget_nothing_due)
                        } else {
                            context.getString(R.string.widget_due, count)
                        }
                    },
                )
                views.setTextViewText(R.id.widget_subline, json.optString("updatedLabel", ""))

                val rowIds = intArrayOf(R.id.widget_line1, R.id.widget_line2, R.id.widget_line3)
                for (i in rowIds.indices) {
                    val title = if (titles != null && i < titles.length()) titles.optString(i) else null
                    if (title.isNullOrEmpty()) {
                        views.setViewVisibility(rowIds[i], View.GONE)
                    } else {
                        views.setTextViewText(rowIds[i], "• $title")
                        views.setViewVisibility(rowIds[i], View.VISIBLE)
                    }
                }
            } catch (e: Exception) {
                // A malformed snapshot must not leave a blank rectangle on the
                // home screen with no way to tell what went wrong.
                views.setTextViewText(R.id.widget_headline, "FocusFlow")
                views.setTextViewText(R.id.widget_subline, context.getString(R.string.widget_open_app))
                views.setViewVisibility(R.id.widget_line1, View.GONE)
                views.setViewVisibility(R.id.widget_line2, View.GONE)
                views.setViewVisibility(R.id.widget_line3, View.GONE)
            }
        }

        // Whole widget opens the app.
        val launch = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pending = PendingIntent.getActivity(
            context,
            0,
            launch,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        views.setOnClickPendingIntent(R.id.widget_root, pending)

        return views
    }
}
