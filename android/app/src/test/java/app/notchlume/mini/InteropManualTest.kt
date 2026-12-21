package app.notchlume.mini

import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import java.net.Socket

/** Cliente Kotlin contra a NotchLume a correr no Mac: NL_INTEROP=/caminho/do/ficheiro (só manual). */
class InteropManualTest {
    @Test
    fun sendToRunningMac() {
        val path = System.getenv("NL_INTEROP")
        assumeTrue(path != null)
        val file = File(path!!)
        val secretFile = File(System.getenv("NL_SECRET") ?: "/tmp/nl-secret")
        val ch = ShareChannel(Socket("127.0.0.1", 52718))
        ch.timeout(120_000)
        val stored = if (secretFile.exists()) secretFile.readBytes() else null
        val peer = ShareHandshake.client(ch, ShareIdentity("interop-test", "Teste Kotlin", "android")) { stored }
        println("INTEROP needsPairing=${peer.needsPairing} code=${peer.code}")
        val info = ShareFileInfo(file.name, file.length())
        ch.sendMessage(ShareMessage("offer", listOf(info)))
        val answer = ch.receiveMessage().t
        println("INTEROP answer=$answer")
        check(answer == "accept")
        secretFile.writeBytes(peer.pairSecret)
        val t0 = System.nanoTime()
        ShareTransfer.send(ch, listOf(ShareTransfer.Source(info) { file.inputStream() })) {}
        println("INTEROP done %.1f MB/s".format(file.length() / 1e6 / ((System.nanoTime() - t0) / 1e9)))
    }
}
