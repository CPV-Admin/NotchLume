package app.notchlume.mini

import android.accessibilityservice.AccessibilityService
import android.annotation.SuppressLint
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.res.Configuration
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Outline
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.RectF
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.view.GestureDetector
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewOutlineProvider
import android.view.WindowInsets
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.animation.DecelerateInterpolator
import android.view.animation.OvershootInterpolator
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import app.notchlume.mini.Ui.WRAP
import app.notchlume.mini.Ui.dp
import app.notchlume.mini.Ui.lp
import app.notchlume.mini.Ui.row
import app.notchlume.mini.Ui.text
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.abs

/**
 * A ilha à volta da câmara. É um serviço de acessibilidade só para poder desenhar por cima da barra
 * de estado e receber toques ali (uma janela normal fica por baixo da barra). Não lê o ecrã.
 */
class IslandService : AccessibilityService() {

    companion object {
        var instance: IslandService? = null
            private set
    }

    private val main = Handler(Looper.getMainLooper())
    private lateinit var wm: WindowManager
    private var island: IslandView? = null
    private var panelHost: FrameLayout? = null
    private var panel: PanelView? = null
    private var expanded = false

    private val clockTick = object : Runnable {
        override fun run() {
            island?.updateClock()
            main.postDelayed(this, 1000 - System.currentTimeMillis() % 1000)
        }
    }
    private val musicListener = { main.post { island?.updateMusic() }; Unit }
    private val batteryReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            island?.updateBattery()
            if (expanded && panel?.tab == Tab.TODAY) panel?.refreshAll()
        }
    }
    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == Intent.ACTION_SCREEN_OFF) {
                collapse(animated = false)
                main.removeCallbacks(clockTick)
            } else {
                main.removeCallbacks(clockTick)
                main.post(clockTick)
            }
        }
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        wm = getSystemService(WINDOW_SERVICE) as WindowManager
        Music.refresh(this)
        Music.addListener(musicListener)
        registerReceiver(batteryReceiver, IntentFilter().apply {
            addAction(Intent.ACTION_BATTERY_CHANGED)
            addAction(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
        })
        registerReceiver(screenReceiver, IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_SCREEN_ON)
        })
        showIsland()
        main.post(clockTick)
        ShareService.start(this)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}
    override fun onInterrupt() {}

    override fun onDestroy() {
        instance = null
        main.removeCallbacksAndMessages(null)
        Music.removeListener(musicListener)
        try { unregisterReceiver(batteryReceiver) } catch (_: Exception) {}
        try { unregisterReceiver(screenReceiver) } catch (_: Exception) {}
        removePanel()
        island?.let { try { wm.removeView(it) } catch (_: Exception) {} }
        island = null
        super.onDestroy()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        if (!::wm.isInitialized) return // a Samsung manda isto antes de ligar o serviço
        collapse(animated = false)
        island?.let { try { wm.removeView(it) } catch (_: Exception) {} }
        island = null
        showIsland()
    }

    // MARK: Geometria (câmara e barra de estado)

    private data class Geometry(val centerX: Int, val top: Int, val height: Int, val camera: Int, val statusBar: Int, val screenW: Int)

    private fun geometry(): Geometry {
        val metrics = wm.currentWindowMetrics
        val insets = metrics.windowInsets
        val screenW = metrics.bounds.width()
        val status = insets.getInsetsIgnoringVisibility(WindowInsets.Type.statusBars()).top.coerceAtLeast(dp(24))
        val cut: Rect? = insets.displayCutout?.boundingRects?.firstOrNull { it.top <= 0 || it.top < status }
        return if (cut != null && cut.width() < screenW / 2) {
            // O recorte vai do topo até abaixo da câmara; a lente fica a meio da barra de estado.
            val h = cut.width() + dp(4)
            val cy = minOf(cut.height(), status) / 2
            Geometry(cut.centerX(), (cy - h / 2).coerceAtLeast(0), h, cut.width(), status, screenW)
        } else {
            Geometry(screenW / 2, dp(6), dp(30), dp(16), status, screenW)
        }
    }

    // MARK: Ilha fechada

    private fun showIsland() {
        if (island != null) return
        // Em horizontal a câmara fica de lado: não mostramos a ilha.
        if (resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE) return
        val g = geometry()
        val view = IslandView(this, g.camera, g.height)
        val lp = WindowManager.LayoutParams(
            view.pillWidth, g.height,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
            x = g.centerX - g.screenW / 2 + view.centerShift
            y = g.top
            layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
        }
        view.onTap = { expand(null) }
        view.onSwipe = { forward -> if (forward) Music.next() else Music.previous() }
        view.onLongPress = { Music.openApp(this) }
        wm.addView(view, lp)
        island = view
        view.updateClock()
        view.updateBattery()
        view.updateMusic()
    }

    // MARK: Painel aberto

    fun expand(tab: Tab?) {
        if (expanded) {
            tab?.let { panel?.select(it) }
            return
        }
        val g = geometry()
        expanded = true
        val p = PanelView(this, onAddFiles = { openPicker() }, onLeave = { collapse() })
        val start = tab ?: if (Music.track != null) Tab.MUSIC else Tab.TODAY
        p.select(start)
        val host = object : FrameLayout(this) {
            override fun dispatchKeyEvent(event: KeyEvent): Boolean {
                if (event.keyCode == KeyEvent.KEYCODE_BACK && event.action == KeyEvent.ACTION_UP) {
                    collapse(); return true
                }
                return super.dispatchKeyEvent(event)
            }
        }
        val card = FrameLayout(this).apply {
            background = Ui.rounded(Color.BLACK, dp(34).toFloat())
            setPadding(0, g.top + g.height, 0, 0)
            elevation = dp(10).toFloat()
            addView(p)
        }
        host.addView(card, FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.WRAP_CONTENT))
        host.setPadding(dp(8), 0, dp(8), dp(16))
        host.setOnTouchListener { _, e ->
            if (e.action == MotionEvent.ACTION_OUTSIDE) { collapse(); true } else false
        }
        val lp = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP
            y = 0
            layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
            softInputMode = WindowManager.LayoutParams.SOFT_INPUT_ADJUST_NOTHING
        }
        wm.addView(host, lp)
        panelHost = host
        panel = p
        island?.visibility = View.INVISIBLE

        // A ilha "cresce" até ao painel.
        card.pivotX = (g.centerX - dp(8)).toFloat()
        card.pivotY = 0f
        card.scaleX = 0.35f
        card.scaleY = 0.12f
        card.alpha = 0f
        card.animate().scaleX(1f).scaleY(1f).alpha(1f).setDuration(320)
            .setInterpolator(OvershootInterpolator(0.7f)).start()
        host.performHapticFeedback(HapticFeedbackConstants.CONTEXT_CLICK)
    }

    fun collapse(animated: Boolean = true) {
        if (!expanded) return
        expanded = false
        val host = panelHost ?: return
        val card = host.getChildAt(0)
        island?.visibility = View.VISIBLE
        if (!animated || card == null) {
            removePanel()
            return
        }
        card.animate().scaleX(0.35f).scaleY(0.12f).alpha(0f).setDuration(200)
            .setInterpolator(DecelerateInterpolator()).withEndAction { removePanel() }.start()
    }

    private fun removePanel() {
        panelHost?.let { try { wm.removeView(it) } catch (_: Exception) {} }
        panelHost = null
        panel = null
    }

    private fun openPicker() {
        collapse(animated = false)
        startActivity(Intent(this, PickerActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }
}

/**
 * A pílula fechada, simétrica à volta da câmara.
 * Sem música: só a percentagem da bateria à direita.
 * A tocar: capa à esquerda e barras a dançar à direita, na cor da capa (como no Mac).
 */
@SuppressLint("ViewConstructor")
class IslandView(context: Context, private val camera: Int, private val h: Int) : FrameLayout(context) {
    var onTap: () -> Unit = {}
    var onSwipe: (forward: Boolean) -> Unit = {}
    var onLongPress: () -> Unit = {}

    private val art = ImageView(context)
    private val percent = context.text("", 11f, bold = true, mono = true).apply { gravity = Gravity.CENTER }
    private val bars = Bars(context)
    private val content = context.row(0)
    private val gap = context.dp(4)
    private val sideW = context.dp(26)
    private val pad = context.dp(6)
    val pillWidth = 2 * (pad + sideW + gap) + camera
    val centerShift = 0

    private val gestures = GestureDetector(context, object : GestureDetector.SimpleOnGestureListener() {
        override fun onDown(e: MotionEvent) = true
        override fun onSingleTapUp(e: MotionEvent): Boolean { onTap(); return true }
        override fun onLongPress(e: MotionEvent) {
            performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
            onLongPress()
        }
        override fun onFling(e1: MotionEvent?, e2: MotionEvent, vx: Float, vy: Float): Boolean {
            if (abs(vx) < abs(vy) || abs(vx) < 400) return false
            val forward = vx < 0 // deslizar para a esquerda = próxima
            performHapticFeedback(HapticFeedbackConstants.CONTEXT_CLICK)
            nudge(forward)
            onSwipe(forward)
            return true
        }
    })

    init {
        background = Ui.rounded(Color.BLACK, h / 2f)
        outlineProvider = object : ViewOutlineProvider() {
            override fun getOutline(view: View, outline: Outline) = outline.setRoundRect(0, 0, view.width, view.height, h / 2f)
        }
        clipToOutline = true
        val c = context
        val artSize = (h - c.dp(8)).coerceAtMost(sideW)
        art.scaleType = ImageView.ScaleType.CENTER_CROP
        art.outlineProvider = object : ViewOutlineProvider() {
            override fun getOutline(view: View, outline: Outline) = outline.setRoundRect(0, 0, view.width, view.height, c.dp(5).toFloat())
        }
        art.clipToOutline = true
        art.visibility = INVISIBLE

        val left = FrameLayout(c)
        left.addView(art, LayoutParams(artSize, artSize, Gravity.CENTER))
        val right = FrameLayout(c)
        right.addView(percent, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        right.addView(bars, LayoutParams(c.dp(18), artSize, Gravity.CENTER))
        bars.visibility = GONE

        content.gravity = Gravity.CENTER_VERTICAL
        content.setPadding(pad, 0, pad, 0)
        content.addView(left.lp(sideW, LinearLayout.LayoutParams.MATCH_PARENT))
        content.addView(View(c).lp(gap * 2 + camera, 1)) // espaço da câmara
        content.addView(right.lp(sideW, LinearLayout.LayoutParams.MATCH_PARENT))
        addView(content, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.MATCH_PARENT, Gravity.CENTER))
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean = gestures.onTouchEvent(event)

    fun updateClock() {}

    fun updateBattery() {
        val b = Battery.read(context)
        percent.setTextColor(b.tint)
        percent.text = "${b.level}%"
    }

    fun updateMusic() {
        val t = Music.track
        val playing = t?.playing == true
        if (t != null && t.art != null) {
            art.setImageBitmap(t.art)
            art.visibility = VISIBLE
            art.alpha = if (playing) 1f else 0.55f
        } else {
            art.visibility = INVISIBLE
        }
        bars.color = t?.art?.let { dominant(it) } ?: Ui.accent
        bars.playing = playing
        bars.visibility = if (playing) VISIBLE else GONE
        percent.visibility = if (playing) GONE else VISIBLE
    }

    /** Cor viva da capa (média dos píxeis mais saturados). */
    private fun dominant(bmp: android.graphics.Bitmap): Int {
        val small = android.graphics.Bitmap.createScaledBitmap(bmp, 12, 12, true)
        var r = 0L; var g = 0L; var b = 0L; var n = 0L
        val hsv = FloatArray(3)
        for (y in 0 until 12) for (x in 0 until 12) {
            val p = small.getPixel(x, y)
            Color.colorToHSV(p, hsv)
            if (hsv[1] > 0.25f && hsv[2] > 0.3f) { r += Color.red(p); g += Color.green(p); b += Color.blue(p); n++ }
        }
        if (n == 0L) return Ui.white
        Color.colorToHSV(Color.rgb((r / n).toInt(), (g / n).toInt(), (b / n).toInt()), hsv)
        hsv[1] = hsv[1].coerceAtLeast(0.45f); hsv[2] = hsv[2].coerceAtLeast(0.85f)
        return Color.HSVToColor(hsv)
    }

    /** Pequeno empurrão para o lado ao mudar de música. */
    private fun nudge(forward: Boolean) {
        val d = context.dp(8).toFloat() * if (forward) -1 else 1
        content.animate().translationX(d).setDuration(90).withEndAction {
            content.animate().translationX(0f).setDuration(260).setInterpolator(OvershootInterpolator(2f)).start()
        }.start()
    }
}

/** Quatro barras a dançar enquanto a música toca. */
class Bars(context: Context) : View(context) {
    var color = Color.WHITE
        set(v) { field = v; invalidate() }
    var playing = false
        set(v) { field = v; invalidate() }
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val r = RectF()
    private val speeds = floatArrayOf(1.0f, 1.45f, 0.8f, 1.25f)
    private val phases = floatArrayOf(0f, 1.7f, 3.1f, 4.4f)

    override fun onDraw(canvas: Canvas) {
        paint.color = color
        val n = 4
        val bw = width / (n * 2f - 1)
        val t = System.nanoTime() / 1e9f
        for (i in 0 until n) {
            val k = if (playing) 0.25f + 0.75f * (0.5f + 0.5f * kotlin.math.sin(t * 6f * speeds[i] + phases[i])) else 0.2f
            val bh = height * k
            val x = i * bw * 2
            r.set(x, (height - bh) / 2, x + bw, (height + bh) / 2)
            canvas.drawRoundRect(r, bw / 2, bw / 2, paint)
        }
        if (playing && isShown) postInvalidateOnAnimation()
    }
}

/** Ícone de bateria desenhado à mão (contorno, nível e terminal). */
class BatteryIcon(context: Context) : View(context) {
    private var level = 100
    private var charging = false
    private var color = Color.WHITE
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val r = RectF()

    fun set(level: Int, charging: Boolean, color: Int) {
        this.level = level
        this.charging = charging
        this.color = color
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        val d = resources.displayMetrics.density
        val tip = 2f * d
        val stroke = 1.2f * d
        paint.color = color
        paint.alpha = 140
        paint.style = Paint.Style.STROKE
        paint.strokeWidth = stroke
        r.set(stroke / 2, stroke / 2, width - tip - stroke / 2, height - stroke / 2)
        canvas.drawRoundRect(r, 3f * d, 3f * d, paint)
        paint.style = Paint.Style.FILL
        r.set(width - tip, height * 0.32f, width.toFloat(), height * 0.68f)
        canvas.drawRoundRect(r, d, d, paint)
        paint.alpha = 255
        val inset = stroke + 1.2f * d
        val w = (width - tip - inset * 2) * (level.coerceIn(0, 100) / 100f)
        r.set(inset, inset, inset + w, height - inset)
        canvas.drawRoundRect(r, 1.5f * d, 1.5f * d, paint)
    }
}
