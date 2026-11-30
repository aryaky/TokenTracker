package cc.tokentracker.tokentracker_mobile

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "tokentracker/widget"
        ).setMethodCallHandler { call, result ->
            if (call.method == "refresh") {
                val manager =
                    android.appwidget.AppWidgetManager.getInstance(this)
                val ids = manager.getAppWidgetIds(
                    android.content.ComponentName(this, TodayWidgetProvider::class.java)
                )
                TodayWidgetProvider().onUpdate(this, manager, ids)
                result.success(true)
            } else {
                result.notImplemented()
            }
        }
    }
}
