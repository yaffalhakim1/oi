package dev.oi.android.data.files

/**
 * The chip label for a file with no reference: picker attachments carry only
 * a name and a MIME type.
 */
fun fileTypeLabel(name: String, mime: String?): String {
    val declared = mime?.substringBefore(';')?.trim()?.takeIf {
        it.isNotBlank() && !it.equals("application/octet-stream", ignoreCase = true)
    }
    val resolved = declared ?: FileTypes.mimeOf(name)
    val kind = FileTypes.kindOfMime(resolved) ?: FileTypes.kindOf(name, resolved)
    return FileTypes.label(name, kind, resolved)
}

/**
 * What a referenced file is, as far as the viewer cares.
 *
 * Text stays an inline link in the transcript. Every other kind earns a card
 * under the paragraph, and opens in the file viewer when tapped.
 */
enum class FileKind(val label: String, val showsCard: Boolean) {
    Text("Text", false),
    Image("Image", true),
    Video("Video", true),
    Audio("Audio", true),
    Pdf("PDF", true),
    Document("Document", true),
}

/**
 * A file path the agent wrote in a reply, or the user named in a prompt.
 *
 * The path is exactly what was written (after removing a `file://` prefix and
 * a `:line` suffix). It names a file on the machine running the server, not on
 * the phone, so [target] turns it into a `/v1/fs/read` request.
 */
data class FileReference(
    val path: String,
    val line: Int? = null,
    val name: String = FilePaths.fileName(path),
    val kind: FileKind = FileTypes.kindOf(name, FileTypes.mimeOf(name)),
    val mime: String = FileTypes.mimeOf(name),
) {
    /** True when the transcript should show a card for this file. */
    val showsCard: Boolean get() = kind.showsCard

    /** Short text beside the file name in a chip, e.g. "Markdown" or "PDF". */
    val typeLabel: String get() = FileTypes.label(name, kind, mime)

    /** Stability key for list items and deduplication. */
    val key: String get() = "$path:${line ?: 0}"

    /**
     * Where the server reads it.
     *
     * A path inside the session folder is read from that folder, so the server
     * accepts it. A path outside starts its own location at the file's parent
     * folder: the server route never reads outside the folder it was given.
     */
    fun target(directory: String?): FileTarget? = FilePaths.target(path, directory)

    companion object {
        /**
         * Builds a reference from a server transcript field (the `path`,
         * `name` and `media_type` of a user message file part).
         */
        fun fromServerPath(path: String, name: String? = null, mime: String? = null): FileReference? {
            val clean = path.trim()
            if (clean.isEmpty()) return null
            val display = name?.takeIf { it.isNotBlank() } ?: FilePaths.fileName(clean)
            val declared = mime?.substringBefore(';')?.trim()?.takeIf {
                it.isNotBlank() && !it.equals("application/octet-stream", ignoreCase = true)
            }
            val resolvedMime = declared ?: FileTypes.mimeOf(display)
            val resolvedKind = FileTypes.kindOf(display, resolvedMime)
            return FileReference(
                path = clean,
                line = null,
                name = display,
                kind = resolvedKind,
                mime = resolvedMime,
            )
        }
    }
}

/**
 * The `cwd` and `path` query values one file read uses.
 *
 * [location] is the folder the server resolves [relativePath] inside. It is
 * either the session folder, a parent folder chosen for an outside file, or a
 * `~/` path the server expands itself.
 */
data class FileTarget(
    val location: String,
    val relativePath: String,
    val name: String,
)

/** The MIME type and reader kind a file name implies. */
internal object FileTypes {
    private val textExtensions = setOf(
        "astro", "bash", "c", "cc", "cfg", "cjs", "clj", "conf", "cpp", "cs", "css", "csv", "cts", "dart", "diff",
        "dockerfile", "env", "erl", "ex", "exs", "fish", "go", "gql", "gradle", "graphql", "h", "hpp", "hs", "htm",
        "html", "ini", "java", "jl", "js", "json", "jsonc", "jsonl", "jsx", "kt", "kts", "less", "lock", "log", "lua",
        "m", "markdown", "md", "mdx", "mjs", "ml", "mm", "mts", "nix", "patch", "php", "pl", "plist", "properties",
        "proto", "ps1", "py", "r", "rb", "rs", "sass", "scala", "scss", "sh", "sql", "svelte", "swift", "tf", "toml",
        "ts", "tsv", "tsx", "txt", "vue", "xml", "yaml", "yml", "zig", "zsh",
    )
    private val videoExtensions = setOf("avi", "m4v", "mkv", "mov", "mp4", "ogv", "webm", "3gp", "mpeg", "mpg", "wmv")
    private val audioExtensions = setOf("aac", "aif", "aiff", "caf", "flac", "m4a", "mp3", "oga", "ogg", "opus", "wav", "weba", "wma")
    private val imageExtensions = setOf("bmp", "gif", "heic", "heif", "ico", "jpeg", "jpg", "png", "svg", "tif", "tiff", "webp", "avif")
    private val documentExtensions = setOf(
        "doc", "docx", "epub", "key", "numbers", "odp", "ods", "odt", "pages", "pdf", "ppt", "pptx", "rtf", "xls", "xlsx",
        "zip", "gz", "tar", "7z", "rar", "xz", "dmg", "apk", "sqlite", "db", "wasm", "parquet",
    )
    private val viewableExtensions = textExtensions + videoExtensions + audioExtensions + imageExtensions + documentExtensions

    val knownFileNames = setOf(
        "brewfile", "changelog", "codeowners", "containerfile", "dockerfile", "gemfile", "justfile", "license",
        "makefile", "podfile", "procfile", "readme", "vagrantfile", ".gitignore", ".editorconfig", ".env",
    )

    private val mimeTypes = mapOf(
        "pdf" to "application/pdf", "png" to "image/png", "jpg" to "image/jpeg", "jpeg" to "image/jpeg",
        "gif" to "image/gif", "webp" to "image/webp", "heic" to "image/heic", "heif" to "image/heif",
        "bmp" to "image/bmp", "ico" to "image/vnd.microsoft.icon", "svg" to "image/svg+xml", "tif" to "image/tiff",
        "tiff" to "image/tiff", "avif" to "image/avif",
        "mp4" to "video/mp4", "m4v" to "video/x-m4v", "mov" to "video/quicktime", "avi" to "video/x-msvideo",
        "mkv" to "video/x-matroska", "webm" to "video/webm", "ogv" to "video/ogg", "3gp" to "video/3gpp",
        "mpg" to "video/mpeg", "mpeg" to "video/mpeg", "wmv" to "video/x-ms-wmv",
        "mp3" to "audio/mpeg", "m4a" to "audio/mp4", "aac" to "audio/aac", "wav" to "audio/wav", "flac" to "audio/flac",
        "aif" to "audio/aiff", "aiff" to "audio/aiff", "caf" to "audio/x-caf", "ogg" to "audio/ogg", "oga" to "audio/ogg",
        "opus" to "audio/opus", "weba" to "audio/webm", "wma" to "audio/x-ms-wma",
        "txt" to "text/plain", "md" to "text/markdown", "markdown" to "text/markdown", "mdx" to "text/markdown",
        "html" to "text/html", "htm" to "text/html", "css" to "text/css", "csv" to "text/csv",
        "tsv" to "text/tab-separated-values", "js" to "text/javascript", "mjs" to "text/javascript", "cjs" to "text/javascript",
        "json" to "application/json", "xml" to "application/xml", "yaml" to "application/x-yaml",
        "yml" to "application/x-yaml", "toml" to "application/toml", "zig" to "text/plain", "kt" to "text/plain",
        "kts" to "text/plain", "py" to "text/plain", "go" to "text/plain", "rs" to "text/plain",
        "java" to "text/plain", "c" to "text/plain", "h" to "text/plain", "cpp" to "text/plain", "hpp" to "text/plain",
        "cs" to "text/plain", "rb" to "text/plain", "php" to "text/plain", "swift" to "text/plain",
        "sh" to "text/plain", "bash" to "text/plain", "zsh" to "text/plain", "sql" to "text/plain",
        "log" to "text/plain", "lock" to "text/plain", "env" to "text/plain", "diff" to "text/plain",
        "patch" to "text/plain", "ts" to "text/plain", "tsx" to "text/plain", "jsx" to "text/plain",
        "zip" to "application/zip", "gz" to "application/gzip", "tgz" to "application/gzip",
        "tar" to "application/x-tar", "7z" to "application/x-7z-compressed", "rar" to "application/vnd.rar",
        "xz" to "application/x-xz",
        "doc" to "application/msword",
        "docx" to "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "xls" to "application/vnd.ms-excel",
        "xlsx" to "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "ppt" to "application/vnd.ms-powerpoint",
        "pptx" to "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        "odt" to "application/vnd.oasis.opendocument.text",
        "ods" to "application/vnd.oasis.opendocument.spreadsheet",
        "odp" to "application/vnd.oasis.opendocument.presentation",
        "epub" to "application/epub+zip", "rtf" to "application/rtf",
        "sqlite" to "application/vnd.sqlite3", "db" to "application/vnd.sqlite3",
        "wasm" to "application/wasm", "apk" to "application/vnd.android.package-archive",
    )

    fun extensionOf(name: String): String {
        val base = name.substringAfterLast('/').substringAfterLast('\\')
        val dot = base.lastIndexOf('.')
        if (dot <= 0 || dot == base.lastIndex) return ""
        return base.substring(dot + 1).lowercase()
    }

    fun mimeOf(name: String): String {
        val ext = extensionOf(name)
        return mimeTypes[ext] ?: "application/octet-stream"
    }

    /** True when the name has an extension or known file name the viewer recognizes. */
    fun isViewableName(name: String): Boolean {
        val base = name.substringAfterLast('/').substringAfterLast('\\').lowercase()
        if (base in knownFileNames) return true
        return extensionOf(name) in viewableExtensions
    }

    fun kindOf(name: String, mime: String): FileKind {
        val ext = extensionOf(name)
        val base = name.substringAfterLast('/').substringAfterLast('\\').lowercase()
        return when {
            ext in textExtensions || base in knownFileNames -> FileKind.Text
            ext == "pdf" || mime.equals("application/pdf", ignoreCase = true) -> FileKind.Pdf
            ext in imageExtensions || mime.startsWith("image/", ignoreCase = true) -> FileKind.Image
            ext in videoExtensions || mime.startsWith("video/", ignoreCase = true) -> FileKind.Video
            ext in audioExtensions || mime.startsWith("audio/", ignoreCase = true) -> FileKind.Audio
            else -> FileKind.Document
        }
    }

    fun kindOfMime(mime: String?): FileKind? {
        val value = mime?.substringBefore(';')?.trim()?.lowercase().orEmpty()
        if (value.isEmpty() || value == "application/octet-stream") return null
        return when {
            value == "application/pdf" -> FileKind.Pdf
            value.startsWith("image/") -> FileKind.Image
            value.startsWith("video/") -> FileKind.Video
            value.startsWith("audio/") -> FileKind.Audio
            value.startsWith("text/") || value.contains("json") || value.contains("xml") ||
                value.contains("yaml") || value.contains("toml") || value.contains("javascript") -> FileKind.Text
            else -> FileKind.Document
        }
    }

    fun isMarkdown(name: String, mime: String?): Boolean {
        val ext = extensionOf(name)
        return ext == "md" || ext == "markdown" || ext == "mdx" ||
            mime?.substringBefore(';')?.trim()?.equals("text/markdown", ignoreCase = true) == true
    }

    fun label(name: String, kind: FileKind, mime: String): String {
        val ext = extensionOf(name).uppercase()
        return when (kind) {
            FileKind.Text -> when {
                isMarkdown(name, mime) -> "Markdown"
                ext.isNotEmpty() -> "$ext file"
                else -> "Text"
            }
            FileKind.Image -> if (ext.isNotEmpty()) "$ext image" else "Image"
            FileKind.Video -> if (ext.isNotEmpty()) "Video · $ext" else "Video"
            FileKind.Audio -> if (ext.isNotEmpty()) "Audio · $ext" else "Audio"
            FileKind.Pdf -> "PDF"
            FileKind.Document -> if (ext.isNotEmpty()) "$ext file" else "File"
        }
    }
}

/** Splits a server path into the route's `cwd` and `path` values. */
internal object FilePaths {
    private val windowsAbsolute = Regex("^[A-Za-z]:[\\\\/]")

    fun normalizeSeparators(raw: String): String = raw.replace('\\', '/')

    fun isWindowsAbsolute(path: String): Boolean = windowsAbsolute.containsMatchIn(path)

    fun fileName(path: String): String =
        normalizeSeparators(path).trimEnd('/').substringAfterLast('/').ifEmpty { path }

    /**
     * Turns a written path into the location and relative path one read uses.
     */
    fun target(path: String, directory: String?): FileTarget? {
        val raw = normalizeSeparators(path.trim())
        if (raw.isEmpty() || raw == "~") return null
        val dir = directory?.takeIf { it.isNotBlank() }?.let(::normalizeSeparators)
        if (isWindowsAbsolute(raw) || (dir != null && isWindowsAbsolute(dir))) {
            return windowsTarget(raw, directory, dir)
        }
        var absoluteInput = raw
        if (absoluteInput.startsWith("~/")) {
            val home = home(dir) ?: return null
            absoluteInput = home + absoluteInput.drop(1)
        }
        if (!absoluteInput.startsWith("/")) {
            if (dir == null || !dir.startsWith("/")) return null
            absoluteInput = dir.trimEnd('/') + "/" + absoluteInput
        }
        val absolute = normalizeAbsolute(absoluteInput) ?: return null
        if (absolute == "/") return null
        val base = dir?.let(::normalizeAbsolute)
        if (base != null && base != "/" && absolute.startsWith("$base/")) {
            return FileTarget(base, absolute.drop(base.length + 1), fileName(absolute))
        }
        val slash = absolute.lastIndexOf('/')
        val parent = if (slash <= 0) "/" else absolute.substring(0, slash)
        val leaf = absolute.substring(slash + 1)
        if (leaf.isEmpty()) return null
        return FileTarget(parent, leaf, leaf)
    }

    private fun windowsTarget(raw: String, directory: String?, dir: String?): FileTarget? {
        val base = dir?.let(::normalizeWindows)
        var input = raw
        if (input.startsWith("~/")) {
            val home = homeWindows(dir) ?: return null
            input = home + input.drop(1)
        } else if (input.startsWith("/") && base != null) {
            // "/tmp/a.log" on a Windows session sits on the session's drive.
            input = base.take(2) + input
        }
        if (!isWindowsAbsolute(input)) {
            if (base == null) return null
            input = "$base/$input"
        }
        val absolute = normalizeWindows(input) ?: return null
        val leaf = absolute.substringAfterLast('/')
        if (leaf.isEmpty()) return null
        if (base != null && directory != null) {
            val prefix = if (base.endsWith("/")) base else "$base/"
            if (absolute.startsWith(prefix, ignoreCase = true)) {
                return FileTarget(directory, absolute.drop(prefix.length), leaf)
            }
        }
        var parent = absolute.substringBeforeLast('/', "")
        if (parent.length == 2 && parent[1] == ':') parent += "/"
        return FileTarget(parent, leaf, leaf)
    }

    /** The home folder guessed from a session directory, for `~/` paths. */
    fun home(directory: String?): String? {
        if (directory == null) return null
        val parts = normalizeSeparators(directory).split('/').filter { it.isNotEmpty() }
        if (parts.size < 2 || parts[0] !in setOf("Users", "home")) return null
        return "/${parts[0]}/${parts[1]}"
    }

    private fun homeWindows(directory: String?): String? {
        val normalized = directory?.let(::normalizeSeparators)?.let(::normalizeWindows) ?: return null
        val parts = normalized.split('/').filter { it.isNotEmpty() }
        if (parts.size < 3 || !parts[1].equals("Users", ignoreCase = true)) return null
        return "${parts[0]}/${parts[1]}/${parts[2]}"
    }

    /** Collapses `.` and `..` for an absolute POSIX path. */
    fun normalizeAbsolute(path: String): String? {
        if (!path.startsWith("/")) return null
        val stack = ArrayList<String>()
        for (part in path.split('/')) {
            when (part) {
                "", "." -> Unit
                ".." -> if (stack.isNotEmpty()) stack.removeAt(stack.lastIndex)
                else -> stack.add(part)
            }
        }
        return "/" + stack.joinToString("/")
    }

    /** `C:/Users/kit/../x` -> `C:/Users/x`: forward slashes and an upper-case drive. */
    fun normalizeWindows(path: String): String? {
        val slashed = normalizeSeparators(path)
        if (!isWindowsAbsolute(slashed)) return null
        val drive = slashed.take(2).uppercase()
        val rest = normalizeAbsolute(slashed.drop(2)) ?: return null
        return drive + rest
    }
}
