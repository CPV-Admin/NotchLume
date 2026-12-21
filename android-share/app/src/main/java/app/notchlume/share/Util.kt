package app.notchlume.share

import android.content.Context

fun prefs(ctx: Context) = ctx.getSharedPreferences("notchlume_share", Context.MODE_PRIVATE)

fun formatSize(bytes: Long): String = when {
    bytes <= 0 -> ""
    bytes >= 1_000_000_000 -> String.format("%.2f GB", bytes / 1e9).replace('.', ',')
    bytes >= 1_000_000 -> String.format("%.1f MB", bytes / 1e6).replace('.', ',')
    else -> String.format("%.0f KB", bytes / 1e3)
}
