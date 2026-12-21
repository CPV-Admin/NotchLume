package app.notchlume.share

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.net.ServerSocket
import java.net.Socket
import kotlin.concurrent.thread

class ShareCoreTest {
    private fun ByteArray.hex() = joinToString("") { "%02x".format(it) }

    /** Os mesmos valores que o teste Swift imprime. */
    @Test
    fun vectors() {
        val s = ShareCrypto.session(ByteArray(32) { 0x11 }, ByteArray(16) { 0x22 }, ByteArray(16) { 0x33 }, null)
        assertEquals("032411", s.code)
        assertEquals("f32160a91c0b61c2d01fc7e8c1dc796e9371661e5caa59de52289934333abd49", s.clientKey.hex())
        assertEquals("27b287054b7ec20b1095a80531b6e7e7595f9e925c5c25fa6386bc2acfea4d70", s.serverKey.hex())
        assertEquals("bda16ad266337c74927dc51d965b84effbbab6a812b1eb6092ab18ccd28b668f", s.pairSecret.hex())
        assertEquals("6eaac5de6167f013b18bd767a2548ce717160f", ShareCrypto.seal("ola".toByteArray(), s.clientKey, 5).hex())
    }

    @Test
    fun loopback() {
        val data = ShareCrypto.random(1_500_000)
        val server = ServerSocket(0)
        val out = ByteArrayOutputStream()
        val t = thread {
            val ch = ShareChannel(server.accept())
            ShareHandshake.server(ch, ShareIdentity("b", "B", "android")) { null }
            val offer = ch.receiveMessage()
            ch.sendMessage(ShareMessage("accept"))
            ShareTransfer.receive(ch, offer.files!!, { out }, {}, {})
        }
        val ch = ShareChannel(Socket("127.0.0.1", server.localPort))
        ShareHandshake.client(ch, ShareIdentity("a", "A", "android")) { null }
        val info = ShareFileInfo("x", data.size.toLong())
        ch.sendMessage(ShareMessage("offer", listOf(info)))
        assertEquals("accept", ch.receiveMessage().t)
        ShareTransfer.send(ch, listOf(ShareTransfer.Source(info) { data.inputStream() })) {}
        t.join()
        assertArrayEquals(data, out.toByteArray())
    }

    @Test
    fun names() {
        assertEquals("passwd", ShareFiles.safeName("../../etc/passwd"))
        assertEquals("ficheiro", ShareFiles.safeName(".."))
    }
}
