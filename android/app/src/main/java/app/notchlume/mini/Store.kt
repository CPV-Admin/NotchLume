package app.notchlume.mini

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import org.json.JSONArray
import org.json.JSONObject

/** Notas rápidas, guardadas no telemóvel. */
object Notes {
    private const val KEY = "notes"
    fun load(ctx: Context): String = prefs(ctx).getString(KEY, "") ?: ""
    fun save(ctx: Context, text: String) = prefs(ctx).edit().putString(KEY, text).apply()
}

/** Prateleira de ficheiros para partilhar (por Quick Share). */
object Shelf {
    data class Item(val uri: Uri, val name: String, val size: Long, val mime: String)

    private const val KEY = "shelf"
    private val listeners = mutableListOf<() -> Unit>()

    fun addListener(l: () -> Unit) { listeners += l }
    fun removeListener(l: () -> Unit) { listeners -= l }
    private fun changed() = listeners.toList().forEach { it() }

    fun items(ctx: Context): List<Item> {
        val raw = prefs(ctx).getString(KEY, "[]") ?: "[]"
        val arr = JSONArray(raw)
        return (0 until arr.length()).map { i ->
            val o = arr.getJSONObject(i)
            Item(Uri.parse(o.getString("uri")), o.optString("name"), o.optLong("size"), o.optString("mime", "*/*"))
        }
    }

    private fun write(ctx: Context, list: List<Item>) {
        val arr = JSONArray()
        list.forEach {
            arr.put(JSONObject().put("uri", it.uri.toString()).put("name", it.name).put("size", it.size).put("mime", it.mime))
        }
        prefs(ctx).edit().putString(KEY, arr.toString()).apply()
        changed()
    }

    fun add(ctx: Context, uris: List<Uri>) {
        val current = items(ctx).toMutableList()
        for (uri in uris) {
            if (current.any { it.uri == uri }) continue
            try {
                ctx.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            } catch (_: SecurityException) {
            }
            var name = uri.lastPathSegment ?: "ficheiro"
            var size = 0L
            ctx.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { c ->
                if (c.moveToFirst()) {
                    c.getString(0)?.let { name = it }
                    if (!c.isNull(1)) size = c.getLong(1)
                }
            }
            val mime = ctx.contentResolver.getType(uri) ?: "*/*"
            current += Item(uri, name, size, mime)
        }
        write(ctx, current)
    }

    fun remove(ctx: Context, item: Item) {
        try {
            ctx.contentResolver.releasePersistableUriPermission(item.uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        } catch (_: SecurityException) {
        }
        write(ctx, items(ctx).filter { it.uri != item.uri })
    }

    fun clear(ctx: Context) {
        items(ctx).forEach {
            try {
                ctx.contentResolver.releasePersistableUriPermission(it.uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            } catch (_: SecurityException) {
            }
        }
        write(ctx, emptyList())
    }

    fun formatSize(bytes: Long): String = when {
        bytes <= 0 -> ""
        bytes >= 1_000_000_000 -> String.format("%.2f GB", bytes / 1e9).replace('.', ',')
        bytes >= 1_000_000 -> String.format("%.1f MB", bytes / 1e6).replace('.', ',')
        else -> String.format("%.0f KB", bytes / 1e3)
    }
}

fun prefs(ctx: Context) = ctx.getSharedPreferences("notchlume", Context.MODE_PRIVATE)
