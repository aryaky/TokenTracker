package cc.tokentracker.tokentracker_mobile

import android.appwidget.AppWidgetManager
import android.content.ComponentName
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val widgetExecutor = Executors.newSingleThreadExecutor()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "tokentracker/widget"
        ).setMethodCallHandler { call, result ->
            if (call.method == "refresh") {
                // Reading the prefs file + talking to AppWidgetManager runs on
                // a worker thread: on the UI thread it can stall the whole app
                // while the system binds to the widget receiver.
                widgetExecutor.execute {
                    try {
                        val manager = AppWidgetManager.getInstance(this)
                        val ids = manager.getAppWidgetIds(
                            ComponentName(this, TodayWidgetProvider::class.java)
                        )
                        TodayWidgetProvider().onUpdate(this, manager, ids)
                        runOnUiThread { result.success(true) }
                    } catch (e: Exception) {
                        runOnUiThread { result.error("refresh", e.message, null) }
                    }
                }
            } else {
                result.notImplemented()
            }
        }
    }
}
