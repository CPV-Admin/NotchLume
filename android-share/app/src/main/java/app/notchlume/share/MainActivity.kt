package app.notchlume.share

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import android.widget.ScrollView
import app.notchlume.share.Ui.MATCH
import app.notchlume.share.Ui.WRAP
import app.notchlume.share.Ui.column
import app.notchlume.share.Ui.dp
import app.notchlume.share.Ui.lp
import app.notchlume.share.Ui.pill
import app.notchlume.share.Ui.row
import app.notchlume.share.Ui.text

/** Ecrã único: estado da partilha, autorizações, enviar ficheiros e dispositivos emparelhados. */
class MainActivity : Activity() {
    private lateinit var body: LinearLayout

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.statusBarColor = Color.BLACK
        window.navigationBarColor = Color.BLACK
        body = column(dp(14)).apply {
            setBackgroundColor(Color.BLACK)
            setPadding(dp(18), dp(40), dp(18), dp(28))
        }
        setContentView(ScrollView(this).apply { setBackgroundColor(Color.BLACK); addView(body) })
    }

    override fun onResume() {
        super.onResume()
        ShareService.start(this)
        build()
    }

    private fun build() {
        body.removeAllViews()
        body.addView(text("NotchShare", 26f, bold = true))
        body.addView(text("Envia e recebe ficheiros com o teu Mac, na mesma rede Wi‑Fi.", 14f, Ui.dim))

        val on = ShareService.enabled(this)
        step("Partilha", if (on) "Ativa: o telemóvel aparece no Mac" else "Desligada", on, if (on) "Desligar" else "Ligar", always = true) {
            prefs(this).edit().putBoolean("share_on", !on).apply()
            if (on) stopService(Intent(this, ShareService::class.java)) else ShareService.start(this)
            build()
        }
        if (!on) return
        if (Build.VERSION.SDK_INT >= 33) {
            val ok = checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
            step("Notificações", "Para aceitar ficheiros com o ecrã bloqueado", ok, "Permitir") {
                requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 3)
            }
        }
        step("Pop-up", "Aparecer por cima de outras apps quando o Mac quer enviar", SharePopup.available(this), "Permitir") {
            startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")))
        }
        val battery = getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(packageName)
        @Suppress("BatteryLife")
        step("Bateria sem restrições", "Para o Android não fechar a partilha em segundo plano", battery, "Permitir") {
            startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName")))
        }

        body.addView(text("ENVIAR", 11f, Ui.faint, bold = true).apply { letterSpacing = 0.15f })
        body.addView(pill("Escolher ficheiros para o Mac…", filled = true) {
            startActivityForResult(
                Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*")
                    .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true),
                41,
            )
        }.lp(MATCH, WRAP))
        body.addView(text("Também podes partilhar de qualquer app › Enviar para o Mac.", 12f, Ui.dim))

        val peers = Peers(this).names
        body.addView(text("DISPOSITIVOS EMPARELHADOS", 11f, Ui.faint, bold = true).apply { letterSpacing = 0.15f })
        body.addView(text(if (peers.isEmpty()) "Nenhum ainda" else peers.joinToString(", "), 14f))
        if (peers.isNotEmpty()) {
            body.addView(pill("Esquecer todos") { Peers(this).forget(); build() }.lp(WRAP, WRAP))
        }
        body.addView(text("Sem Wi‑Fi partilhado (eduroam, hotéis) a descoberta é bloqueada: usa o hotspot do telemóvel.", 12f, Ui.faint))
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != 41 || resultCode != RESULT_OK || data == null) return
        val uris = mutableListOf<Uri>()
        data.clipData?.let { clip -> for (i in 0 until clip.itemCount) uris += clip.getItemAt(i).uri }
        data.data?.let { if (it !in uris) uris += it }
        ShareService.send(this, uris)
    }

    @Deprecated("Deprecated in Java")
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        build()
    }

    private fun step(title: String, detail: String, done: Boolean, action: String, always: Boolean = false, onClick: () -> Unit) {
        val r = row(dp(12)).apply {
            background = Ui.rounded(Ui.card, dp(16).toFloat())
            setPadding(dp(14), dp(12), dp(14), dp(12))
        }
        r.addView(text(if (done) "✓" else "•", 18f, if (done) Ui.green else Ui.dim, bold = true).apply { gravity = Gravity.CENTER }.lp(dp(20), WRAP))
        val col = column(dp(3))
        col.addView(text(title, 15f, bold = true))
        col.addView(text(detail, 12f, Ui.dim))
        r.addView(col.lp(0, WRAP, 1f))
        if (!done || always) r.addView(pill(action, filled = !done, onClick = onClick)) else r.addView(View(this).lp(0, 0))
        body.addView(r.lp(MATCH, WRAP))
    }
}
