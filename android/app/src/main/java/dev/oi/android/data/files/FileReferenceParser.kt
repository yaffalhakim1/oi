package dev.oi.android.data.files

/**
 * Recognizes file paths in markdown and user text.
 *
 * The rules are deliberately strict. An agent writes routes, flags and member
 * access as inline code just as often as it writes real paths, so inline code
 * only counts when the last part has a recognizable file name. Markdown links
 * are local only when they carry no web scheme, fragment or query.
 */
object FileReferenceParser {

    private val schemePrefix = Regex("^[A-Za-z][A-Za-z0-9+.-]*:(?!\\d+(?::\\d+)?$)")
    private val urlSchemePrefix = Regex("^[A-Za-z][A-Za-z0-9+.-]*://")
    private val windowsDriveInFileUrl = Regex("^/[A-Za-z]:/")
    private val lineAnchor = Regex("#L\\d+(?:-L?\\d+)?$", RegexOption.IGNORE_CASE)
    private val colonLocation = Regex(":(\\d+)(?::\\d+)?$")
    private val anchorLocation = Regex("#L(\\d+)(?:-L?\\d+)?$", RegexOption.IGNORE_CASE)
    private val codeBreakers = Regex("[\\s()\\[\\]{}*+=<>|&^\"';,$`]")
    private val memberAccessSuffixes = setOf("json", "map", "log", "lock", "env")

    /**
     * Inline code that reads as a file path.
     *
     * The last component needs a recognized extension or file name, so API
     * routes (`/v1/fs/read`), flags (`--port`) and identifiers stay plain code.
     */
    fun fromInlineCode(code: String): FileReference? {
        val text = code.trim { it == ' ' || it == '\t' }
        if (text.length !in 2..512) return null
        if (urlSchemePrefix.containsMatchIn(text)) return null
        if (codeBreakers.containsMatchIn(text)) return null
        if (text.startsWith("-") || text.startsWith("@")) return null
        val reference = withLocation(text) ?: return null
        if (!FileTypes.isViewableName(reference.name)) return null
        val name = reference.name
        if (!reference.path.contains("/") && name.lowercase() !in FileTypes.knownFileNames &&
            name.firstOrNull()?.isUpperCase() == true &&
            FileTypes.extensionOf(name) in memberAccessSuffixes
        ) return null
        return reference
    }

    /**
     * A Markdown link's destination when it names a local file: a relative or
     * absolute path, `~/...`, or a `file://` URL. Web schemes, fragments and
     * queries are not files.
     */
    fun fromLink(destination: String): FileReference? {
        var value = destination.trim().replace('\\', '/')
        if (value.isEmpty() || value.startsWith("#") || value.startsWith("?") || value.startsWith("//")) return null
        if (value.lowercase().startsWith("file:")) {
            val parsed = parseFileUrl(value) ?: return null
            if (!parsed.first.isNullOrEmpty() && parsed.first != "localhost") return null
            value = parsed.second
            // `file:///C:/Users/kit/a.pdf` names a Windows path.
            if (windowsDriveInFileUrl.containsMatchIn(value)) value = value.drop(1)
        } else if (!FilePaths.isWindowsAbsolute(value) && schemePrefix.containsMatchIn(value)) {
            return null
        } else {
            val anchor = lineAnchor.find(value)?.value ?: ""
            value = value.substringBefore('#').substringBefore('?')
            value = (percentDecode(value) ?: value) + anchor
        }
        if (value.isEmpty() || value.any { it.isISOControl() }) return null
        val reference = withLocation(value) ?: return null
        // A relative web link such as `docs/guide` is not a file; only a
        // recognizable file name becomes a viewer link.
        if (!FileTypes.isViewableName(reference.name)) return null
        return reference
    }

    /**
     * Splits a trailing `:line`, `:line:col` or `#L42` off a raw path and
     * builds a reference from the rest. Null when nothing is left.
     */
    fun withLocation(raw: String): FileReference? {
        var path = raw
        var line: Int? = null
        val colon = colonLocation.find(path)
        if (colon != null) {
            line = colon.groupValues[1].toIntOrNull()
            path = path.substring(0, colon.range.first)
        } else {
            val anchor = anchorLocation.find(path)
            if (anchor != null) {
                line = anchor.groupValues[1].toIntOrNull()
                path = path.substring(0, anchor.range.first)
            }
        }
        if (path.isEmpty() || path == "/" || path == "~" || path == "." || path == "..") return null
        return FileReference(path = path, line = line)
    }

    /**
     * Files mentioned as `@path` in a prompt.
     *
     * Used for older stored messages that carry no file metadata. The same
     * start-of-word rule as the composer: `someone@example.com` is not a mention.
     */
    fun mentions(text: String): List<FileReference> {
        val out = LinkedHashMap<String, FileReference>()
        var i = 0
        while (i < text.length) {
            val at = text.indexOf('@', i)
            if (at < 0) break
            i = at + 1
            val prev = if (at > 0) text[at - 1] else ' '
            if (!(prev.isWhitespace() || prev == '(' || prev == '[' || prev == '"' || prev == '\'')) continue
            if (at + 1 >= text.length) continue
            val raw: String
            if (text[at + 1] == '"') {
                val end = text.indexOf('"', at + 2)
                if (end < 0) continue
                raw = text.substring(at + 2, end)
                i = end + 1
            } else {
                var end = at + 1
                while (end < text.length && !text[end].isWhitespace()) end++
                raw = text.substring(at + 1, end)
                i = end
            }
            val cleaned = raw.trimEnd('.', ',', ';', '!', '?', ')', ']', '}', '\'', '"')
            if (cleaned.isEmpty()) continue
            val reference = withLocation(cleaned) ?: continue
            if (!FileTypes.isViewableName(reference.name)) continue
            out.putIfAbsent(reference.key, reference)
        }
        return out.values.toList()
    }

    private fun parseFileUrl(value: String): Pair<String?, String>? {
        var rest = value.substring("file:".length)
        var host: String? = null
        if (rest.startsWith("//")) {
            rest = rest.substring(2)
            val end = rest.indexOfFirst { it == '/' || it == '?' || it == '#' }.let { if (it < 0) rest.length else it }
            host = rest.substring(0, end).substringAfterLast('@').substringBefore(':')
            rest = rest.substring(end)
        }
        val rawPath = rest.substringBefore('#').substringBefore('?')
        val path = percentDecode(rawPath) ?: return null
        return host to path
    }

    private fun percentDecode(value: String): String? {
        if (!value.contains('%')) return value
        val bytes = java.io.ByteArrayOutputStream(value.length)
        var i = 0
        while (i < value.length) {
            val c = value[i]
            if (c == '%') {
                if (i + 2 >= value.length) return null
                val high = Character.digit(value[i + 1], 16)
                val low = Character.digit(value[i + 2], 16)
                if (high < 0 || low < 0) return null
                bytes.write(high * 16 + low)
                i += 3
            } else {
                val piece = if (Character.isHighSurrogate(c) && i + 1 < value.length) {
                    value.substring(i, i + 2).also { i += 2 }
                } else {
                    c.toString().also { i += 1 }
                }
                bytes.write(piece.toByteArray(Charsets.UTF_8))
            }
        }
        val decoder = Charsets.UTF_8.newDecoder()
        return runCatching { decoder.decode(java.nio.ByteBuffer.wrap(bytes.toByteArray())).toString() }.getOrNull()
    }
}
