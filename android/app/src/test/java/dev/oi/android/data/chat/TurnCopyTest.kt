package dev.oi.android.data.chat

import org.junit.Assert.assertEquals
import org.junit.Test

class TurnCopyTest {

    @Test
    fun `copies the prose blocks in order with a blank line between them`() {
        val entries = listOf(
            assistant(
                AssistantBlock.Reasoning(text = "thinking"),
                AssistantBlock.Text(text = "First answer."),
            ),
            assistant(
                AssistantBlock.Tool(callId = "t1", name = "bash", status = ToolStatus.Completed, output = "ok"),
                AssistantBlock.Text(text = "  Second answer.  "),
            ),
        )
        assertEquals("First answer.\n\nSecond answer.", turnCopyText(entries))
    }

    @Test
    fun `a turn with no prose copies nothing`() {
        val entries = listOf(
            assistant(
                AssistantBlock.Reasoning(text = "thinking"),
                AssistantBlock.Tool(callId = "t1", name = "bash", status = ToolStatus.Completed),
            ),
        )
        assertEquals("", turnCopyText(entries))
    }

    private fun assistant(vararg blocks: AssistantBlock): ChatEntry.Assistant =
        ChatEntry.Assistant(id = "a", blocks = blocks.toList(), createdAt = 1L, isStreaming = false)
}
