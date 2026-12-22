package cc.tokentracker.tokentracker_mobile

import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import androidx.work.Worker
import androidx.work.WorkerParameters
import org.json.JSONObject
import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import kotlin.math.roundToInt

/**
 * Background auto-refresh (WorkManager periodic): fetches the account summary
 * straight from the cloud, rewrites the widget snapshot in
 * FlutterSharedPreferences, and pushes the home-screen widget — all without
 * the Flutter UI or even the Flutter engine running. Session tokens are read
 * from the same prefs the Flutter app persists; an expired JWT is refreshed
 * once via /api/auth/refresh (same contract as lib/api.dart).
 */
class RefreshWorker(context: Context, params: WorkerParameters) : Worker(context, params) {

    override fun doWork(): Result {
        val prefs = applicationContext
            .getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        // Entry marker: if the final status never lands, the UI still shows the
        // worker started (useful when the process is killed mid-flight).
        writeStatus(prefs, "started")
        var access = prefs.getString(KEY_ACCESS, null)
            ?: return markResult(prefs, "no_session", Result.success()) // signed out
        val base = prefs.getString(KEY_BASE, "") ?: ""
        val official = base.isBlank()
        val apiBase = if (official) OFFICIAL_API_BASE else base.trimEnd('/')
        val anonKey = if (official) OFFICIAL_ANON_KEY else prefs.getString(KEY_ANON, "") ?: ""

        if (isExpired(access)) {
            val refreshed = refreshToken(prefs, apiBase, anonKey)
                ?: return markResult(prefs, "refresh_failed", Result.success())
            access = refreshed
        }

        val today = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(Date())
        val offsetMin = TimeZone.getDefault().getOffset(System.currentTimeMillis()) / 60000
        val tzId = TimeZone.getDefault().id // Android tz ids are IANA names
        val slug = "tokentracker-account-summary"
        val query = "from=$today&to=$today&tz_offset_minutes=$offsetMin" +
            "&tz=${URLEncoder.encode(tzId, "UTF-8")}"

        val functionsUrl =
            if (official) "$OFFICIAL_FUNCTIONS_BASE/$slug?$query" else "$apiBase/functions/$slug?$query"
        var fetched = get(functionsUrl, anonKey, access)
        if (fetched.first == 404 && official) {
            // Cloudflare mirror missing the edge → legacy InsForge fallbacks.
            fetched = get("$LEGACY_INSFORGE_FUNCTIONS_BASE/$slug?$query", anonKey, access)
            if (fetched.first == 404) {
                fetched = get("$LEGACY_INSFORGE_BASE/functions/$slug?$query", anonKey, access)
            }
        }
        if (fetched.first == 401) {
            val refreshed = refreshToken(prefs, apiBase, anonKey)
            if (refreshed != null) {
                access = refreshed
                fetched = get(functionsUrl, anonKey, access)
            } else {
                // Session dead; the app surfaces re-login next open.
                return markResult(prefs, "session_dead", Result.success())
            }
        }
        if (fetched.first !in 200..299) return markResult(prefs, "http_${fetched.first}", Result.retry())

        val totals = try {
            JSONObject(fetched.second).optJSONObject("totals")
        } catch (_: Exception) {
            null
        } ?: return markResult(prefs, "bad_payload", Result.retry())

        val tokens = numToLong(totals.opt("total_tokens"))
        val cost = if (totals.has("total_cost_usd") && !totals.isNull("total_cost_usd"))
            numToDouble(totals.opt("total_cost_usd")) else null

        val snapshot = JSONObject()
            .put("tokens", formatTokens(tokens))
            .put("cost", formatCost(cost))
            .put("date", today)
        // commit(): the provider parses this XML file directly, so the write
        // must be on disk before we poke the widget.
        prefs.edit().putString(KEY_SNAPSHOT, snapshot.toString()).commit()

        try {
            val manager = AppWidgetManager.getInstance(applicationContext)
            val ids = manager.getAppWidgetIds(
                ComponentName(applicationContext, TodayWidgetProvider::class.java)
            )
            if (ids.isNotEmpty()) TodayWidgetProvider().onUpdate(applicationContext, manager, ids)
        } catch (_: Exception) {
            // Widget push is best-effort; data is already persisted.
        }
        return markResult(prefs, "ok", Result.success())
    }

    /// Observability hook the Flutter UI reads next to the interval setting.
    private fun markResult(prefs: android.content.SharedPreferences, status: String, result: Result): Result {
        writeStatus(prefs, status)
        return result
    }

    private fun writeStatus(prefs: android.content.SharedPreferences, status: String) {
        prefs.edit()
            .putString(
                KEY_LAST_RUN,
                JSONObject()
                    .put("status", status)
                    .put("at", System.currentTimeMillis())
                    .toString(),
            )
            .apply()
    }

    private fun get(url: String, apiKey: String, accessToken: String): Pair<Int, String> =
        request("GET", url, apiKey, accessToken, null)

    private fun refreshToken(
        prefs: android.content.SharedPreferences,
        apiBase: String,
        anonKey: String,
    ): String? {
        var rt = prefs.getString(KEY_REFRESH, null) ?: return null
        val url = "$apiBase/api/auth/refresh?client_type=mobile"
        var attempt = request(
            "POST",
            url,
            anonKey,
            null,
            JSONObject().put("refresh_token", rt).toString(),
        )
        if (attempt.first == 401) {
            // The foreground app (same 15/30min cadence, or a manual pull)
            // may have rotated the refresh token first — re-read prefs once
            // and retry before marking the session dead, mirroring the
            // retry in lib/api.dart's _doRefresh.
            val refreshed = prefs.getString(KEY_REFRESH, null)
            if (!refreshed.isNullOrEmpty() && refreshed != rt) {
                rt = refreshed
                attempt = request(
                    "POST",
                    url,
                    anonKey,
                    null,
                    JSONObject().put("refresh_token", rt).toString(),
                )
            }
        }
        val (code, body) = attempt
        if (code !in 200..299) return null
        return try {
            val json = JSONObject(body)
            val nested = json.optJSONObject("session")
            val access = json.optString("accessToken").ifEmpty { json.optString("access_token") }
                .ifEmpty { nested?.optString("accessToken").orEmpty() }
                .ifEmpty { nested?.optString("access_token").orEmpty() }
            if (access.isEmpty() || jwtExpMs(access) == null) return null
            val rotated = json.optString("refreshToken").ifEmpty { json.optString("refresh_token") }
                .ifEmpty { nested?.optString("refreshToken").orEmpty() }
                .ifEmpty { nested?.optString("refresh_token").orEmpty() }
            prefs.edit().also {
                it.putString(KEY_ACCESS, access)
                if (rotated.isNotEmpty()) it.putString(KEY_REFRESH, rotated)
            }.commit()
            access
        } catch (_: Exception) {
            null
        }
    }

    private fun request(
        method: String,
        url: String,
        apiKey: String,
        accessToken: String?,
        body: String?,
    ): Pair<Int, String> {
        var conn: HttpURLConnection? = null
        try {
            conn = URL(url).openConnection() as HttpURLConnection
            conn.requestMethod = method
            conn.connectTimeout = 15000
            conn.readTimeout = 20000
            conn.setRequestProperty("Accept", "application/json")
            if (apiKey.isNotEmpty()) conn.setRequestProperty("apikey", apiKey)
            if (accessToken != null) conn.setRequestProperty("Authorization", "Bearer $accessToken")
            if (body != null) {
                conn.doOutput = true
                conn.setRequestProperty("Content-Type", "application/json")
                conn.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            }
            val code = conn.responseCode
            val stream = if (code in 200..299) conn.inputStream else conn.errorStream
            val text = stream?.bufferedReader()?.use(BufferedReader::readText) ?: ""
            return code to text
        } catch (_: Exception) {
            return 0 to ""
        } finally {
            conn?.disconnect()
        }
    }

    private fun isExpired(token: String): Boolean {
        val expMs = jwtExpMs(token) ?: return false
        return expMs <= System.currentTimeMillis() + 30_000
    }

    private fun jwtExpMs(token: String): Long? = try {
        var payload = token.split(".")[1]
        val pad = (4 - payload.length % 4) % 4
        if (pad > 0) payload += "=".repeat(pad)
        val decoded = android.util.Base64.decode(
            payload.replace('-', '+').replace('_', '/'),
            android.util.Base64.DEFAULT,
        )
        val exp = JSONObject(String(decoded)).optLong("exp", -1L)
        if (exp <= 0) null else exp * 1000
    } catch (_: Exception) {
        null
    }

    companion object {
        const val WORK_NAME = "tt-refresh"

        private const val KEY_ACCESS = "flutter.tt.access"
        private const val KEY_REFRESH = "flutter.tt.refresh"
        private const val KEY_BASE = "flutter.tt.base"
        private const val KEY_ANON = "flutter.tt.anon"
        private const val KEY_SNAPSHOT = "flutter.widget.snapshot"
        private const val KEY_LAST_RUN = "flutter.widget.last_run"

        // Mirror lib/api.dart constants: Cloudflare mirror is the official
        // primary since v1.5.29; the InsForge instance remains the 404 fallback.
        private const val OFFICIAL_API_BASE = "https://api.tokentracker.cc"
        private const val OFFICIAL_FUNCTIONS_BASE = "https://api.tokentracker.cc"
        private const val LEGACY_INSFORGE_BASE = "https://srctyff5.us-east.insforge.app"
        private const val LEGACY_INSFORGE_FUNCTIONS_BASE = "https://srctyff5.function2.insforge.app"
        private const val OFFICIAL_ANON_KEY =
            "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3OC0xMjM0LTU2NzgtOTBhYi1jZGVmMTIzNDU2NzgiLCJlbWFpbCI6ImFub25AaW5zZm9yZ2UuY29tIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODExNDU5NDd9.T0auta_IrVIh0uXW1bob5QSnzvsnJmN28r5XkSGEuQY"

        internal fun numToLong(v: Any?): Long = when (v) {
            is Number -> v.toLong()
            is String -> v.toLongOrNull() ?: 0L
            else -> 0L
        }

        internal fun numToDouble(v: Any?): Double? = when (v) {
            is Number -> v.toDouble()
            is String -> v.toDoubleOrNull()
            else -> null
        }

        // Mirrors lib/format.dart so the background snapshot matches the app.
        internal fun formatTokens(n: Long): String = when {
            n < 10_000 -> n.toString()
            n < 1_000_000 -> {
                val k = n / 1000.0
                if (k >= 100) "${k.roundToInt()}K" else "${(k * 10).roundToInt() / 10.0}K"
            }
            n < 1_000_000_000 -> {
                val m = n / 1_000_000.0
                if (m >= 100) "${m.roundToInt()}M" else "${(m * 10).roundToInt() / 10.0}M"
            }
            else -> "${(n / 1_000_000_000.0 * 10).roundToInt() / 10.0}B"
        }

        internal fun formatCost(v: Double?): String = when {
            v == null -> "—"
            v >= 1000 -> "\$${(v / 1000.0 * 10).roundToInt() / 10.0}k"
            v >= 100 -> "\$${v.roundToInt()}"
            else -> "\$${String.format("%.2f", v)}"
        }
    }
}
