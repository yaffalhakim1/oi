package dev.oi.android.data.files

import java.io.File
import java.security.MessageDigest

/**
 * The validators the server sent with a cached copy.
 *
 * They are sent back on the next read so the server can answer `304 Not
 * Modified` and the viewer opens the cached file without downloading it again.
 */
data class FileValidators(
    val etag: String? = null,
    val lastModified: String? = null,
) {
    val isEmpty: Boolean get() = etag.isNullOrBlank() && lastModified.isNullOrBlank()

    fun encode(): String = buildString {
        if (!etag.isNullOrBlank()) append("etag=").append(etag.replace('\n', ' ')).append('\n')
        if (!lastModified.isNullOrBlank()) append("modified=").append(lastModified.replace('\n', ' ')).append('\n')
    }

    companion object {
        fun decode(raw: String): FileValidators {
            var etag: String? = null
            var modified: String? = null
            raw.lineSequence().forEach { line ->
                when {
                    line.startsWith("etag=") -> etag = line.removePrefix("etag=").trim().takeIf { it.isNotEmpty() }
                    line.startsWith("modified=") -> modified = line.removePrefix("modified=").trim().takeIf { it.isNotEmpty() }
                }
            }
            return FileValidators(etag, modified)
        }
    }
}

/**
 * Where downloaded files live: `<cache>/agent-files/<hash>/<name>`.
 *
 * The hash carries the server location and path, so two files with the same
 * name never overwrite each other. The name keeps its extension so external
 * apps know what they are opening.
 */
class FileCache(private val cacheDir: File) {

    fun file(target: FileTarget): File {
        val digest = MessageDigest.getInstance("SHA-256")
            .digest("${target.location}|${target.relativePath}".toByteArray(Charsets.UTF_8))
        val key = digest.take(12).joinToString("") { "%02x".format(it) }
        return File(File(File(cacheDir, DIR_NAME), key), sanitize(target.name))
    }

    fun readValidators(file: File): FileValidators {
        val sidecar = validatorsFile(file)
        if (!sidecar.isFile) return FileValidators()
        return runCatching { FileValidators.decode(sidecar.readText()) }.getOrDefault(FileValidators())
    }

    fun writeValidators(file: File, validators: FileValidators) {
        val sidecar = validatorsFile(file)
        if (validators.isEmpty) {
            sidecar.delete()
            return
        }
        runCatching {
            sidecar.parentFile?.mkdirs()
            sidecar.writeText(validators.encode())
        }
    }

    fun validatorsFile(file: File): File = File(file.path + VALIDATORS_SUFFIX)

    companion object {
        const val DIR_NAME = "agent-files"
        private const val VALIDATORS_SUFFIX = ".validators"

        /** A file name that is safe on every file system and keeps its extension. */
        fun sanitize(name: String): String {
            val base = name.substringAfterLast('/').substringAfterLast('\\')
            val cleaned = buildString {
                base.forEach { c ->
                    val keep = c.isLetterOrDigit() || c in "._- " && !c.isISOControl()
                    append(if (keep) c else '_')
                }
            }.trim().trimEnd('.').take(120)
            return cleaned.ifBlank { "file" }
        }
    }
}
