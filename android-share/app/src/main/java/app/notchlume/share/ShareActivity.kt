package app.notchlume.share

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.widget.Toast

/** "Enviar para o Mac" na folha de partilha do Android: entrega os ficheiros ao serviço e sai. */
class ShareActivity : Activity() {
    @Suppress("DEPRECATION")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val uris: List<Uri> = when (intent.action) {
            Intent.ACTION_SEND_MULTIPLE -> intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
            else -> listOfNotNull(intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM))
        }.filter { it.scheme == "content" }
        // Partilhar texto ou um endereço: não há ficheiro para mandar.
        if (uris.isEmpty()) Toast.makeText(this, "Só dá para enviar ficheiros", Toast.LENGTH_SHORT).show()
        else ShareService.send(this, uris)
        finish()
    }
}
