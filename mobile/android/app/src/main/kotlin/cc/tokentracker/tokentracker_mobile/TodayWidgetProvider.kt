package cc.tokentracker.tokentracker_mobile

import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.util.Xml
import android.widget.RemoteViews
import org.json.JSONObject

/**
 * "今日" glance widget: reads the JSON snapshot the Flutter app stores under
 * the SharedPreferences key `widget.snapshot` (Flutter plugin writes
 * `FlutterSharedPreferences.xml` with `flutter.`-prefixed keys) and renders
 * today's token count + cost. The app refreshes it whenever the Today tab
 * loads; updatePeriodMillis covers the rest.
 */
class TodayWidgetProvider : AppWidgetProvider() {

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray
    ) {
        for (id in appWidgetIds) {
            appWidgetManager.updateAppWidget(id, buildViews(context))
        }
    }

    private fun snapshotJson(context: Context): String? {
        val prefsFile = java.io.File(
            context.applicationInfo.dataDir,
            "shared_prefs/FlutterSharedPreferences.xml"
        )
        if (!prefsFile.exists()) return null
        return try {
            prefsFile.inputStream().use { input ->
                val parser = Xml.newPullParser()
                parser.setInput(input, null)
                var event = parser.eventType
                while (event != org.xmlpull.v1.XmlPullParser.END_DOCUMENT) {
                    if (event == org.xmlpull.v1.XmlPullParser.START_TAG &&
                        parser.name == "string" &&
                        parser.getAttributeValue(null, "name") == "flutter.widget.snapshot"
                    ) {
                        return@use parser.nextText()
                    }
                    event = parser.eventType
                }
                null
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun buildViews(context: Context): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.widget_today)
        var tokens = "—"
        var cost = ""
        var updated = ""
        try {
            val raw = snapshotJson(context)
            if (raw != null) {
                val json = JSONObject(raw)
                tokens = json.optString("tokens", "—")
                cost = json.optString("cost", "")
                updated = json.optString("date", "")
            }
        } catch (_: Exception) {
            // Stale/corrupt snapshot: show the placeholder.
        }
        views.setTextViewText(R.id.widget_tokens, tokens)
        views.setTextViewText(R.id.widget_cost, if (cost.isEmpty()) " " else cost)
        views.setTextViewText(R.id.widget_date, updated)
        return views
    }
}
