package app.notchlume.mini

import android.Manifest
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.BatteryManager
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.CalendarContract
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.util.Calendar
import kotlin.concurrent.thread
import kotlin.math.roundToInt

/** Estado da bateria e a cor do Mac: amarelo em poupança, verde a carregar, branco normal. */
object Battery {
    data class State(val level: Int, val charging: Boolean, val powerSave: Boolean) {
        val tint: Int get() = when {
            powerSave -> Ui.yellow
            charging -> Ui.green
            else -> Ui.white
        }
    }

    fun read(ctx: Context): State {
        val i = ctx.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = i?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = i?.getIntExtra(BatteryManager.EXTRA_SCALE, 100) ?: 100
        val status = i?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
        val plugged = (i?.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) ?: 0) != 0
        val pm = ctx.getSystemService(Context.POWER_SERVICE) as PowerManager
        val pct = if (level >= 0 && scale > 0) (level * 100f / scale).roundToInt() else 0
        val charging = plugged || status == BatteryManager.BATTERY_STATUS_CHARGING || status == BatteryManager.BATTERY_STATUS_FULL
        return State(pct, charging, pm.isPowerSaveMode)
    }
}

/** Próximos eventos do calendário (hoje e amanhã). */
object Agenda {
    data class Event(val title: String, val begin: Long, val end: Long, val allDay: Boolean, val color: Int)

    fun hasAccess(ctx: Context) = ctx.checkSelfPermission(Manifest.permission.READ_CALENDAR) == PackageManager.PERMISSION_GRANTED

    fun upcoming(ctx: Context, max: Int = 3): List<Event> {
        if (!hasAccess(ctx)) return emptyList()
        val now = System.currentTimeMillis()
        val end = Calendar.getInstance().apply {
            add(Calendar.DAY_OF_YEAR, 2)
            set(Calendar.HOUR_OF_DAY, 0); set(Calendar.MINUTE, 0)
        }.timeInMillis
        val builder = CalendarContract.Instances.CONTENT_URI.buildUpon()
        ContentUris.appendId(builder, now - 12 * 3600_000L)
        ContentUris.appendId(builder, end)
        val list = mutableListOf<Event>()
        try {
            ctx.contentResolver.query(
                builder.build(),
                arrayOf(
                    CalendarContract.Instances.TITLE, CalendarContract.Instances.BEGIN, CalendarContract.Instances.END,
                    CalendarContract.Instances.ALL_DAY, CalendarContract.Instances.DISPLAY_COLOR,
                ),
                "${CalendarContract.Instances.VISIBLE} = 1", null, "${CalendarContract.Instances.BEGIN} ASC",
            )?.use { c ->
                while (c.moveToNext()) {
                    val e = Event(c.getString(0) ?: "(sem título)", c.getLong(1), c.getLong(2), c.getInt(3) == 1, c.getInt(4))
                    if (e.end > now) list += e
                }
            }
        } catch (_: SecurityException) {
        }
        return list.take(max)
    }
}

/** Meteorologia pela Open-Meteo, com a localização aproximada guardada pela app (~1 km). */
object Weather {
    data class Report(val temp: Int, val high: Int, val low: Int, val rain: Int, val code: Int, val isDay: Boolean, val place: String)

    var report: Report? = null
        private set
    private var fetchedAt = 0L
    private var loading = false
    private val main = Handler(Looper.getMainLooper())

    fun saveLocation(ctx: Context, lat: Double, lon: Double, place: String) {
        prefs(ctx).edit()
            .putFloat("lat", ((lat * 100).roundToInt() / 100.0).toFloat())
            .putFloat("lon", ((lon * 100).roundToInt() / 100.0).toFloat())
            .putString("place", place)
            .apply()
        fetchedAt = 0
    }

    fun hasLocation(ctx: Context) = prefs(ctx).contains("lat")

    /** Atualiza se passou meia hora; chama [done] no fim (na thread principal). */
    fun refresh(ctx: Context, done: () -> Unit) {
        val p = prefs(ctx)
        if (!p.contains("lat") || loading || System.currentTimeMillis() - fetchedAt < 30 * 60_000) return
        val lat = p.getFloat("lat", 0f)
        val lon = p.getFloat("lon", 0f)
        val place = p.getString("place", "") ?: ""
        loading = true
        thread {
            val result = try {
                val url = URL(
                    "https://api.open-meteo.com/v1/forecast?latitude=$lat&longitude=$lon" +
                        "&current=temperature_2m,weather_code,is_day" +
                        "&daily=temperature_2m_max,temperature_2m_min,precipitation_probability_max" +
                        "&timezone=auto&forecast_days=1",
                )
                val conn = url.openConnection() as HttpURLConnection
                conn.connectTimeout = 8000
                conn.readTimeout = 8000
                val body = conn.inputStream.bufferedReader().use { it.readText() }
                val o = JSONObject(body)
                val cur = o.getJSONObject("current")
                val daily = o.getJSONObject("daily")
                Report(
                    temp = cur.getDouble("temperature_2m").roundToInt(),
                    high = daily.getJSONArray("temperature_2m_max").getDouble(0).roundToInt(),
                    low = daily.getJSONArray("temperature_2m_min").getDouble(0).roundToInt(),
                    rain = daily.getJSONArray("precipitation_probability_max").optInt(0, 0),
                    code = cur.getInt("weather_code"),
                    isDay = cur.optInt("is_day", 1) == 1,
                    place = place,
                )
            } catch (_: Exception) {
                null
            }
            main.post {
                loading = false
                if (result != null) {
                    report = result
                    fetchedAt = System.currentTimeMillis()
                }
                done()
            }
        }
    }

    fun emoji(r: Report): String = when (r.code) {
        0 -> if (r.isDay) "☀️" else "🌙"
        1, 2 -> if (r.isDay) "⛅️" else "☁️"
        3 -> "☁️"
        45, 48 -> "🌫️"
        in 51..57 -> "🌦️"
        in 61..67, in 80..82 -> "🌧️"
        in 71..77, 85, 86 -> "❄️"
        in 95..99 -> "⛈️"
        else -> "🌡️"
    }

    fun summary(r: Report): String = when (r.code) {
        0 -> if (r.isDay) "Céu limpo" else "Noite limpa"
        1 -> "Pouco nublado"
        2 -> "Parcialmente nublado"
        3 -> "Nublado"
        45, 48 -> "Nevoeiro"
        in 51..57 -> "Chuvisco"
        in 61..65, in 80..82 -> "Chuva"
        66, 67 -> "Chuva gelada"
        in 71..77, 85, 86 -> "Neve"
        in 95..99 -> "Trovoada"
        else -> "—"
    }
}
