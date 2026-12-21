package app.notchlume.mini

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle

/** Abre o seletor de ficheiros padrão e junta os escolhidos à prateleira. */
class PickerActivity : Activity() {
    private val request = 41

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState != null) return
        val pick = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        }
        startActivityForResult(pick, request)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == request && resultCode == RESULT_OK && data != null) {
            val uris = mutableListOf<Uri>()
            data.clipData?.let { clip -> for (i in 0 until clip.itemCount) uris += clip.getItemAt(i).uri }
            data.data?.let { if (it !in uris) uris += it }
            if (uris.isNotEmpty()) Shelf.add(this, uris)
        }
        finish()
        // Volta a abrir a ilha no separador Partilhar.
        IslandService.instance?.expand(Tab.SHARE)
    }
}
