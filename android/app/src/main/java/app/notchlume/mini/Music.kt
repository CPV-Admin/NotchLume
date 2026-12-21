package app.notchlume.mini

import android.content.ComponentName
import android.content.Context
import android.graphics.Bitmap
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.service.notification.NotificationListenerService

/** Só existe para o Android nos deixar ver as sessões de música (acesso às notificações). */
class MediaListener : NotificationListenerService() {
    override fun onListenerConnected() {
        Music.refresh(this)
    }
}

/** A música a tocar em qualquer app (Spotify, YouTube Music, Samsung Music…). */
object Music {
    data class Track(
        val title: String,
        val artist: String,
        val art: Bitmap?,
        val duration: Long,
        val position: Long,
        val positionAt: Long,
        val speed: Float,
        val playing: Boolean,
        val pkg: String,
    ) {
        /** Posição atual extrapolada (ms). */
        fun positionNow(): Long {
            if (!playing) return position
            val p = position + ((SystemClock.elapsedRealtime() - positionAt) * speed).toLong()
            return if (duration > 0) p.coerceIn(0, duration) else p.coerceAtLeast(0)
        }
    }

    var track: Track? = null
        private set
    private val listeners = mutableListOf<() -> Unit>()
    private var controller: MediaController? = null
    private var manager: MediaSessionManager? = null
    private var sessionsListener: MediaSessionManager.OnActiveSessionsChangedListener? = null
    private val main = Handler(Looper.getMainLooper())

    /** Ao saltar de faixa a app passa uns instantes sem título: seguramos a anterior até 3 s. */
    private var heldSince = 0L
    private val releaseHold = Runnable { publish(force = true) }

    fun addListener(l: () -> Unit) { listeners += l }
    fun removeListener(l: () -> Unit) { listeners -= l }

    fun hasAccess(ctx: Context): Boolean {
        val enabled = android.provider.Settings.Secure.getString(ctx.contentResolver, "enabled_notification_listeners") ?: ""
        return enabled.contains(ComponentName(ctx, MediaListener::class.java).flattenToString())
    }

    private val callback = object : MediaController.Callback() {
        override fun onMetadataChanged(metadata: MediaMetadata?) = publish()
        override fun onPlaybackStateChanged(state: PlaybackState?) {
            // Se outra app começou a tocar, passa para ela.
            pick()
            publish()
        }
        override fun onSessionDestroyed() {
            pick()
            publish()
        }
    }

    fun refresh(ctx: Context) {
        main.post {
            if (!hasAccess(ctx)) return@post
            val m = manager ?: (ctx.getSystemService(Context.MEDIA_SESSION_SERVICE) as MediaSessionManager).also { manager = it }
            val component = ComponentName(ctx, MediaListener::class.java)
            componentName = component
            if (sessionsListener == null) {
                val l = MediaSessionManager.OnActiveSessionsChangedListener { pick(); publish() }
                try {
                    m.addOnActiveSessionsChangedListener(l, component)
                    sessionsListener = l
                } catch (_: SecurityException) {
                    return@post
                }
            }
            pick()
            publish()
        }
    }

    private var componentName: ComponentName? = null

    private fun sessions(): List<MediaController> {
        val component = componentName ?: return emptyList()
        return try {
            manager?.getActiveSessions(component) ?: emptyList()
        } catch (_: SecurityException) {
            emptyList()
        }
    }

    /** Escolhe a sessão a mostrar: a que está a tocar, senão a primeira. */
    private fun pick() {
        val list = sessions()
        val best = list.firstOrNull { it.playbackState?.state == PlaybackState.STATE_PLAYING } ?: list.firstOrNull()
        if (best?.sessionToken == controller?.sessionToken) return
        controller?.unregisterCallback(callback)
        controller = best
        best?.registerCallback(callback, main)
    }

    private fun publish(force: Boolean = false) {
        val c = controller
        val md = c?.metadata
        val st = c?.playbackState
        val title = md?.getString(MediaMetadata.METADATA_KEY_TITLE)?.takeIf { it.isNotBlank() }
            ?: md?.getString(MediaMetadata.METADATA_KEY_DISPLAY_TITLE)?.takeIf { it.isNotBlank() }
        val now = SystemClock.elapsedRealtime()
        if (title == null) {
            // Troca de faixa: mantém a anterior por momentos.
            if (!force && track != null) {
                if (heldSince == 0L) heldSince = now
                if (now - heldSince < 3000) {
                    main.removeCallbacks(releaseHold)
                    main.postDelayed(releaseHold, 3100 - (now - heldSince))
                    return
                }
            }
            heldSince = 0
            if (track != null) { track = null; emit() }
            return
        }
        heldSince = 0
        main.removeCallbacks(releaseHold)
        md!!
        c!!
        val artist = md.getString(MediaMetadata.METADATA_KEY_ARTIST)
            ?: md.getString(MediaMetadata.METADATA_KEY_ALBUM_ARTIST)
            ?: md.getString(MediaMetadata.METADATA_KEY_DISPLAY_SUBTITLE) ?: ""
        val art = md.getBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART)
            ?: md.getBitmap(MediaMetadata.METADATA_KEY_ART)
            ?: md.getBitmap(MediaMetadata.METADATA_KEY_DISPLAY_ICON)
            ?: track?.takeIf { it.title == title }?.art
        track = Track(
            title = title,
            artist = artist,
            art = art,
            duration = md.getLong(MediaMetadata.METADATA_KEY_DURATION),
            position = st?.position ?: 0,
            positionAt = st?.lastPositionUpdateTime?.takeIf { it > 0 } ?: now,
            speed = st?.playbackSpeed?.takeIf { it > 0f } ?: 1f,
            playing = st?.state == PlaybackState.STATE_PLAYING || st?.state == PlaybackState.STATE_BUFFERING,
            pkg = c.packageName,
        )
        emit()
    }

    private fun emit() = listeners.toList().forEach { it() }

    fun playPause() {
        val c = controller ?: return
        if (c.playbackState?.state == PlaybackState.STATE_PLAYING) c.transportControls.pause() else c.transportControls.play()
    }

    fun next() { controller?.transportControls?.skipToNext() }
    fun previous() { controller?.transportControls?.skipToPrevious() }
    fun seekTo(ms: Long) { controller?.transportControls?.seekTo(ms) }

    /** Abre a app que está a tocar. */
    fun openApp(ctx: Context) {
        val c = controller ?: return
        val intent = c.sessionActivity
        try {
            if (intent != null) {
                intent.send()
                return
            }
        } catch (_: Exception) {
        }
        ctx.packageManager.getLaunchIntentForPackage(c.packageName)?.let {
            it.addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
            ctx.startActivity(it)
        }
    }
}
