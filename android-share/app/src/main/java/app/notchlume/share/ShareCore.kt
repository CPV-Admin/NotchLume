package app.notchlume.share

import org.json.JSONArray
import org.json.JSONObject
import java.io.DataInputStream
import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.Socket
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.spec.ECGenParameterSpec
import java.security.spec.X509EncodedKeySpec
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * Protocolo de partilha, igual ao do Mac (Sources/NotchLumeShare). Sem nada de Android, para se testar.
 * ECDH P-256 efémero + segredo de emparelhamento → HKDF-SHA256 → AES-256-GCM.
 */
object ShareCrypto {
    fun sha256(vararg parts: ByteArray): ByteArray =
        MessageDigest.getInstance("SHA-256").run { parts.forEach { update(it) }; digest() }

    private fun hmac(key: ByteArray, data: ByteArray): ByteArray =
        Mac.getInstance("HmacSHA256").run { init(SecretKeySpec(key, "HmacSHA256")); doFinal(data) }

    /** RFC 5869. */
    fun hkdf(ikm: ByteArray, salt: ByteArray, info: String, length: Int): ByteArray {
        val prk = hmac(salt, ikm)
        var t = ByteArray(0)
        var out = ByteArray(0)
        var i = 1
        while (out.size < length) {
            t = hmac(prk, t + info.toByteArray() + byteArrayOf(i.toByte()))
            out += t
            i++
        }
        return out.copyOf(length)
    }

    class Session(val clientKey: ByteArray, val serverKey: ByteArray, val code: String, val pairSecret: ByteArray)

    fun session(ecdh: ByteArray, clientNonce: ByteArray, serverNonce: ByteArray, stored: ByteArray?): Session {
        val salt = clientNonce + serverNonce
        val keys = hkdf(ecdh + (stored ?: ByteArray(0)), salt, "nlshare keys", 64)
        var number = 0L
        for (b in hkdf(ecdh, salt, "nlshare code", 4)) number = (number shl 8) or (b.toLong() and 0xff)
        return Session(
            keys.copyOfRange(0, 32), keys.copyOfRange(32, 64), "%06d".format(number % 1_000_000),
            hkdf(ecdh, salt, "nlshare pair", 32),
        )
    }

    private fun cipher(mode: Int, key: ByteArray, counter: Long): Cipher {
        val nonce = ByteArray(12)
        for (i in 0 until 8) nonce[11 - i] = (counter ushr (8 * i)).toByte()
        return Cipher.getInstance("AES/GCM/NoPadding").apply {
            init(mode, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        }
    }

    fun seal(plain: ByteArray, key: ByteArray, counter: Long, offset: Int = 0, length: Int = plain.size): ByteArray =
        cipher(Cipher.ENCRYPT_MODE, key, counter).doFinal(plain, offset, length)

    fun open(sealed: ByteArray, key: ByteArray, counter: Long): ByteArray =
        cipher(Cipher.DECRYPT_MODE, key, counter).doFinal(sealed)

    fun random(count: Int) = ByteArray(count).also { SecureRandom().nextBytes(it) }

    fun keyPair(): KeyPair = KeyPairGenerator.getInstance("EC")
        .apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()

    fun ecdh(mine: KeyPair, theirsDer: ByteArray): ByteArray = KeyAgreement.getInstance("ECDH").run {
        init(mine.private)
        doPhase(KeyFactory.getInstance("EC").generatePublic(X509EncodedKeySpec(theirsDer)), true)
        generateSecret()
    }
}

data class ShareFileInfo(val name: String, val size: Long, val mime: String = "application/octet-stream")
data class ShareIdentity(val id: String, val name: String, val kind: String)
class SharePeer(val identity: ShareIdentity, val needsPairing: Boolean, val code: String, val pairSecret: ByteArray)
class ShareMessage(val t: String, val files: List<ShareFileInfo>? = null)

object ShareFiles {
    /** Nunca confiar no nome que vem de fora. */
    fun safeName(raw: String): String {
        var clean = (raw.split('/', '\\', ':').lastOrNull { it.isNotEmpty() } ?: "")
            .filter { !it.isISOControl() }.trim().trimStart('.')
        if (clean.isEmpty()) return "ficheiro"
        val ext = clean.substringAfterLast('.', "")
        var base = if (ext.isEmpty()) clean else clean.dropLast(ext.length + 1)
        while (clean.toByteArray().size > 200 && base.isNotEmpty()) {
            base = base.dropLast(1)
            clean = if (ext.isEmpty()) base else "$base.$ext"
        }
        return clean
    }

    fun isLocal(a: InetAddress): Boolean =
        a.isLoopbackAddress || a.isLinkLocalAddress || a.isSiteLocalAddress || (a.address.size == 16 && (a.address[0].toInt() and 0xfe) == 0xfc)
}

/** Frames [4 bytes comprimento][dados]; depois do aperto de mão vão cifrados. */
class ShareChannel(private val socket: Socket) {
    companion object {
        const val CHUNK = 1 shl 19
        private const val MAX = CHUNK + 1024
    }

    private val input = DataInputStream(socket.getInputStream().buffered(1 shl 16))
    private val output: OutputStream = socket.getOutputStream()
    private var sendKey: ByteArray? = null
    private var receiveKey: ByteArray? = null
    private var sent = 0L
    private var received = 0L

    fun secure(send: ByteArray, receive: ByteArray) {
        sendKey = send; receiveKey = receive; sent = 0; received = 0
    }

    /** Tempo máximo de espera por dados (0 = sem limite). */
    fun timeout(ms: Int) { socket.soTimeout = ms }

    fun close() = try { socket.close() } catch (_: IOException) {}

    @Synchronized
    fun send(payload: ByteArray, length: Int = payload.size) {
        val body = sendKey?.let { ShareCrypto.seal(payload, it, sent++, 0, length) } ?: payload.copyOf(length)
        val head = byteArrayOf((body.size ushr 24).toByte(), (body.size ushr 16).toByte(), (body.size ushr 8).toByte(), body.size.toByte())
        output.write(head)
        output.write(body)
        output.flush()
    }

    fun receive(): ByteArray {
        val length = input.readInt()
        if (length <= 0 || length > MAX) throw IOException("tamanho $length")
        val body = ByteArray(length)
        input.readFully(body)
        val key = receiveKey ?: return body
        return ShareCrypto.open(body, key, received++)
    }

    fun sendMessage(m: ShareMessage) {
        val json = JSONObject().put("t", m.t)
        m.files?.let { list ->
            json.put("files", JSONArray().apply {
                list.forEach { put(JSONObject().put("name", it.name).put("size", it.size).put("mime", it.mime)) }
            })
        }
        send(byteArrayOf(1) + json.toString().toByteArray())
    }

    fun receiveMessage(): ShareMessage = parse(receive())

    fun parse(data: ByteArray): ShareMessage {
        if (data.isEmpty() || data[0] != 1.toByte()) throw IOException("esperava uma mensagem")
        val json = JSONObject(String(data, 1, data.size - 1))
        val files = json.optJSONArray("files")?.let { arr ->
            (0 until arr.length()).map {
                val o = arr.getJSONObject(it)
                ShareFileInfo(o.getString("name"), o.getLong("size"), o.optString("mime", "application/octet-stream"))
            }
        }
        return ShareMessage(json.getString("t"), files)
    }
}

object ShareHandshake {
    private fun enc(b: ByteArray) = Base64.getEncoder().encodeToString(b)
    private fun dec(s: String) = Base64.getDecoder().decode(s)
    private fun ShareChannel.write(o: JSONObject) = send(o.toString().toByteArray())
    private fun ShareChannel.read() = JSONObject(String(receive()))

    fun client(ch: ShareChannel, me: ShareIdentity, secret: (String) -> ByteArray?): SharePeer {
        val key = ShareCrypto.keyPair()
        val pk = key.public.encoded
        val nonce = ShareCrypto.random(16)
        ch.write(
            JSONObject().put("v", 1).put("id", me.id).put("name", me.name).put("kind", me.kind)
                .put("commit", enc(ShareCrypto.sha256(pk, nonce))),
        )
        val server = ch.read()
        val id = server.getString("id")
        val serverNonce = dec(server.getString("nonce"))
        val stored = secret(id)
        val both = stored != null && server.optBoolean("paired")
        ch.write(JSONObject().put("pk", enc(pk)).put("nonce", enc(nonce)).put("paired", both))
        val s = ShareCrypto.session(ShareCrypto.ecdh(key, dec(server.getString("pk"))), nonce, serverNonce, if (both) stored else null)
        ch.secure(s.clientKey, s.serverKey)
        return SharePeer(
            ShareIdentity(id, server.optString("name", "Mac"), server.optString("kind")),
            !both, s.code, if (both) stored!! else s.pairSecret,
        )
    }

    fun server(ch: ShareChannel, me: ShareIdentity, secret: (String) -> ByteArray?): SharePeer {
        val hello = ch.read()
        if (hello.optInt("v") != 1) throw IOException("versão")
        val id = hello.getString("id")
        val commit = dec(hello.getString("commit"))
        val stored = secret(id)
        val key = ShareCrypto.keyPair()
        val nonce = ShareCrypto.random(16)
        ch.write(
            JSONObject().put("v", 1).put("id", me.id).put("name", me.name).put("kind", me.kind)
                .put("pk", enc(key.public.encoded)).put("nonce", enc(nonce)).put("paired", stored != null),
        )
        val reveal = ch.read()
        val theirs = dec(reveal.getString("pk"))
        val theirNonce = dec(reveal.getString("nonce"))
        if (!ShareCrypto.sha256(theirs, theirNonce).contentEquals(commit)) throw IOException("compromisso")
        val both = reveal.optBoolean("paired") && stored != null
        val s = ShareCrypto.session(ShareCrypto.ecdh(key, theirs), theirNonce, nonce, if (both) stored else null)
        ch.secure(s.serverKey, s.clientKey)
        return SharePeer(
            ShareIdentity(id, hello.optString("name", "Mac"), hello.optString("kind")),
            !both, s.code, if (both) stored!! else s.pairSecret,
        )
    }
}

object ShareTransfer {
    class Source(val info: ShareFileInfo, val open: () -> InputStream)

    /** Envia (depois do "accept"), aos bocados. */
    fun send(ch: ShareChannel, sources: List<Source>, progress: (Long) -> Unit) {
        val buffer = ByteArray(ShareChannel.CHUNK + 1)
        var total = 0L
        for (source in sources) {
            var left = source.info.size
            source.open().use { input ->
                while (left > 0) {
                    var filled = 0
                    val want = minOf(left, ShareChannel.CHUNK.toLong()).toInt()
                    while (filled < want) {
                        val n = input.read(buffer, 1 + filled, want - filled)
                        if (n < 0) throw EOFException("o ficheiro mudou de tamanho")
                        filled += n
                    }
                    buffer[0] = 2
                    ch.send(buffer, filled + 1)
                    left -= filled
                    total += filled
                    progress(total)
                }
            }
        }
        ch.sendMessage(ShareMessage("done"))
        if (ch.receiveMessage().t != "ok") throw IOException("sem confirmação")
    }

    /** Recebe: `sink` dá a saída de cada ficheiro. No fim responde "ok" só depois de `commit`. */
    fun receive(ch: ShareChannel, files: List<ShareFileInfo>, sink: (ShareFileInfo) -> OutputStream,
                progress: (Long) -> Unit, commit: () -> Unit) {
        var total = 0L
        var pending = ByteArray(0)
        var offset = 0
        for (file in files) {
            var left = file.size
            sink(file).use { out ->
                while (left > 0) {
                    if (offset >= pending.size) {
                        pending = ch.receive()
                        if (pending.isEmpty() || pending[0] != 2.toByte()) throw IOException("cancelado")
                        offset = 1
                    }
                    val take = minOf((pending.size - offset).toLong(), left).toInt()
                    out.write(pending, offset, take)
                    offset += take
                    left -= take
                    total += take
                    progress(total)
                }
            }
        }
        if (offset < pending.size || ch.receiveMessage().t != "done") throw IOException("dados a mais")
        commit()
        ch.sendMessage(ShareMessage("ok"))
    }
}
