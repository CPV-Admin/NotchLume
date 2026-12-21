package app.notchlume.mini

import android.Manifest
import android.app.Activity
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.location.Geocoder
import android.location.LocationManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.os.Bundle
import android.provider.Settings
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import app.notchlume.mini.Ui.MATCH
import app.notchlume.mini.Ui.WRAP
import app.notchlume.mini.Ui.column
import app.notchlume.mini.Ui.dp
import app.notchlume.mini.Ui.lp
import app.notchlume.mini.Ui.pill
import app.notchlume.mini.Ui.row
import app.notchlume.mini.Ui.text
import java.util.Locale
import kotlin.concurrent.thread

/** Ecrã da app: ativar a ilha e as autorizações, e o painel (para usar mesmo sem a ilha). */
class MainActivity : Activity() {
    private lateinit var setup: LinearLayout
    private lateinit var panel: PanelView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.statusBarColor = Color.BLACK
        window.navigationBarColor = Color.BLACK

        val root = column(dp(18)).apply {
            setBackgroundColor(Color.BLACK)
            setPadding(dp(18), dp(36), dp(18), dp(28))
        }
        root.addView(text("NotchLume", 28f, bold = true))
        root.addView(text("A ilha à volta da câmara do teu Galaxy", 14f, Ui.dim))

        setup = column(dp(10))
        root.addView(setup)

        root.addView(text("PAINEL", 11f, Ui.faint, bold = true).apply { letterSpacing = 0.15f })
        panel = PanelView(this, onAddFiles = {
            startActivity(Intent(this, PickerActivity::class.java))
        })
        val card = FrameLayout(this).apply {
            background = Ui.rounded(Color.rgb(14, 14, 18), dp(28).toFloat())
            addView(panel)
        }
        root.addView(card.lp(MATCH, WRAP))

        setContentView(ScrollView(this).apply {
            setBackgroundColor(Color.BLACK)
            addView(root)
        })
    }

    override fun onResume() {
        super.onResume()
        Music.refresh(this)
        ShareService.start(this)
        buildSetup()
        panel.refreshAll()
        if (hasLocation()) updateLocation()
    }

    private fun buildSetup() {
        setup.removeAllViews()
        step(
            "Ilha da câmara", "Acessibilidade → Apps instaladas → NotchLume",
            islandEnabled(), "Ativar",
        ) { startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)) }
        step(
            "Música", "Acesso às notificações, para ver e controlar a música",
            Music.hasAccess(this), "Permitir",
        ) { startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)) }
        buildShareSetup()
        step("Calendário", "Os próximos eventos no Hoje", Agenda.hasAccess(this), "Permitir") {
            requestPermissions(arrayOf(Manifest.permission.READ_CALENDAR), 1)
        }
        step("Meteorologia", "Localização aproximada (~1 km), só quando abres a app", hasLocation(), "Permitir") {
            requestPermissions(arrayOf(Manifest.permission.ACCESS_COARSE_LOCATION), 2)
        }
    }

    /** Partilha de ficheiros com o Mac: notificações, pop-up e bateria. */
    private fun buildShareSetup() {
        val on = ShareService.enabled(this)
        step("Partilha com o Mac", if (on) "Ativa: envia e recebe na mesma rede Wi‑Fi" else "Desligada", on, "Ligar") {
            prefs(this).edit().putBoolean("share_on", true).apply()
            ShareService.start(this)
            buildSetup()
        }
        if (!on) return
        if (Build.VERSION.SDK_INT >= 33) {
            val ok = checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
            step("Notificações", "Para aceitar ficheiros com o ecrã bloqueado", ok, "Permitir") {
                requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 3)
            }
        }
        step("Pop-up", "Aparecer por cima de outras apps (não é preciso com a ilha ativa)", SharePopup.available(this), "Permitir") {
            startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")))
        }
        val battery = getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(packageName)
        @Suppress("BatteryLife")
        step("Bateria sem restrições", "Para o telemóvel não fechar a partilha em segundo plano", battery, "Permitir") {
            startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName")))
        }
    }

    private fun step(title: String, detail: String, done: Boolean, action: String, onClick: () -> Unit) {
        val r = row(dp(12)).apply {
            background = Ui.rounded(Ui.card, dp(16).toFloat())
            setPadding(dp(14), dp(12), dp(14), dp(12))
        }
        r.addView(text(if (done) "✓" else "•", 18f, if (done) Ui.green else Ui.dim, bold = true).apply { gravity = Gravity.CENTER }.lp(dp(20), WRAP))
        val col = column(dp(3))
        col.addView(text(title, 15f, bold = true))
        col.addView(text(detail, 12f, Ui.dim))
        r.addView(col.lp(0, WRAP, 1f))
        if (!done) r.addView(pill(action, filled = true, onClick = onClick)) else r.addView(View(this).lp(0, 0))
        setup.addView(r.lp(MATCH, WRAP))
    }

    private fun islandEnabled(): Boolean {
        val enabled = Settings.Secure.getString(contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES) ?: ""
        return enabled.contains(ComponentName(this, IslandService::class.java).flattenToString())
    }

    private fun hasLocation() = checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED

    @Deprecated("Deprecated in Java")
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        buildSetup()
        if (requestCode == 2 && hasLocation()) updateLocation()
        panel.refreshAll()
    }

    /** Guarda a localização aproximada para a meteorologia (a ilha não pede localização). */
    private fun updateLocation() {
        val lm = getSystemService(LOCATION_SERVICE) as LocationManager
        try {
            val provider = when {
                lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER) -> LocationManager.NETWORK_PROVIDER
                lm.isProviderEnabled(LocationManager.GPS_PROVIDER) -> LocationManager.GPS_PROVIDER
                else -> return
            }
            lm.getCurrentLocation(provider, null, mainExecutor) { loc ->
                val l = loc ?: lm.getLastKnownLocation(LocationManager.PASSIVE_PROVIDER) ?: return@getCurrentLocation
                thread {
                    val place = try {
                        @Suppress("DEPRECATION")
                        Geocoder(this, Locale("pt", "PT")).getFromLocation(l.latitude, l.longitude, 1)
                            ?.firstOrNull()?.let { it.locality ?: it.subAdminArea ?: it.adminArea } ?: ""
                    } catch (_: Exception) {
                        ""
                    }
                    runOnUiThread {
                        Weather.saveLocation(this, l.latitude, l.longitude, place)
                        Weather.refresh(this) { panel.refreshAll() }
                    }
                }
            }
        } catch (_: SecurityException) {
        }
    }
}
