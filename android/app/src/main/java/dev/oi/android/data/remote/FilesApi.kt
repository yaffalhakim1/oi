package dev.oi.android.data.remote

import dev.oi.android.core.net.OpenCodeException
import dev.oi.android.core.net.ServerConnection
import dev.oi.android.data.files.ContentRange
import dev.oi.android.data.files.FileTarget
import dev.oi.android.data.files.FileValidators
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import java.io.File
import java.io.FileOutputStream
import kotlin.coroutines.coroutineContext

/** What a small ranged request says about one file. */
data class FileProbe(
    val notModified: Boolean = false,
    val size: Long? = null,
    val mime: String? = null,
    val etag: String? = null,
    val lastModified: String? = null,
    val supportsRanges: Boolean = false,
)

/** The downloaded copy and the validators to store beside it. */
data class FileDownload(
    val file: File,
    val fromCache: Boolean,
    val validators: FileValidators,
)

/**
 * Client for `GET /v1/fs/read`.
 *
 * One response returns at most 8 MiB, so a download loops range requests and
 * appends to a temporary file. Cached copies carry their ETag and
 * Last-Modified headers into the next request; a `304 Not Modified` means the
 * cached copy is still current.
 */
class FilesApi(
    private val connection: ServerConnection,
    private val client: OkHttpClient,
) {

    /** Reads size, MIME type and validators without downloading the body. */
    suspend fun probe(target: FileTarget, validators: FileValidators = FileValidators()): FileProbe =
        withContext(Dispatchers.IO) {
            val request = request(target, validators)
                .header("Range", "bytes=0-1")
                .build()
            try {
                client.newCall(request).execute().use { response ->
                    if (response.code == 304) {
                        return@use FileProbe(
                            notModified = true,
                            etag = validators.etag,
                            lastModified = validators.lastModified,
                            supportsRanges = true,
                        )
                    }
                    if (!response.isSuccessful) throw failure(response)
                    val range = ContentRange.parse(response.header("Content-Range"))
                    val length = response.header("Content-Length")?.toLongOrNull()
                    val size = when {
                        range?.total != null -> range.total
                        range != null && range.start == null -> 0L
                        response.code == 200 -> length
                        else -> null
                    }
                    FileProbe(
                        size = size,
                        mime = response.header("Content-Type")?.substringBefore(';')?.trim()?.takeIf { it.isNotEmpty() },
                        etag = response.header("ETag"),
                        lastModified = response.header("Last-Modified"),
                        supportsRanges = response.code == 206 || response.header("Accept-Ranges") == "bytes",
                    )
                }
            } catch (e: OpenCodeException) {
                throw e
            } catch (e: java.io.IOException) {
                coroutineContext.ensureActive()
                throw OpenCodeException.network(e)
            }
        }

    /**
     * Downloads [target] into [destination] in 8 MiB ranges.
     *
     * Reports `(received, total)` on each chunk. Cancels when the calling
     * coroutine is cancelled, and leaves the previous cached copy untouched on
     * failure until the new bytes are complete.
     */
    suspend fun download(
        target: FileTarget,
        destination: File,
        expectedSize: Long?,
        validators: FileValidators,
        onProgress: (received: Long, total: Long?) -> Unit,
    ): FileDownload = withContext(Dispatchers.IO) {
        destination.parentFile?.mkdirs()
        val temp = File(destination.parentFile, "${destination.name}.part")
        temp.delete()
        var total = expectedSize
        var etag = validators.etag
        var lastModified = validators.lastModified
        var start = 0L
        try {
            FileOutputStream(temp).use { output ->
                while (true) {
                    coroutineContext.ensureActive()
                    val conditional = start == 0L && !validators.isEmpty && destination.isFile
                    val builder = request(target, if (conditional) validators else FileValidators())
                        .header("Range", "bytes=$start-${start + CHUNK_BYTES - 1}")
                    var done = false
                    client.newCall(builder.build()).execute().use { response ->
                        if (conditional && response.code == 304) {
                            temp.delete()
                            return@withContext FileDownload(destination, fromCache = true, validators = validators)
                        }
                        if (!response.isSuccessful) throw failure(response)
                        val range = ContentRange.parse(response.header("Content-Range"))
                        response.header("ETag")?.takeIf { it.isNotBlank() }?.let { etag = it }
                        response.header("Last-Modified")?.takeIf { it.isNotBlank() }?.let { lastModified = it }
                        if (range?.total != null) total = range.total
                        if (range != null && range.start == null) {
                            // `bytes */total`: nothing left to read at this offset.
                            total = range.total ?: start
                            done = true
                        } else {
                            val before = start
                            val received = copyBody(
                                body = response.body ?: throw OpenCodeException(null, "The server sent no file data."),
                                output = output,
                                start = start,
                                total = total,
                                onProgress = onProgress,
                            )
                            start = received
                            done = when {
                                response.code == 200 -> {
                                    // The server ignored Range and sent the whole file.
                                    if (total == null) total = received
                                    true
                                }
                                received == before -> true
                                total == null -> true
                                else -> received >= total
                            }
                        }
                    }
                    if (done) break
                }
            }
            destination.delete()
            if (!temp.renameTo(destination)) {
                temp.copyTo(destination, overwrite = true)
            }
            total?.let { onProgress(it, it) }
            FileDownload(destination, fromCache = false, validators = FileValidators(etag, lastModified))
        } catch (e: OpenCodeException) {
            throw e
        } catch (e: java.io.IOException) {
            coroutineContext.ensureActive()
            throw OpenCodeException.network(e)
        } finally {
            temp.delete()
        }
    }

    private suspend fun copyBody(
        body: okhttp3.ResponseBody,
        output: FileOutputStream,
        start: Long,
        total: Long?,
        onProgress: (Long, Long?) -> Unit,
    ): Long {
        val buffer = ByteArray(64 * 1024)
        var received = start
        var lastReported = start
        body.byteStream().use { input ->
            while (true) {
                coroutineContext.ensureActive()
                val count = input.read(buffer)
                if (count < 0) break
                output.write(buffer, 0, count)
                received += count
                if (received - lastReported >= PROGRESS_STEP) {
                    lastReported = received
                    onProgress(received, total)
                }
            }
        }
        onProgress(received, total)
        return received
    }

    private fun request(target: FileTarget, validators: FileValidators): Request.Builder {
        val builder = Request.Builder().url(readUrl(connection.baseUrl, target)).get()
        validators.etag?.takeIf { it.isNotBlank() }?.let { builder.header("If-None-Match", it) }
        validators.lastModified?.takeIf { it.isNotBlank() }?.let { builder.header("If-Modified-Since", it) }
        return builder
    }

    private fun failure(response: Response): OpenCodeException {
        val body = runCatching { response.body?.string() }.getOrNull()
        return when (response.code) {
            401 -> OpenCodeException.unauthorized()
            403 -> OpenCodeException(403, "The server blocks reading this file.")
            404 -> OpenCodeException(404, "The file no longer exists on the server.")
            else -> OpenCodeException.unexpected(response.code, body)
        }
    }

    companion object {
        /** The largest range one request asks for; the server caps a read at 8 MiB. */
        const val CHUNK_BYTES: Long = 8L * 1024 * 1024
        private const val PROGRESS_STEP = 256L * 1024

        fun readUrl(baseUrl: String, target: FileTarget): String {
            val builder = "${baseUrl.trimEnd('/')}/v1/fs/read".toHttpUrl().newBuilder()
            builder.addQueryParameter("path", target.relativePath)
            if (target.location.isNotBlank()) builder.addQueryParameter("cwd", target.location)
            return builder.build().toString()
        }
    }
}
