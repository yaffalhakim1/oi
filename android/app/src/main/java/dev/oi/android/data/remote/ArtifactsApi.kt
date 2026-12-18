package dev.oi.android.data.remote

import dev.oi.android.core.net.OpenCodeException
import dev.oi.android.core.net.ServerConnection
import dev.oi.android.data.remote.dto.ArtifactCommentDto
import dev.oi.android.data.remote.dto.ArtifactCommentPage
import dev.oi.android.data.remote.dto.ArtifactDto
import dev.oi.android.data.remote.dto.ArtifactPage
import dev.oi.android.data.remote.dto.ArtifactReviewResponse
import dev.oi.android.data.remote.dto.ArtifactVersionPage
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody

/** Request bodies for the artifact endpoints, kept pure so they can be tested. */
object ArtifactPayloads {

    fun commentBody(
        version: Int,
        body: String,
        lineStart: Int? = null,
        lineEnd: Int? = null,
        quote: String? = null,
    ): JsonObject = buildJsonObject {
        put("version", version)
        if (lineStart != null && lineStart > 0) put("line_start", lineStart)
        if (lineEnd != null && lineEnd > 0) put("line_end", lineEnd)
        if (!quote.isNullOrEmpty()) put("quote", quote)
        put("body", body)
    }

    fun reviewBody(
        version: Int,
        decision: String,
        note: String? = null,
        resume: Boolean = true,
        delivery: String = "queue",
    ): JsonObject = buildJsonObject {
        put("version", version)
        put("decision", decision)
        if (!note.isNullOrBlank()) put("note", note)
        put("resume", resume)
        put("delivery", delivery)
    }
}

/**
 * Typed client for the `/v1/artifacts` routes.
 *
 * It uses the same authenticated [OkHttpClient] as the rest of the app. Content
 * downloads stay raw bytes: the server always returns `application/octet-stream`
 * and the client applies the stored media type after the bytes arrive.
 */
class ArtifactsApi(
    private val connection: ServerConnection,
    private val client: OkHttpClient,
    private val json: Json = OpenCodeApi.defaultJson,
) {

    suspend fun list(
        sessionID: String,
        status: String? = null,
        kind: String? = null,
        limit: Int = DEFAULT_LIMIT,
        before: String? = null,
    ): ArtifactPage {
        val query = buildMap {
            put("session", sessionID)
            if (!status.isNullOrBlank()) put("status", status)
            if (!kind.isNullOrBlank()) put("kind", kind)
            put("limit", limit.coerceIn(1, MAX_LIMIT).toString())
            if (!before.isNullOrBlank()) put("before", before)
        }
        return get("v1/artifacts", query) { body ->
            json.decodeFromString(ArtifactPage.serializer(), body)
        }
    }

    suspend fun get(artifactID: String): ArtifactDto =
        get("v1/artifacts/$artifactID") { body ->
            json.decodeFromString(ArtifactDto.serializer(), body)
        }

    suspend fun versions(
        artifactID: String,
        limit: Int = DEFAULT_LIMIT,
        before: Int? = null,
    ): ArtifactVersionPage {
        val query = buildMap {
            put("limit", limit.coerceIn(1, MAX_LIMIT).toString())
            if (before != null) put("before", before.toString())
        }
        return get("v1/artifacts/$artifactID/versions", query) { body ->
            json.decodeFromString(ArtifactVersionPage.serializer(), body)
        }
    }

    suspend fun comments(
        artifactID: String,
        version: Int? = null,
        limit: Int = DEFAULT_LIMIT,
        after: String? = null,
    ): ArtifactCommentPage {
        val query = buildMap {
            if (version != null) put("version", version.toString())
            put("limit", limit.coerceIn(1, MAX_LIMIT).toString())
            if (!after.isNullOrBlank()) put("after", after)
        }
        return get("v1/artifacts/$artifactID/comments", query) { body ->
            json.decodeFromString(ArtifactCommentPage.serializer(), body)
        }
    }

    suspend fun addComment(
        artifactID: String,
        version: Int,
        body: String,
        lineStart: Int? = null,
        lineEnd: Int? = null,
        quote: String? = null,
    ): ArtifactCommentDto {
        val payload = ArtifactPayloads.commentBody(version, body, lineStart, lineEnd, quote)
        return post("v1/artifacts/$artifactID/comments", payload) { raw ->
            json.decodeFromString(ArtifactCommentDto.serializer(), raw)
        }
    }

    suspend fun deleteComment(artifactID: String, commentID: String) {
        delete("v1/artifacts/$artifactID/comments/$commentID")
    }

    suspend fun review(
        artifactID: String,
        version: Int,
        decision: String,
        note: String? = null,
        resume: Boolean = true,
        delivery: String = "queue",
    ): ArtifactReviewResponse {
        val payload = ArtifactPayloads.reviewBody(version, decision, note, resume, delivery)
        return post("v1/artifacts/$artifactID/reviews", payload) { raw ->
            json.decodeFromString(ArtifactReviewResponse.serializer(), raw)
        }
    }

    /** Raw content bytes for one version. The response is always octet-stream. */
    suspend fun content(artifactID: String, version: Int): ByteArray {
        val request = Request.Builder()
            .url("${connection.baseUrl}/v1/artifacts/$artifactID/versions/$version/content")
            .get()
            .build()
        return executeRaw(request)
    }

    private suspend fun <T> get(
        path: String,
        query: Map<String, String> = emptyMap(),
        decode: (String) -> T,
    ): T {
        val url = "${connection.baseUrl}/$path".toHttpUrl().newBuilder().apply {
            query.forEach { (key, value) -> addQueryParameter(key, value) }
        }.build()
        return execute(Request.Builder().url(url).get().build(), decode)
    }

    private suspend fun <T> post(
        path: String,
        payload: JsonObject,
        decode: (String) -> T,
    ): T {
        val body = payload.toString().toRequestBody(JSON_MEDIA_TYPE)
        val request = Request.Builder()
            .url("${connection.baseUrl}/$path")
            .post(body)
            .build()
        return execute(request, decode)
    }

    private suspend fun delete(path: String) {
        val request = Request.Builder().url("${connection.baseUrl}/$path").delete().build()
        execute(request) { }
    }

    private suspend fun <T> execute(request: Request, decode: (String) -> T): T =
        withContext(Dispatchers.IO) {
            try {
                client.newCall(request).execute().use { response ->
                    val body = response.body?.string()
                    when {
                        response.isSuccessful -> decode(body.orEmpty())
                        response.code == 401 -> throw OpenCodeException.unauthorized()
                        else -> throw OpenCodeException.unexpected(response.code, body)
                    }
                }
            } catch (e: OpenCodeException) {
                throw e
            } catch (e: Exception) {
                throw OpenCodeException.network(e)
            }
        }

    private suspend fun executeRaw(request: Request): ByteArray =
        withContext(Dispatchers.IO) {
            try {
                client.newCall(request).execute().use { response ->
                    if (response.isSuccessful) {
                        response.body?.bytes() ?: ByteArray(0)
                    } else {
                        val body = response.body?.string()
                        if (response.code == 401) throw OpenCodeException.unauthorized()
                        throw OpenCodeException.unexpected(response.code, body)
                    }
                }
            } catch (e: OpenCodeException) {
                throw e
            } catch (e: Exception) {
                throw OpenCodeException.network(e)
            }
        }

    companion object {
        private val JSON_MEDIA_TYPE = "application/json; charset=utf-8".toMediaType()

        const val DEFAULT_LIMIT = 50
        const val MAX_LIMIT = 200
    }
}
