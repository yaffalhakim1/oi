package dev.oi.android.data.remote.dto

import dev.oi.android.data.remote.OpenCodeApi
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ArtifactDtoTest {

    private val json = OpenCodeApi.defaultJson

    @Test
    fun `artifact parses snake case fields and the current version`() {
        val raw = """
            {"id":"art_1","session_id":"ses_1","root_session_id":"root_1","kind":"plan",
             "title":"Implementation plan","status":"pending_review","current_version":2,
             "created_ns":100,"updated_ns":200,
             "version":{"artifact_id":"art_1","version":2,"media_type":"text/markdown",
                        "size":42,"summary":"A plan","created_ns":200,"created_by":"agent"},
             "comments":3,"unsubmitted_comments":2}
        """.trimIndent()

        val artifact = json.decodeFromString(ArtifactDto.serializer(), raw)

        assertEquals("art_1", artifact.id)
        assertEquals("ses_1", artifact.sessionID)
        assertEquals("root_1", artifact.rootSessionID)
        assertEquals("plan", artifact.kind)
        assertEquals("pending_review", artifact.status)
        assertEquals(2, artifact.currentVersion)
        assertEquals(2, artifact.versionNumber)
        assertEquals("text/markdown", artifact.version?.mediaType)
        assertEquals(42L, artifact.version?.size)
        assertEquals("A plan", artifact.version?.summary)
        assertEquals(3, artifact.comments)
        assertEquals(2, artifact.unsubmittedComments)
    }

    @Test
    fun `comment parses line anchor and submitted flag`() {
        val raw = """
            {"id":"cmt_1","artifact_id":"art_1","version":2,"line_start":4,"line_end":4,
             "quote":"old line","body":"change this","author":"user","created_ns":300,
             "submitted":false}
        """.trimIndent()

        val comment = json.decodeFromString(ArtifactCommentDto.serializer(), raw)

        assertEquals("cmt_1", comment.id)
        assertEquals(4, comment.lineStart)
        assertEquals(4, comment.lineEnd)
        assertEquals("old line", comment.quote)
        assertTrue(comment.isLineComment)
        assertFalse(comment.submitted)
    }

    @Test
    fun `review response parses artifact review and null prompt`() {
        val raw = """
            {"artifact":{"id":"art_1","session_id":"ses_1","kind":"plan","title":"Plan",
                         "status":"approved","current_version":1,"version":{"version":1,
                         "media_type":"text/markdown","size":10,"summary":""}},
             "review":{"id":"rev_1","artifact_id":"art_1","version":1,"decision":"approve",
                       "note":"","author":"user","created_ns":400,"prompt_event_id":"evt_9"},
             "prompt":null}
        """.trimIndent()

        val response = json.decodeFromString(ArtifactReviewResponse.serializer(), raw)

        assertEquals("approved", response.artifact.status)
        assertEquals("approve", response.review.decision)
        assertEquals("evt_9", response.review.promptEventID)
        assertNull(response.prompt)
    }

    @Test
    fun `page cursors parse nullable next values`() {
        val page = json.decodeFromString(
            ArtifactPage.serializer(),
            """{"artifacts":[],"next_before":null}""",
        )
        val versions = json.decodeFromString(
            ArtifactVersionPage.serializer(),
            """{"versions":[],"next_before":3}""",
        )
        val comments = json.decodeFromString(
            ArtifactCommentPage.serializer(),
            """{"comments":[],"next_after":"cmt_2"}""",
        )

        assertNull(page.nextBefore)
        assertEquals(3, versions.nextBefore)
        assertEquals("cmt_2", comments.nextAfter)
    }
}
