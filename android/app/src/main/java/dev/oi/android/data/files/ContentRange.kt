package dev.oi.android.data.files

/** A parsed HTTP `Content-Range` header. */
data class ContentRange(
    val start: Long?,
    val end: Long?,
    val total: Long?,
) {
    companion object {
        /**
         * Parses `bytes start-end/total`, `bytes star/total` and `bytes start-end/star`.
         * Returns null for any other shape so callers treat the size as unknown.
         */
        fun parse(raw: String?): ContentRange? {
            val text = raw?.trim().orEmpty()
            if (!text.startsWith("bytes ", ignoreCase = true)) return null
            val spec = text.substring(6).trim()
            val slash = spec.indexOf('/')
            if (slash < 0) return null
            val range = spec.substring(0, slash).trim()
            val totalText = spec.substring(slash + 1).trim()
            val total = if (totalText == "*") null else totalText.toLongOrNull() ?: return null
            if (range == "*") return ContentRange(null, null, total)
            val dash = range.indexOf('-')
            if (dash < 0) return null
            val start = range.substring(0, dash).trim().toLongOrNull() ?: return null
            val end = range.substring(dash + 1).trim().toLongOrNull() ?: return null
            if (start < 0 || end < start) return null
            if (total != null && end >= total && total > 0) return null
            return ContentRange(start, end, total)
        }
    }
}

/** A human size for progress and the file summary. */
fun formatBytes(bytes: Long): String {
    if (bytes < 0) return "unknown size"
    if (bytes < 1024) return "$bytes B"
    val units = listOf("KB", "MB", "GB", "TB")
    var value = bytes.toDouble() / 1024.0
    var unit = 0
    while (value >= 1024.0 && unit < units.lastIndex) {
        value /= 1024.0
        unit++
    }
    val text = if (value >= 10 || value == value.toLong().toDouble()) "%.0f".format(value) else "%.1f".format(value)
    return "$text ${units[unit]}"
}
