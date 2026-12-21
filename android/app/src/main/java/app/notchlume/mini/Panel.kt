package app.notchlume.mini

import android.annotation.SuppressLint
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.text.Editable
import android.text.TextWatcher
import android.view.Gravity
import android.view.View
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.SeekBar
import android.widget.TextView
import app.notchlume.mini.Ui.MATCH
import app.notchlume.mini.Ui.WRAP
import app.notchlume.mini.Ui.column
import app.notchlume.mini.Ui.dp
import app.notchlume.mini.Ui.lp
import app.notchlume.mini.Ui.pill
import app.notchlume.mini.Ui.row
import app.notchlume.mini.Ui.text
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

enum class Tab(val label: String) { MUSIC("Música"), TODAY("Hoje"), NOTES("Notas"), SHARE("Partilhar") }

/**
 * O painel aberto: separadores Música, Hoje, Notas e Partilhar.
 * Usado na ilha (por cima de tudo) e na própria app.
 */
@SuppressLint("ViewConstructor")
class PanelView(
    context: Context,
    private val onAddFiles: () -> Unit,
    private val onLeave: () -> Unit = {},
) : LinearLayout(context) {

    private val pt = Locale("pt", "PT")
    private val main = Handler(Looper.getMainLooper())
    private val content = FrameLayout(context)
    private val tabViews = mutableMapOf<Tab, TextView>()
    var tab: Tab = Tab.MUSIC
        private set

    // Música
    private val art = ImageView(context)
    private val title = context.text("", 16f, bold = true)
    private val artist = context.text("", 13f, Ui.dim)
    private val seek = SeekBar(context)
    private val elapsed = context.text("0:00", 11f, Ui.faint, mono = true)
    private val remaining = context.text("-0:00", 11f, Ui.faint, mono = true)
    private val playButton = context.text("▶", 22f, bold = true)
    private var seeking = false

    // Hoje
    private val todayBox = context.column(context.dp(10))

    // Notas
    private val notes = EditText(context)
    private val saveNotes = Runnable { Notes.save(context, notes.text.toString()) }

    // Partilhar
    private val shelfBox = context.column(context.dp(8))

    private val musicListener = { main.post { updateMusic() }; Unit }
    private val shelfListener = { main.post { updateShelf() }; Unit }
    private val ticker = object : Runnable {
        override fun run() {
            if (tab == Tab.MUSIC) updateProgress()
            main.postDelayed(this, 500)
        }
    }

    init {
        orientation = VERTICAL
        setPadding(context.dp(18), context.dp(10), context.dp(18), context.dp(18))

        // Separadores
        val tabs = context.row(context.dp(6))
        Tab.entries.forEach { t ->
            val v = context.text(t.label, 13f, bold = true).apply {
                gravity = Gravity.CENTER
                setPadding(context.dp(12), context.dp(7), context.dp(12), context.dp(7))
                setOnClickListener { select(t) }
            }
            tabViews[t] = v
            tabs.addView(v)
        }
        addView(tabs.lp(WRAP, WRAP))
        addView(content.lp(MATCH, WRAP).apply { setPadding(0, context.dp(14), 0, 0) })

        buildMusic()
        select(Tab.MUSIC)
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        Music.addListener(musicListener)
        Shelf.addListener(shelfListener)
        main.post(ticker)
        refreshAll()
    }

    override fun onDetachedFromWindow() {
        super.onDetachedFromWindow()
        Music.removeListener(musicListener)
        Shelf.removeListener(shelfListener)
        main.removeCallbacks(ticker)
        main.removeCallbacks(saveNotes)
        Notes.save(context, notes.text.toString())
    }

    fun refreshAll() {
        updateMusic()
        updateToday()
        updateShelf()
    }

    fun select(t: Tab) {
        tab = t
        tabViews.forEach { (k, v) ->
            v.background = if (k == t) Ui.rounded(Color.argb(40, 255, 255, 255), context.dp(16).toFloat()) else null
            v.setTextColor(if (k == t) Ui.white else Ui.dim)
        }
        content.removeAllViews()
        when (t) {
            Tab.MUSIC -> { content.addView(musicView); updateMusic() }
            Tab.TODAY -> { content.addView(todayBox); updateToday() }
            Tab.NOTES -> content.addView(notesView())
            Tab.SHARE -> { content.addView(shelfBox); updateShelf() }
        }
    }

    // MARK: Música

    private lateinit var musicView: LinearLayout
    private lateinit var musicEmpty: TextView
    private lateinit var musicBody: LinearLayout

    private fun buildMusic() {
        val c = context
        musicView = c.column()
        musicEmpty = c.text("Nada a tocar", 14f, Ui.dim).apply { gravity = Gravity.CENTER; setPadding(0, c.dp(28), 0, c.dp(28)) }
        musicBody = c.column(c.dp(12))

        val top = c.row(c.dp(14))
        art.scaleType = ImageView.ScaleType.CENTER_CROP
        art.clipToOutline = true
        art.background = Ui.rounded(Ui.card, c.dp(14).toFloat())
        art.setOnClickListener { Music.openApp(c); onLeave() }
        top.addView(art.lp(c.dp(76), c.dp(76)))
        val texts = c.column(c.dp(4))
        title.maxLines = 2
        artist.maxLines = 1
        texts.addView(title)
        texts.addView(artist)
        top.addView(texts.lp(0, WRAP, 1f))
        musicBody.addView(top)

        seek.max = 1000
        seek.progressTintList = android.content.res.ColorStateList.valueOf(Ui.white)
        seek.thumbTintList = android.content.res.ColorStateList.valueOf(Ui.white)
        seek.progressBackgroundTintList = android.content.res.ColorStateList.valueOf(Color.argb(60, 255, 255, 255))
        seek.setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
            override fun onProgressChanged(sb: SeekBar, p: Int, fromUser: Boolean) {}
            override fun onStartTrackingTouch(sb: SeekBar) { seeking = true }
            override fun onStopTrackingTouch(sb: SeekBar) {
                seeking = false
                val d = Music.track?.duration ?: 0
                if (d > 0) Music.seekTo(d * sb.progress / 1000)
            }
        })
        musicBody.addView(seek.lp(MATCH, WRAP))
        val times = c.row()
        times.addView(elapsed)
        times.addView(View(c).lp(0, 1, 1f))
        times.addView(remaining)
        musicBody.addView(times.lp(MATCH, WRAP).apply { setPadding(c.dp(12), 0, c.dp(12), 0) })

        val controls = c.row(c.dp(34), Gravity.CENTER)
        val prev = c.text("⏮", 22f).apply { setOnClickListener { Music.previous() } }
        playButton.gravity = Gravity.CENTER
        playButton.setTextColor(Color.BLACK)
        playButton.background = Ui.rounded(Ui.white, c.dp(26).toFloat())
        playButton.setOnClickListener { Music.playPause() }
        val next = c.text("⏭", 22f).apply { setOnClickListener { Music.next() } }
        controls.addView(prev)
        controls.addView(playButton.lp(c.dp(52), c.dp(52)))
        controls.addView(next)
        musicBody.addView(controls.lp(MATCH, WRAP))

        musicView.addView(musicEmpty)
        musicView.addView(musicBody)
    }

    private fun updateMusic() {
        if (!this::musicView.isInitialized) return
        val t = Music.track
        if (t == null) {
            musicEmpty.text = if (Music.hasAccess(context)) "Nada a tocar" else "Ativa o acesso às notificações na app NotchLume para ver a música."
            musicEmpty.visibility = VISIBLE
            musicBody.visibility = GONE
            return
        }
        musicEmpty.visibility = GONE
        musicBody.visibility = VISIBLE
        title.text = t.title
        artist.text = t.artist
        if (t.art != null) art.setImageBitmap(t.art) else art.setImageDrawable(null)
        playButton.text = if (t.playing) "⏸" else "▶"
        updateProgress()
    }

    private fun updateProgress() {
        val t = Music.track ?: return
        val pos = t.positionNow()
        if (!seeking && t.duration > 0) seek.progress = (pos * 1000 / t.duration).toInt()
        elapsed.text = time(pos)
        remaining.text = if (t.duration > 0) "-" + time(t.duration - pos) else ""
    }

    private fun time(ms: Long): String {
        val s = (ms / 1000).coerceAtLeast(0)
        return if (s >= 3600) String.format("%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) else String.format("%d:%02d", s / 60, s % 60)
    }

    // MARK: Hoje

    private fun updateToday() {
        val c = context
        todayBox.removeAllViews()
        val now = Date()
        val day = SimpleDateFormat("EEEE", pt).format(now).replaceFirstChar { it.uppercase() }
        val date = SimpleDateFormat("d 'de' MMMM", pt).format(now)
        val head = c.row(c.dp(12))
        val dateCol = c.column(c.dp(3))
        dateCol.addView(c.text(day, 13f, Ui.accent, bold = true))
        dateCol.addView(c.text(date, 22f, bold = true))
        head.addView(dateCol.lp(0, WRAP, 1f))

        // Bateria
        val b = Battery.read(c)
        val bat = c.column(c.dp(3)).apply { gravity = Gravity.END }
        bat.addView(c.text("${b.level}%", 22f, b.tint, bold = true, mono = true))
        bat.addView(c.text(if (b.powerSave) "Poupança de energia" else if (b.charging) "A carregar" else "Bateria", 11f, Ui.dim))
        head.addView(bat)
        todayBox.addView(head)

        // Meteorologia
        val w = Weather.report
        if (w != null) {
            val box = c.row(c.dp(12))
            box.background = Ui.rounded(Ui.card, c.dp(14).toFloat())
            box.setPadding(c.dp(12), c.dp(10), c.dp(12), c.dp(10))
            box.addView(c.text(Weather.emoji(w), 26f))
            val col = c.column(c.dp(3))
            col.addView(c.text("${w.temp}°  ${Weather.summary(w)}", 15f, bold = true))
            val rain = if (w.rain >= 20) "  ☂ ${w.rain}%" else ""
            col.addView(c.text("${w.high}° / ${w.low}°  ·  ${w.place}$rain", 12f, Ui.dim))
            box.addView(col.lp(0, WRAP, 1f))
            todayBox.addView(box)
        } else if (!Weather.hasLocation(c)) {
            todayBox.addView(c.text("Abre a app NotchLume para ativar a meteorologia.", 12f, Ui.faint))
        }
        Weather.refresh(c) { if (tab == Tab.TODAY) updateToday() }

        // Calendário
        if (!Agenda.hasAccess(c)) {
            todayBox.addView(c.text("Abre a app NotchLume para mostrar o calendário.", 12f, Ui.faint))
        } else {
            val events = Agenda.upcoming(c)
            if (events.isEmpty()) {
                todayBox.addView(c.text("Sem eventos hoje nem amanhã 🎉", 13f, Ui.dim))
            } else {
                val fmt = SimpleDateFormat("HH:mm", pt)
                val today = SimpleDateFormat("yyyyMMdd", pt).format(now)
                events.forEach { e ->
                    val r = c.row(c.dp(10))
                    r.addView(View(c).apply {
                        background = Ui.rounded(e.color or 0xFF000000.toInt(), c.dp(2).toFloat())
                    }.lp(c.dp(4), c.dp(30)))
                    val col = c.column(c.dp(2))
                    col.addView(c.text(e.title, 14f, bold = true).apply { maxLines = 1 })
                    val isToday = SimpleDateFormat("yyyyMMdd", pt).format(Date(e.begin)) <= today
                    val whenText = when {
                        e.allDay -> if (isToday) "Hoje · todo o dia" else "Amanhã · todo o dia"
                        else -> (if (isToday) "Hoje" else "Amanhã") + " · " + fmt.format(Date(e.begin)) + "–" + fmt.format(Date(e.end))
                    }
                    col.addView(c.text(whenText, 12f, Ui.dim))
                    r.addView(col.lp(0, WRAP, 1f))
                    todayBox.addView(r)
                }
            }
        }
    }

    // MARK: Notas

    private fun notesView(): View {
        val c = context
        if (notes.parent == null) {
            notes.setText(Notes.load(c))
            notes.setTextColor(Ui.white)
            notes.setHintTextColor(Ui.faint)
            notes.hint = "Escreve aqui uma nota rápida…"
            notes.textSize = 15f
            notes.gravity = Gravity.TOP or Gravity.START
            notes.minLines = 5
            notes.maxLines = 9
            notes.background = Ui.rounded(Ui.card, c.dp(14).toFloat())
            notes.setPadding(c.dp(14), c.dp(12), c.dp(14), c.dp(12))
            notes.addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
                override fun afterTextChanged(s: Editable?) {
                    main.removeCallbacks(saveNotes)
                    main.postDelayed(saveNotes, 400)
                }
            })
        }
        return notes.lp(MATCH, WRAP)
    }

    // MARK: Partilhar

    private fun updateShelf() {
        val c = context
        shelfBox.removeAllViews()
        val items = Shelf.items(c)
        val actions = c.row(c.dp(8))
        actions.addView(c.pill("＋ Adicionar") { onAddFiles() })
        if (items.isNotEmpty()) {
            actions.addView(c.pill("Enviar para o Mac", filled = true) {
                onLeave()
                ShareService.send(c, items.map { it.uri })
            })
            actions.addView(c.pill("Quick Share") { share(items) })
            actions.addView(View(c).lp(0, 1, 1f))
            actions.addView(c.pill("Limpar") { Shelf.clear(c) })
        }
        shelfBox.addView(actions.lp(MATCH, WRAP))

        if (items.isEmpty()) {
            shelfBox.addView(c.text("Junta ficheiros aqui e envia-os para o Mac ou por Quick Share.", 13f, Ui.dim).apply {
                setPadding(0, c.dp(10), 0, c.dp(4))
            })
            return
        }
        val scroll = HorizontalScrollView(c).apply { isHorizontalScrollBarEnabled = false }
        val strip = c.row(c.dp(10))
        items.forEach { item ->
            val card = c.column(c.dp(4)).apply {
                gravity = Gravity.CENTER_HORIZONTAL
                background = Ui.rounded(Ui.card, c.dp(14).toFloat())
                setPadding(c.dp(10), c.dp(10), c.dp(10), c.dp(8))
                setOnClickListener { share(listOf(item)) }
                setOnLongClickListener { Shelf.remove(c, item); true }
            }
            card.addView(c.text(icon(item.mime), 26f).apply { gravity = Gravity.CENTER })
            card.addView(c.text(item.name, 11f, bold = true).apply {
                maxLines = 2; gravity = Gravity.CENTER; ellipsize = android.text.TextUtils.TruncateAt.MIDDLE
            }.lp(c.dp(84), WRAP))
            card.addView(c.text(Shelf.formatSize(item.size), 10f, Ui.faint, mono = true))
            strip.addView(card)
        }
        scroll.addView(strip)
        shelfBox.addView(scroll.lp(MATCH, WRAP))
        shelfBox.addView(c.text("Toca num ficheiro para o partilhar sozinho · mantém para o tirar", 11f, Ui.faint))
    }

    private fun icon(mime: String) = when {
        mime.startsWith("image/") -> "🖼️"
        mime.startsWith("video/") -> "🎬"
        mime.startsWith("audio/") -> "🎵"
        mime == "application/pdf" -> "📕"
        mime.contains("zip") || mime.contains("compressed") -> "🗜️"
        mime.startsWith("text/") -> "📝"
        else -> "📄"
    }

    /** Partilha por Quick Share (Samsung ou Google); se não houver, abre a folha de partilha normal. */
    private fun share(items: List<Shelf.Item>) {
        if (items.isEmpty()) return
        val c = context
        val uris = ArrayList(items.map { it.uri })
        val mime = items.map { it.mime }.distinct().singleOrNull() ?: "*/*"
        fun base() = (if (uris.size == 1) Intent(Intent.ACTION_SEND).putExtra(Intent.EXTRA_STREAM, uris[0])
        else Intent(Intent.ACTION_SEND_MULTIPLE).putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)).apply {
            type = mime
            clipData = ClipData.newRawUri(items[0].name, uris[0]).also { clip ->
                uris.drop(1).forEach { clip.addItem(ClipData.Item(it)) }
            }
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        onLeave()
        for (pkg in listOf("com.samsung.android.app.sharelive", "com.google.android.gms")) {
            val intent = base().setPackage(pkg)
            if (intent.resolveActivity(c.packageManager) != null) {
                try {
                    c.startActivity(intent)
                    return
                } catch (_: Exception) {
                }
            }
        }
        c.startActivity(Intent.createChooser(base(), "Partilhar").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    @Suppress("unused")
    private fun dot(color: Int) = View(context).apply {
        background = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(color) }
    }
}
