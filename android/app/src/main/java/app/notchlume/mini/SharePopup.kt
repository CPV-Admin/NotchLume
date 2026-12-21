package app.notchlume.mini

import android.content.Context
import android.content.Intent
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.PixelFormat
import android.net.Uri
import android.provider.Settings
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.WindowManager
import android.view.animation.OvershootInterpolator
import android.widget.FrameLayout
import android.widget.ProgressBar
import android.widget.TextView
import app.notchlume.mini.Ui.MATCH
import app.notchlume.mini.Ui.WRAP
import app.notchlume.mini.Ui.column
import app.notchlume.mini.Ui.dp
import app.notchlume.mini.Ui.lp
import app.notchlume.mini.Ui.pill
import app.notchlume.mini.Ui.row
import app.notchlume.mini.Ui.text

/**
 * O pop-up, à maneira do AirDrop: um cartão preto que desce do topo. Usa a janela da ilha (serviço de
 * acessibilidade) se estiver ativa; senão, "aparecer por cima de outras apps"; senão fica a notificação.
 */
class SharePopup(private val service: ShareService) {
    private var host: FrameLayout? = null
    private var manager: WindowManager? = null
    private var kind: Class<out ShareState>? = null
    private var bar: ProgressBar? = null
    private var detail: TextView? = null

    val visible get() = host != null

    companion object {
        fun viewIntent(uri: Uri, mime: String) = Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, mime)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)

        fun available(ctx: Context) = IslandService.instance != null || Settings.canDrawOverlays(ctx)
    }

    fun show(state: ShareState?) {
        if (state == null) return dismiss()
        // O progresso só atualiza a barra, sem voltar a construir o cartão.
        if (state is ShareState.Progress && kind == state.javaClass && host != null) {
            bar?.progress = (state.fraction * 1000).toInt()
            detail?.text = progressText(state)
            return
        }
        val island = IslandService.instance
        val context: Context = island ?: service.takeIf { Settings.canDrawOverlays(it) } ?: return
        val isNew = host == null
        if (isNew) {
            val view = FrameLayout(context)
            val params = WindowManager.LayoutParams(
                WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.WRAP_CONTENT,
                if (island != null) WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY
                else WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                    WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
                PixelFormat.TRANSLUCENT,
            ).apply {
                gravity = Gravity.TOP
                y = context.dp(36)
            }
            val wm = context.getSystemService(Context.WINDOW_SERVICE) as WindowManager
            try {
                wm.addView(view, params)
            } catch (_: Exception) {
                return
            }
            island?.collapse(animated = false)
            manager = wm
            host = view
        }
        val view = host ?: return
        kind = state.javaClass
        view.removeAllViews()
        view.setPadding(context.dp(10), 0, context.dp(10), context.dp(12))
        view.addView(card(view.context, state))
        if (isNew) {
            view.getChildAt(0).apply {
                scaleX = 0.4f; scaleY = 0.2f; alpha = 0f
                animate().scaleX(1f).scaleY(1f).alpha(1f).setDuration(300).setInterpolator(OvershootInterpolator(0.8f)).start()
            }
        }
        if (state is ShareState.Incoming) view.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
    }

    fun dismiss() {
        host?.let { try { manager?.removeView(it) } catch (_: Exception) {} }
        host = null
        manager = null
        kind = null
    }

    private fun progressText(s: ShareState.Progress) =
        listOf(if (s.incoming) "A receber" else "A enviar", "${(s.fraction * 100).toInt()}%", s.speed)
            .filter { it.isNotEmpty() }.joinToString(" · ")

    private fun card(c: Context, state: ShareState) = c.column(c.dp(10)).apply {
        background = Ui.rounded(Color.BLACK, c.dp(28).toFloat(), c.dp(1), Color.argb(40, 255, 255, 255))
        setPadding(c.dp(18), c.dp(16), c.dp(18), c.dp(16))
        elevation = c.dp(8).toFloat()

        fun head(title: String, subtitle: String = ""): TextView {
            addView(c.text(title, 15f, bold = true).apply { maxLines = 2 })
            val sub = c.text(subtitle, 13f, Ui.dim).apply { maxLines = 2 }
            if (subtitle.isNotEmpty()) addView(sub)
            return sub
        }
        fun code(value: String) {
            addView(c.text(value.chunked(3).joinToString(" "), 30f, Ui.accent, bold = true, mono = true).apply { gravity = Gravity.CENTER }.lp(MATCH, WRAP))
        }
        fun buttons(vararg list: Pair<String, () -> Unit>) {
            val row = c.row(c.dp(8))
            list.forEachIndexed { i, (label, action) ->
                row.addView(c.pill(label, filled = i == list.lastIndex, onClick = action).lp(0, WRAP, 1f))
            }
            addView(row.lp(MATCH, WRAP))
        }

        when (state) {
            ShareState.Searching -> {
                head("A procurar o Mac…", "Têm de estar na mesma rede Wi‑Fi")
                buttons("Cancelar" to { service.cancel() })
            }
            is ShareState.Choose -> {
                head("Enviar para…")
                state.macs.take(4).forEach { m -> addView(c.pill(m.name, filled = true) { service.answer(m.id) }.lp(MATCH, WRAP)) }
                buttons("Cancelar" to { service.cancel() })
            }
            is ShareState.Waiting -> {
                head(state.name, "À espera que aceites no Mac…")
                buttons("Cancelar" to { service.cancel() })
            }
            is ShareState.Incoming -> {
                head("${state.name} quer enviar", state.summary)
                state.code?.let { code(it) }
                buttons("Recusar" to { service.answer("no") }, "Aceitar" to { service.answer("yes") })
            }
            is ShareState.Progress -> {
                addView(c.text(state.title, 15f, bold = true).apply { maxLines = 1 })
                val progress = ProgressBar(c, null, android.R.attr.progressBarStyleHorizontal).apply {
                    max = 1000
                    this.progress = (state.fraction * 1000).toInt()
                    progressTintList = ColorStateList.valueOf(Ui.accent)
                }
                addView(progress.lp(MATCH, c.dp(8)))
                val sub = c.text(progressText(state), 12f, Ui.dim, mono = true)
                addView(sub)
                bar = progress
                detail = sub
                buttons("Cancelar" to { service.cancel() })
            }
            is ShareState.Done -> {
                head("✓ ${state.text}")
                val open = state.open
                if (open != null) {
                    buttons("Fechar" to { service.show(null) }, "Abrir" to {
                        try { c.startActivity(viewIntent(open, state.mime)) } catch (_: Exception) {}
                        service.show(null)
                    })
                } else {
                    buttons("OK" to { service.show(null) })
                }
            }
            is ShareState.Failed -> {
                head(state.text)
                buttons("OK" to { service.show(null) })
            }
        }
    }
}
