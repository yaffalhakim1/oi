package dev.oi.android.ui.files

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import dev.oi.android.data.files.FileCache
import dev.oi.android.data.files.FileKind
import dev.oi.android.data.files.FileReference
import dev.oi.android.data.files.FileValidators
import dev.oi.android.data.remote.FilesApi
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import java.io.File

/** Preview caps and the decision table, kept pure so tests can pin it. */
object FilePreviewRules {
    /** Text above this opens as a summary instead of a preview. */
    const val TEXT_LIMIT: Long = 16L * 1024 * 1024

    /** Markdown above this opens in the source view only. */
    const val MARKDOWN_LIMIT: Long = 768L * 1024

    /** Longest prefix the source view draws, so one giant file cannot stall composition. */
    const val SOURCE_LIMIT_CHARS: Int = 2 * 1024 * 1024

    /** Which preview fits the file size and MIME type. */
    fun previewFor(kind: FileKind, size: Long, mime: String): FilePreviewMode = when (kind) {
        FileKind.Text -> when {
            mime.contains("markdown", ignoreCase = true) && size <= MARKDOWN_LIMIT -> FilePreviewMode.Markdown
            size <= TEXT_LIMIT -> FilePreviewMode.Text
            else -> FilePreviewMode.SummaryOnly
        }
        FileKind.Image -> FilePreviewMode.Image
        FileKind.Pdf -> FilePreviewMode.Pdf
        FileKind.Video,
        FileKind.Audio,
        FileKind.Document,
        -> FilePreviewMode.SummaryOnly
    }
}

enum class FilePreviewMode { Markdown, Text, Image, Pdf, SummaryOnly }

/**
 * Reads a text file for the viewer.
 *
 * A NUL byte or invalid UTF-8 marks the file as binary; it still opens as a
 * summary so it can be saved or shared. The byte cap keeps a huge log from
 * being loaded into memory.
 */
object FileTextReader {
    fun read(file: File, maxBytes: Long): String? {
        if (!file.isFile || file.length() > maxBytes) return null
        val bytes = runCatching { file.readBytes() }.getOrNull() ?: return null
        val sniff = minOf(bytes.size, 8192)
        for (i in 0 until sniff) if (bytes[i] == 0.toByte()) return null
        return try {
            Charsets.UTF_8.newDecoder()
                .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
                .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT)
                .decode(java.nio.ByteBuffer.wrap(bytes))
                .toString()
        } catch (_: java.nio.charset.CharacterCodingException) {
            null
        }
    }
}

/** What the file viewer is doing. */
sealed interface FileViewerPhase {
    data object Opening : FileViewerPhase

    data class Downloading(val received: Long, val total: Long?) : FileViewerPhase

    /** The file is over the download cap and the user has not agreed yet. */
    data class ConfirmLarge(val size: Long) : FileViewerPhase

    data class Ready(val file: File, val mime: String, val size: Long) : FileViewerPhase

    data class Failed(val message: String) : FileViewerPhase
}

/**
 * Probes and downloads one referenced file.
 *
 * The cached copy is checked first: a stored ETag or Last-Modified header makes
 * the probe answer `304`, so opening a file a second time costs one request
 * instead of a download.
 */
class FileViewerModel(
    private val reference: FileReference,
    private val directory: String?,
    private val api: FilesApi,
    private val cache: FileCache,
    private val scope: CoroutineScope,
) {
    var phase: FileViewerPhase by mutableStateOf(FileViewerPhase.Opening)
        private set

    private var job: Job? = null

    fun open() = start(confirmed = false)

    fun retry() = start(confirmed = false)

    fun confirmDownload() = start(confirmed = true)

    fun cancel() {
        job?.cancel()
        job = null
    }

    private fun start(confirmed: Boolean) {
        val target = reference.target(directory)
        if (target == null) {
            phase = FileViewerPhase.Failed("This path has no folder on the server.")
            return
        }
        job?.cancel()
        job = scope.launch {
            phase = FileViewerPhase.Opening
            try {
                val destination = cache.file(target)
                val cached = if (destination.isFile) cache.readValidators(destination) else FileValidators()
                val probe = api.probe(target, cached)
                if (probe.notModified && destination.isFile) {
                    phase = ready(destination, probe.mime)
                    return@launch
                }
                val size = probe.size
                if (!confirmed && size != null && size > LARGE_FILE_BYTES) {
                    phase = FileViewerPhase.ConfirmLarge(size)
                    return@launch
                }
                phase = FileViewerPhase.Downloading(0, size)
                val result = api.download(
                    target = target,
                    destination = destination,
                    expectedSize = size,
                    validators = cached,
                    onProgress = { received, total ->
                        scope.launch {
                            if (phase is FileViewerPhase.Downloading) {
                                phase = FileViewerPhase.Downloading(received, total)
                            }
                        }
                    },
                )
                cache.writeValidators(result.file, result.validators)
                phase = ready(result.file, probe.mime)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                phase = FileViewerPhase.Failed(e.message ?: "Could not open this file.")
            }
        }
    }

    private fun ready(file: File, probedMime: String?): FileViewerPhase.Ready {
        val mime = probedMime
            ?.takeIf { it.isNotBlank() && !it.equals("application/octet-stream", ignoreCase = true) }
            ?: reference.mime
        return FileViewerPhase.Ready(file, mime, file.length())
    }

    companion object {
        /** Files above this ask before downloading. */
        const val LARGE_FILE_BYTES: Long = 100L * 1024 * 1024
    }
}
