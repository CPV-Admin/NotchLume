package app.notchlume.mini

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.util.Log
import android.webkit.MimeTypeMap
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.Base64
import java.util.UUID
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

private const val TAG = "NotchShare"
private const val TYPE = "_notchlume._tcp"
private const val PORT = 52719

data class Mac(val id: String, val name: String, val host: String, val port: Int)

/** O que o pop-up mostra. */
sealed class ShareState {
    object Searching : ShareState()
    data class Choose(val macs: List<Mac>) : ShareState()
    data class Waiting(val name: String) : ShareState()
    data class Incoming(val name: String, val summary: String, val code: String?) : ShareState()
    data class Progress(val title: String, val fraction: Float, val speed: String, val incoming: Boolean) : ShareState()
    data class Done(val text: String, val open: Uri?, val mime: String = "*/*") : ShareState()
    data class Failed(val text: String) : ShareState()
}

/** Dispositivos emparelhados e o último endereço de cada Mac. */
class Peers(ctx: Context) {
    private val prefs = ctx.getSharedPreferences("share", Context.MODE_PRIVATE)
    val myId: String = prefs.getString("id", null) ?: UUID.randomUUID().toString().also {
        prefs.edit().putString("id", it).apply()
    }

    private fun map(key: String) = JSONObject(prefs.getString(key, "{}") ?: "{}")

    fun secret(id: String): ByteArray? =
        map("peers").optJSONObject(id)?.let { Base64.getDecoder().decode(it.getString("secret")) }

    fun save(peer: ShareIdentity, secret: ByteArray) {
        val all = map("peers").put(
            peer.id, JSONObject().put("name", peer.name).put("secret", Base64.getEncoder().encodeToString(secret)),
        )
        prefs.edit().putString("peers", all.toString()).apply()
    }

    val names: List<String> get() = map("peers").let { m -> m.keys().asSequence().map { m.getJSONObject(it).getString("name") }.toList() }

    fun remember(mac: Mac) {
        val all = map("macs").put(mac.id, JSONObject().put("name", mac.name).put("host", mac.host).put("port", mac.port))
        prefs.edit().putString("macs", all.toString()).apply()
    }

    val macs: List<Mac>
        get() = map("macs").let { m ->
            m.keys().asSequence().map { val o = m.getJSONObject(it); Mac(it, o.getString("name"), o.getString("host"), o.getInt("port")) }.toList()
        }

    fun forget() = prefs.edit().remove("peers").remove("macs").apply()
}

/**
 * Serviço que fica à escuta na rede local: anuncia o telemóvel por Bonjour (NSD), recebe ficheiros do
 * Mac (com pop-up para aceitar) e envia-lhe os que partilhares.
 */
class ShareService : Service() {
    companion object {
        const val ACTION_SEND = "app.notchlume.mini.SEND"
        const val ACTION_ANSWER = "app.notchlume.mini.ANSWER"
        const val ACTION_CANCEL = "app.notchlume.mini.CANCEL"
        private const val ONGOING = 1
        private const val ALERT = 2

        var instance: ShareService? = null
            private set

        fun enabled(ctx: Context) = prefs(ctx).getBoolean("share_on", true)

        fun start(ctx: Context) {
            if (!enabled(ctx)) return
            try {
                ctx.startForegroundService(Intent(ctx, ShareService::class.java))
            } catch (e: Exception) {
                Log.w(TAG, "não arrancou: $e")
            }
        }

        /** Envia estes ficheiros ao Mac (a partir da folha de partilha ou da prateleira). */
        fun send(ctx: Context, uris: List<Uri>) {
            if (uris.isEmpty()) return
            val clip = ClipData.newRawUri("", uris[0])
            uris.drop(1).forEach { clip.addItem(ClipData.Item(it)) }
            try {
                ctx.startForegroundService(
                    Intent(ctx, ShareService::class.java).setAction(ACTION_SEND).apply {
                        clipData = clip
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    },
                )
            } catch (e: SecurityException) {
                Log.w(TAG, "sem acesso ao ficheiro: $e")
                android.widget.Toast.makeText(ctx, "Não tenho acesso a esse ficheiro", android.widget.Toast.LENGTH_LONG).show()
            }
        }
    }

    private val main = Handler(Looper.getMainLooper())
    private lateinit var peers: Peers
    private lateinit var popup: SharePopup
    private var server: ServerSocket? = null
    private var nsd: NsdManager? = null
    private var registration: NsdManager.RegistrationListener? = null

    @Volatile private var channel: ShareChannel? = null
    @Volatile private var busy = false
    @Volatile private var cancelled = false
    private val answers = LinkedBlockingQueue<String>()
    private var hideTask: Runnable? = null

    private val me get() = ShareIdentity(peers.myId, deviceName(), "android")

    private fun deviceName() =
        Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME) ?: Build.MODEL

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        peers = Peers(this)
        popup = SharePopup(this)
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel("share", "Partilha com o Mac", NotificationManager.IMPORTANCE_MIN))
        nm.createNotificationChannel(NotificationChannel("alert", "Pedidos do Mac", NotificationManager.IMPORTANCE_HIGH))
        val ongoing = Notification.Builder(this, "share")
            .setSmallIcon(R.drawable.ic_launcher)
            .setContentTitle("Partilha com o Mac ativa")
            .setContentIntent(PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE))
            .setOngoing(true)
            .build()
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(ONGOING, ongoing, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        } else {
            startForeground(ONGOING, ongoing)
        }
        listen()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_SEND -> intent.clipData?.let { clip -> send((0 until clip.itemCount).map { clip.getItemAt(it).uri }) }
            ACTION_ANSWER -> answer(intent.getStringExtra("answer") ?: "no")
            ACTION_CANCEL -> cancel()
        }
        return START_STICKY
    }

    override fun onDestroy() {
        instance = null
        cancel()
        registration?.let { try { nsd?.unregisterService(it) } catch (_: Exception) {} }
        try { server?.close() } catch (_: IOException) {}
        popup.dismiss()
        super.onDestroy()
    }

    // MARK: Servidor e anúncio

    private fun listen() {
        val socket = try { ServerSocket(PORT) } catch (_: IOException) { ServerSocket(0) }
        server = socket
        thread(name = "share-accept") {
            while (!socket.isClosed) {
                val client = try { socket.accept() } catch (_: IOException) { break }
                if (!ShareFiles.isLocal(client.inetAddress) || busy) {
                    client.close()
                    continue
                }
                busy = true
                thread(name = "share-receive") { receive(client) }
            }
        }
        val info = NsdServiceInfo().apply {
            serviceName = deviceName()
            serviceType = TYPE
            port = socket.localPort
            setAttribute("id", peers.myId)
            setAttribute("kind", "android")
        }
        nsd = getSystemService(NsdManager::class.java)
        registration = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(i: NsdServiceInfo) { Log.i(TAG, "anunciado na porta ${socket.localPort}") }
            override fun onRegistrationFailed(i: NsdServiceInfo, code: Int) { Log.w(TAG, "anúncio falhou $code") }
            override fun onServiceUnregistered(i: NsdServiceInfo) {}
            override fun onUnregistrationFailed(i: NsdServiceInfo, code: Int) {}
        }
        nsd?.registerService(info, NsdManager.PROTOCOL_DNS_SD, registration)
    }

    // MARK: Procurar Macs

    @Suppress("DEPRECATION")
    private fun discover(millis: Long): List<Mac> {
        val manager = nsd ?: return emptyList()
        val queue = LinkedBlockingQueue<NsdServiceInfo>()
        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(t: String) {}
            override fun onDiscoveryStopped(t: String) {}
            override fun onServiceFound(i: NsdServiceInfo) { queue.put(i) }
            override fun onServiceLost(i: NsdServiceInfo) {}
            override fun onStartDiscoveryFailed(t: String, code: Int) { Log.w(TAG, "procura falhou $code") }
            override fun onStopDiscoveryFailed(t: String, code: Int) {}
        }
        manager.discoverServices(TYPE, NsdManager.PROTOCOL_DNS_SD, listener)
        val found = mutableMapOf<String, Mac>()
        var end = System.currentTimeMillis() + millis
        try {
            while (!cancelled) {
                val left = end - System.currentTimeMillis()
                if (left <= 0) break
                val service = queue.poll(left, TimeUnit.MILLISECONDS) ?: break
                val resolved = LinkedBlockingQueue<Any>()
                manager.resolveService(service, object : NsdManager.ResolveListener {
                    override fun onServiceResolved(i: NsdServiceInfo) { resolved.put(i) }
                    override fun onResolveFailed(i: NsdServiceInfo, code: Int) { resolved.put(code) }
                })
                val info = resolved.poll(3, TimeUnit.SECONDS) as? NsdServiceInfo ?: continue
                val attrs = info.attributes
                if (attrs["kind"]?.let { String(it) } != "mac") continue
                val id = attrs["id"]?.let { String(it) } ?: continue
                val host = info.host?.hostAddress ?: continue
                found[id] = Mac(id, info.serviceName, host, info.port)
                // Depois do primeiro, só mais um instante pelos outros.
                end = minOf(end, System.currentTimeMillis() + 700)
            }
        } finally {
            try { manager.stopServiceDiscovery(listener) } catch (_: Exception) {}
        }
        return found.values.toList()
    }

    private fun connect(mac: Mac, timeout: Int): Socket? = try {
        Socket().apply { connect(InetSocketAddress(mac.host, mac.port), timeout) }
            .takeIf { ShareFiles.isLocal(it.inetAddress) }
    } catch (_: IOException) {
        null
    }

    // MARK: Enviar

    fun send(uris: List<Uri>) {
        if (busy) {
            android.widget.Toast.makeText(this, "Já há uma transferência a decorrer", android.widget.Toast.LENGTH_SHORT).show()
            return
        }
        busy = true
        thread(name = "share-send") {
            val temps = mutableListOf<File>()
            val locks = Locks()
            try {
                begin()
                show(ShareState.Searching)
                val sources = uris.map { source(it, temps) }
                // O último endereço primeiro: quase sempre é imediato.
                var socket: Socket? = null
                var mac: Mac? = null
                val known = peers.macs
                if (known.size == 1) {
                    socket = connect(known[0], 900)
                    if (socket != null) mac = known[0]
                }
                if (socket == null) {
                    val macs = discover(8000)
                    check(!cancelled)
                    if (macs.isEmpty()) throw ShareError("Mac não encontrado. Estão na mesma rede Wi‑Fi?")
                    mac = if (macs.size == 1) macs[0] else {
                        show(ShareState.Choose(macs))
                        val id = await(60)
                        macs.firstOrNull { it.id == id } ?: throw Cancelled()
                    }
                    socket = connect(mac, 5000) ?: throw ShareError("Não deu para ligar ao Mac")
                }
                locks.acquire()
                val ch = ShareChannel(socket)
                channel = ch
                ch.timeout(15_000)
                show(ShareState.Waiting(mac!!.name))
                val peer = ShareHandshake.client(ch, me) { peers.secret(it) }
                peers.remember(mac.copy(id = peer.identity.id))
                ch.sendMessage(ShareMessage("offer", sources.map { it.info }))
                show(ShareState.Waiting(peer.identity.name))
                ch.timeout(90_000)
                if (ch.receiveMessage().t != "accept") throw ShareError("Recusado no Mac")
                peers.save(peer.identity, peer.pairSecret)
                ch.timeout(30_000)
                val title = summary(sources.map { it.info })
                val progress = Meter(title, sources.sumOf { it.info.size }, incoming = false)
                ShareTransfer.send(ch, sources) { progress.update(it) }
                show(ShareState.Done("Enviado para ${peer.identity.name}", null), hideAfter = 4000)
            } catch (e: Exception) {
                fail(e)
            } finally {
                temps.forEach { it.delete() }
                locks.release()
                end()
            }
        }
    }

    /** Nome e tamanho exatos; se o fornecedor não disser o tamanho, copia primeiro para a cache. */
    private fun source(uri: Uri, temps: MutableList<File>): ShareTransfer.Source {
        var name = uri.lastPathSegment ?: "ficheiro"
        var size = -1L
        try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { c ->
                if (c.moveToFirst()) {
                    c.getString(0)?.let { name = it }
                    if (!c.isNull(1)) size = c.getLong(1)
                }
            }
        } catch (_: Exception) {
        }
        if (uri.scheme == "file") size = File(uri.path!!).length()
        val real = try {
            contentResolver.openAssetFileDescriptor(uri, "r")?.use { it.length } ?: -1L
        } catch (_: Exception) {
            -1L
        }
        if (real >= 0) size = real
        val mime = contentResolver.getType(uri) ?: "application/octet-stream"
        if (size < 0) {
            val copy = File.createTempFile("share", null, cacheDir)
            temps += copy
            contentResolver.openInputStream(uri)!!.use { input -> copy.outputStream().use { input.copyTo(it) } }
            return ShareTransfer.Source(ShareFileInfo(name, copy.length(), mime)) { copy.inputStream() }
        }
        return ShareTransfer.Source(ShareFileInfo(name, size, mime)) {
            contentResolver.openInputStream(uri) ?: throw IOException("sem acesso a $name")
        }
    }

    // MARK: Receber

    private fun receive(socket: Socket) {
        val saved = mutableListOf<Uri>()
        var done = false
        var offered = false
        val locks = Locks()
        val ch = ShareChannel(socket)
        try {
            begin()
            channel = ch
            ch.timeout(10_000)
            val peer = ShareHandshake.server(ch, me) { peers.secret(it) }
            // O Mac pode estar à espera que confirmes o código lá.
            ch.timeout(120_000)
            val offer = ch.receiveMessage()
            val files = offer.files
            if (offer.t != "offer" || files.isNullOrEmpty() || files.size > 500 || files.any { it.size < 0 }) {
                throw IOException("oferta inválida")
            }
            offered = true
            locks.acquire()
            val total = files.sumOf { it.size }
            val title = summary(files)
            show(ShareState.Incoming(peer.identity.name, "$title · ${Shelf.formatSize(total)}", null))
            if (await(60) != "yes") {
                ch.sendMessage(ShareMessage("decline"))
                show(null)
                return
            }
            peers.save(peer.identity, peer.pairSecret)
            val meter = Meter(title, total, incoming = true)
            meter.update(0)
            // O remetente pode demorar a confirmar o código: dá-lhe tempo até ao primeiro bocado.
            ch.timeout(130_000)
            var first = true
            val progress = { done: Long ->
                if (first) { first = false; ch.timeout(30_000) }
                meter.update(done)
            }
            ch.sendMessage(ShareMessage("accept"))
            var mime = "*/*"
            ShareTransfer.receive(
                ch, files,
                sink = { file ->
                    val name = ShareFiles.safeName(file.name)
                    mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase())
                        ?: "application/octet-stream"
                    val values = ContentValues().apply {
                        put(MediaStore.Downloads.DISPLAY_NAME, name)
                        put(MediaStore.Downloads.MIME_TYPE, mime)
                        put(MediaStore.Downloads.IS_PENDING, 1)
                    }
                    val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                        ?: throw IOException("não deu para criar $name")
                    saved += uri
                    contentResolver.openOutputStream(uri) ?: throw IOException("não deu para escrever $name")
                },
                progress = { progress(it) },
                commit = {
                    saved.forEach { contentResolver.update(it, ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }, null, null) }
                    done = true
                },
            )
            val text = if (files.size == 1) "$title está nas Transferências" else "${files.size} ficheiros nas Transferências"
            show(ShareState.Done(text, saved.singleOrNull(), mime), hideAfter = 10_000)
        } catch (e: Exception) {
            if (offered) fail(e) else Log.w(TAG, "ligação falhou: $e")
        } finally {
            if (!done) saved.forEach { contentResolver.delete(it, null, null) }
            locks.release()
            end()
        }
    }

    // MARK: Pop-up

    private fun begin() {
        cancelled = false
        answers.clear()
    }

    private fun end() {
        channel?.close()
        channel = null
        busy = false
    }

    private fun await(seconds: Long): String = answers.poll(seconds, TimeUnit.SECONDS) ?: "no"

    /** Resposta dos botões do pop-up ou da notificação ("yes", "no" ou o id do Mac). */
    fun answer(value: String) {
        answers.offer(value)
    }

    fun cancel() {
        cancelled = true
        answers.offer("no")
        channel?.close()
        show(null)
    }

    fun show(state: ShareState?, hideAfter: Long = 0) {
        main.post {
            if (cancelled && state != null) return@post
            hideTask?.let { main.removeCallbacks(it) }
            popup.show(state)
            notify(state)
            if (hideAfter > 0) {
                hideTask = Runnable { show(null) }.also { main.postDelayed(it, hideAfter) }
            }
        }
    }

    /** Notificação para quando o pop-up não pode aparecer (ecrã bloqueado ou sem autorização). */
    @SuppressLint("MissingPermission")
    private fun notify(state: ShareState?) {
        val nm = getSystemService(NotificationManager::class.java)
        val locked = getSystemService(android.app.KeyguardManager::class.java).isKeyguardLocked
        if (state == null || (popup.visible && !locked)) {
            nm.cancel(ALERT)
            return
        }
        fun action(label: String, action: String, value: String?, code: Int): Notification.Action {
            val intent = Intent(this, ShareService::class.java).setAction(action).putExtra("answer", value)
            val pending = PendingIntent.getForegroundService(this, code, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            return Notification.Action.Builder(null, label, pending).build()
        }
        val b = Notification.Builder(this, if (state is ShareState.Progress) "share" else "alert")
            .setSmallIcon(R.drawable.ic_launcher)
            .setOnlyAlertOnce(true)
        when (state) {
            ShareState.Searching -> b.setContentTitle("A procurar o Mac…")
            is ShareState.Waiting -> b.setContentTitle("À espera de ${state.name}…")
            is ShareState.Choose -> {
                b.setContentTitle("Enviar para…")
                state.macs.take(3).forEachIndexed { i, m -> b.addAction(action(m.name, ACTION_ANSWER, m.id, 10 + i)) }
            }
            is ShareState.Incoming -> b.setContentTitle("${state.name} quer enviar")
                .setContentText(listOfNotNull(state.summary, state.code?.let { "código $it" }).joinToString(" · "))
                .addAction(action("Aceitar", ACTION_ANSWER, "yes", 3)).addAction(action("Recusar", ACTION_ANSWER, "no", 4))
            is ShareState.Progress -> b.setContentTitle(state.title).setContentText(state.speed)
                .setProgress(100, (state.fraction * 100).toInt(), false).setOngoing(true)
                .addAction(action("Cancelar", ACTION_CANCEL, null, 2))
            is ShareState.Done -> {
                b.setContentTitle(state.text).setAutoCancel(true)
                state.open?.let {
                    b.setContentIntent(PendingIntent.getActivity(this, 5, SharePopup.viewIntent(it, state.mime), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
                }
            }
            is ShareState.Failed -> b.setContentTitle(state.text).setAutoCancel(true)
        }
        nm.notify(ALERT, b.build())
    }

    private fun fail(e: Exception) {
        Log.w(TAG, "falhou: $e")
        if (cancelled || e is Cancelled) {
            show(null)
            return
        }
        show(ShareState.Failed(if (e is ShareError) e.message!! else "A transferência falhou"), hideAfter = 7000)
    }

    private fun summary(files: List<ShareFileInfo>) =
        if (files.size == 1) ShareFiles.safeName(files[0].name) else "${files.size} ficheiros"

    private class ShareError(message: String) : Exception(message)
    private class Cancelled : Exception()

    /** Progresso e velocidade, sem redesenhar mais de 8 vezes por segundo. */
    private inner class Meter(val title: String, val total: Long, val incoming: Boolean) {
        private var last = 0L
        private var markTime = System.currentTimeMillis()
        private var markBytes = 0L
        private var speed = ""

        fun update(done: Long) {
            val now = System.currentTimeMillis()
            if (now - last < 125 && done != total) return
            last = now
            if (now - markTime >= 600) {
                speed = Shelf.formatSize((done - markBytes) * 1000 / (now - markTime)) + "/s"
                markTime = now
                markBytes = done
            }
            show(ShareState.Progress(title, if (total > 0) done.toFloat() / total else 1f, speed, incoming))
        }
    }

    /** Sem isto o Wi‑Fi abranda com o ecrã desligado. */
    private inner class Locks {
        @Suppress("DEPRECATION")
        private val wifi = getSystemService(WifiManager::class.java)
            .createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "notchlume:share")
        private val wake = getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "notchlume:share")

        fun acquire() {
            wifi.acquire()
            wake.acquire(30 * 60 * 1000L)
        }

        fun release() {
            if (wifi.isHeld) wifi.release()
            if (wake.isHeld) wake.release()
        }
    }
}

/** Volta a ligar o serviço depois de reiniciar o telemóvel ou de atualizar a app. */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = ShareService.start(context)
}
