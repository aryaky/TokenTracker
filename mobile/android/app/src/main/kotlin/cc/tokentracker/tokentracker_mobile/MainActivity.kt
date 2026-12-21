package cc.tokentracker.tokentracker_mobile

import android.appwidget.AppWidgetManager
import android.content.ComponentName
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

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
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "tokentracker/refresh"
        ).setMethodCallHandler { call, result ->
            val wm = WorkManager.getInstance(this)
            when (call.method) {
                "schedule" -> {
                    val minutes = call.argument<Int>("intervalMinutes") ?: 30
                    val request = PeriodicWorkRequestBuilder<RefreshWorker>(
                        minutes.toLong(), TimeUnit.MINUTES,
                    ).setConstraints(
                        Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()
                    ).build()
                    wm.enqueueUniquePeriodicWork(
                        RefreshWorker.WORK_NAME,
                        ExistingPeriodicWorkPolicy.UPDATE,
                        request,
                    )
                    result.success(true)
                }
                "cancel" -> {
                    wm.cancelUniqueWork(RefreshWorker.WORK_NAME)
                    result.success(true)
                }
                "ping" -> result.success("pong")
                "lastRun" -> {
                    // Worker observability: status JSON written by RefreshWorker.
                    val raw = getSharedPreferences("FlutterSharedPreferences", MODE_PRIVATE)
                        .getString("flutter.widget.last_run", null)
                    result.success(raw)
                }
                "runNow" -> {
                    wm.enqueueUniqueWork(
                        "${RefreshWorker.WORK_NAME}-once",
                        ExistingWorkPolicy.REPLACE,
                        OneTimeWorkRequestBuilder<RefreshWorker>().setConstraints(
                            Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()
                        ).build(),
                    )
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }
}
