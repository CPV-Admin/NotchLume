package app.notchlume.share

import android.content.Context
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import android.widget.TextView

/** Pequenos ajudantes para construir a interface em código (sem XML). */
object Ui {
    val accent = Color.parseColor("#8E9BFF")
    val white = Color.WHITE
    val dim = Color.argb(140, 255, 255, 255)
    val faint = Color.argb(90, 255, 255, 255)
    val card = Color.argb(22, 255, 255, 255)
    val green = Color.parseColor("#34C759")
    val yellow = Color.parseColor("#FFD633")
    val red = Color.parseColor("#FF453A")

    fun Context.dp(v: Float): Int = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, resources.displayMetrics).toInt()
    fun Context.dp(v: Int): Int = dp(v.toFloat())

    fun rounded(color: Int, radius: Float, stroke: Int = 0, strokeColor: Int = 0): GradientDrawable =
        GradientDrawable().apply {
            setColor(color)
            cornerRadius = radius
            if (stroke > 0) setStroke(stroke, strokeColor)
        }

    fun Context.text(
        value: String = "",
        size: Float = 13f,
        color: Int = white,
        bold: Boolean = false,
        mono: Boolean = false,
    ): TextView = TextView(this).apply {
        text = value
        setTextColor(color)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, size)
        typeface = when {
            mono && bold -> Typeface.create("sans-serif-medium", Typeface.BOLD)
            bold -> Typeface.create("sans-serif", Typeface.BOLD)
            else -> Typeface.create("sans-serif", Typeface.NORMAL)
        }
        if (mono) fontFeatureSettings = "tnum"
        includeFontPadding = false
    }

    fun Context.row(spacing: Int = 0, gravity: Int = Gravity.CENTER_VERTICAL): LinearLayout = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL
        this.gravity = gravity
        if (spacing > 0) {
            showDividers = LinearLayout.SHOW_DIVIDER_MIDDLE
            dividerDrawable = GradientDrawable().apply { setSize(spacing, 1) }
        }
    }

    fun Context.column(spacing: Int = 0): LinearLayout = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        if (spacing > 0) {
            showDividers = LinearLayout.SHOW_DIVIDER_MIDDLE
            dividerDrawable = GradientDrawable().apply { setSize(1, spacing) }
        }
    }

    /** Botão em forma de pílula. */
    fun Context.pill(label: String, filled: Boolean = false, onClick: () -> Unit): TextView =
        text(label, 13f, if (filled) Color.BLACK else white, bold = true).apply {
            gravity = Gravity.CENTER
            setPadding(dp(14), dp(8), dp(14), dp(8))
            background = rounded(if (filled) accent else card, dp(18).toFloat())
            setOnClickListener { onClick() }
        }

    fun <T : View> T.lp(w: Int, h: Int, weight: Float = 0f): T {
        layoutParams = LinearLayout.LayoutParams(w, h, weight)
        return this
    }

    const val MATCH = LinearLayout.LayoutParams.MATCH_PARENT
    const val WRAP = LinearLayout.LayoutParams.WRAP_CONTENT
}
