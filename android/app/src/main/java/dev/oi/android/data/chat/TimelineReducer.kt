package dev.oi.android.data.chat

/**
 * Pure transformations over a session timeline.
 *
 * The event stream is live-only: a dropped connection silently loses events, so
 * every caller reconciles by refetching messages rather than trying to repair a
 * partial timeline. These functions only handle the live-append path.
 */
object TimelineReducer {

    fun upsert(entries: List<ChatEntry>, entry: ChatEntry): List<ChatEntry> {
        val index = entries.indexOfFirst { it.id == entry.id }
        return if (index == -1) {
            entries + entry
        } else {
            entries.toMutableList().apply { this[index] = entry }
        }
    }

    /**
     * The cursor for the next older page.
     *
     * The cursor walks *backwards* from the newest page. Once the user has
     * paged in older history it has to keep pointing further back: resetting it
     * to the newest page's cursor would make paging loop over the window it
     * had already loaded, and the start of the session would stay out of
     * reach no matter how far the user scrolled.
     */
    fun nextOlderCursor(current: String?, fromPage: String?): String? = current ?: fromPage

    /**
     * Folds a server snapshot into the live timeline without losing streamed text.
     *
     * A resync races the stream: the request may be answered before the last few
     * deltas arrive, so replacing the timeline outright can shorten a reply that
     * is mid-sentence. Server order is authoritative, but where both sides have
     * the same assistant message the longer text wins — that is the streamed
     * version, which is never behind.
     *
     * The snapshot is one *page* of a long session, not the whole conversation.
     * The live timeline is therefore longer than the snapshot in two directions,
     * and both directions have to survive the merge:
     *
     * - **Before** the window: pages the user scrolled back and loaded. The
     *   server cannot know about them — it only sent the newest page — so
     *   dropping them silently threw away the user's scrollback every time a
     *   turn ended.
     * - **After** the window: a reply that is streaming right now, which the
     *   server has not projected yet. Dropping it made the in-flight answer
     *   vanish for a moment on every resync.
     *
     * The window is located by the ids the two sides share. A live entry
     * inside the window that the server does not have is dropped, because
     * inside the window the server is authoritative.
     */
    fun merge(live: List<ChatEntry>, fromServer: List<ChatEntry>): List<ChatEntry> {
        if (fromServer.isEmpty()) return live
        if (live.isEmpty()) return fromServer

        // An optimistic user row has a local id. Drop it when the server
        // window carries the matching new user message; keep it otherwise so
        // the turn never loses the bubble while the transcript catches up.
        val pending = live.filterIsInstance<ChatEntry.User>().filter { it.pending }
        val matchedPending = matchPending(pending, live, fromServer)
        val liveForMerge = if (matchedPending.isEmpty()) live else live.filterNot { it.id in matchedPending }
        val merged = mergeWindow(liveForMerge, fromServer)
        val unmatched = pending.filter { it.id !in matchedPending }
        return insertPending(merged, liveForMerge, unmatched)
    }

    /** Local user rows whose stored server message has just appeared. */
    private fun matchPending(
        pending: List<ChatEntry.User>,
        live: List<ChatEntry>,
        fromServer: List<ChatEntry>,
    ): Set<String> {
        if (pending.isEmpty()) return emptySet()
        val knownUserIds = live.filterIsInstance<ChatEntry.User>()
            .filterNot { it.pending }
            .mapTo(HashSet()) { it.id }
        val candidates = fromServer.filterIsInstance<ChatEntry.User>()
            .filter { it.id !in knownUserIds }
            .toMutableList()
        val matched = HashSet<String>()
        for (entry in pending) {
            val index = candidates.indexOfFirst { it.text == entry.text }
            if (index < 0) continue
            candidates.removeAt(index)
            matched += entry.id
        }
        return matched
    }

    /** Puts unmatched optimistic rows back in their live order. */
    private fun insertPending(
        base: List<ChatEntry>,
        live: List<ChatEntry>,
        pending: List<ChatEntry.User>,
    ): List<ChatEntry> {
        if (pending.isEmpty()) return base
        val out = base.toMutableList()
        for (entry in pending) {
            if (out.any { it.id == entry.id }) continue
            val index = live.indexOfFirst { it.id == entry.id }
            val afterIds = if (index >= 0) {
                live.drop(index + 1).mapTo(HashSet()) { it.id }
            } else {
                emptySet()
            }
            val insertAt = out.indexOfFirst { it.id in afterIds }.let { if (it >= 0) it else out.size }
            out.add(insertAt, entry)
        }
        return out
    }

    private fun mergeWindow(live: List<ChatEntry>, fromServer: List<ChatEntry>): List<ChatEntry> {
        // oi live deltas use an `m_` id while stored transcript rows use
        // `msg_e_` ids. Once the server has the same assistant row, drop the
        // synthetic live row so the turn does not render twice.
        val lastServerAssistant = fromServer.lastOrNull { it is ChatEntry.Assistant } as? ChatEntry.Assistant
        val cleanedLive = if (lastServerAssistant == null) {
            live
        } else {
            live.filterNot { entry ->
                entry is ChatEntry.Assistant && entry.id.startsWith("live-") &&
                    entry.textLength() <= lastServerAssistant.textLength()
            }
        }
        // Artifact cards come from artifact events, not from message history.
        // Merge messages only, then put the cards back at their live position.
        val liveMessages = cleanedLive.filterNot { it is ChatEntry.Artifact }
        val liveById = liveMessages.associateBy { it.id }
        val serverIds = fromServer.mapTo(HashSet()) { it.id }

        // Where the server's window sits inside the live timeline.
        val overlap = liveMessages.withIndex().filter { (_, entry) -> entry.id in serverIds }
        val firstOverlap = overlap.firstOrNull()?.index
        val lastOverlap = overlap.lastOrNull()?.index

        val older = if (firstOverlap != null && firstOverlap > 0) {
            liveMessages.subList(0, firstOverlap)
        } else {
            emptyList()
        }
        val newer = if (lastOverlap != null && lastOverlap < liveMessages.lastIndex) {
            liveMessages.subList(lastOverlap + 1, liveMessages.size)
        } else {
            emptyList()
        }

        val window = fromServer.map { server ->
            val current = liveById[server.id]
            when {
                current is ChatEntry.Assistant && server is ChatEntry.Assistant ->
                    if (server.textLength() >= current.textLength()) server else current
                else -> server
            }
        }

        return placeArtifacts(older + window + newer, cleanedLive)
    }

    /** Reinserts artifact cards after the message that precedes them in the live timeline. */
    private fun placeArtifacts(base: List<ChatEntry>, live: List<ChatEntry>): List<ChatEntry> {
        if (live.none { it is ChatEntry.Artifact }) return base
        val out = base.toMutableList()
        var anchorId: String? = null
        var previous: ChatEntry.Artifact? = null
        for (entry in live) {
            if (entry !is ChatEntry.Artifact) {
                anchorId = entry.id
                previous = null
                continue
            }
            val previousIndex = previous?.let { p -> out.indexOfFirst { it === p } } ?: -1
            val anchorIndex = anchorId?.let { id -> out.indexOfFirst { it.id == id } } ?: -1
            val insertAt = when {
                previousIndex >= 0 -> previousIndex + 1
                anchorIndex >= 0 -> anchorIndex + 1
                anchorId == null -> 0
                else -> out.size
            }
            out.add(insertAt, entry)
            previous = entry
        }
        return out
    }

    /** Total rendered text, used to decide which side of a merge is further ahead. */
    private fun ChatEntry.Assistant.textLength(): Int = blocks.sumOf { block ->
        when (block) {
            is AssistantBlock.Text -> block.text.length
            is AssistantBlock.Reasoning -> block.text.length
            is AssistantBlock.Tool -> (block.output?.length ?: 0) + (block.input?.length ?: 0)
        }
    }

    fun appendText(
        entries: List<ChatEntry>,
        messageID: String,
        ordinal: Int,
        delta: String,
    ): List<ChatEntry> = mapAssistant(entries, messageID) { assistant ->
        assistant.withBlock(
            match = { it is AssistantBlock.Text && it.ordinal == ordinal },
            create = { AssistantBlock.Text(text = delta, ordinal = ordinal, streaming = true) },
            update = { block ->
                (block as AssistantBlock.Text).copy(text = block.text + delta, streaming = true)
            },
        )
    }

    fun finishText(
        entries: List<ChatEntry>,
        messageID: String,
        ordinal: Int,
        text: String,
    ): List<ChatEntry> = mapAssistant(entries, messageID) { assistant ->
        assistant.withBlock(
            match = { it is AssistantBlock.Text && it.ordinal == ordinal },
            create = { AssistantBlock.Text(text = text, ordinal = ordinal, streaming = false) },
            update = { AssistantBlock.Text(text = text, ordinal = ordinal, streaming = false) },
        )
    }

    fun appendReasoning(
        entries: List<ChatEntry>,
        messageID: String,
        ordinal: Int,
        delta: String,
    ): List<ChatEntry> = mapAssistant(entries, messageID) { assistant ->
        assistant.withBlock(
            match = { it is AssistantBlock.Reasoning && it.ordinal == ordinal },
            create = { AssistantBlock.Reasoning(text = delta, ordinal = ordinal, streaming = true, messageID = messageID) },
            update = { block ->
                (block as AssistantBlock.Reasoning).copy(text = block.text + delta, streaming = true)
            },
        )
    }

    fun finishReasoning(
        entries: List<ChatEntry>,
        messageID: String,
        ordinal: Int,
        text: String,
    ): List<ChatEntry> = mapAssistant(entries, messageID) { assistant ->
        assistant.withBlock(
            match = { it is AssistantBlock.Reasoning && it.ordinal == ordinal },
            create = { AssistantBlock.Reasoning(text = text, ordinal = ordinal, messageID = messageID) },
            update = { block ->
                (block as AssistantBlock.Reasoning).copy(text = text, streaming = false)
            },
        )
    }

    fun startTool(
        entries: List<ChatEntry>,
        messageID: String,
        callId: String,
        name: String,
    ): List<ChatEntry> = mapAssistant(entries, messageID) { assistant ->
        if (assistant.blocks.any { it is AssistantBlock.Tool && it.callId == callId }) {
            assistant
        } else {
            assistant.copy(
                blocks = assistant.blocks + AssistantBlock.Tool(
                    callId = callId,
                    name = name,
                    status = ToolStatus.Streaming,
                ),
            )
        }
    }

    fun updateTool(
        entries: List<ChatEntry>,
        messageID: String,
        callId: String,
        status: ToolStatus? = null,
        input: String? = null,
        output: String? = null,
        error: String? = null,
    ): List<ChatEntry> = mapAssistant(entries, messageID) { assistant ->
        assistant.copy(
            blocks = assistant.blocks.map { block ->
                if (block !is AssistantBlock.Tool || block.callId != callId) return@map block
                block.copy(
                    status = status ?: block.status,
                    input = input ?: block.input,
                    output = output ?: block.output,
                    error = error ?: block.error,
                )
            },
        )
    }

    fun setStreaming(
        entries: List<ChatEntry>,
        messageID: String,
        streaming: Boolean,
    ): List<ChatEntry> = mapAssistant(entries, messageID) { it.copy(isStreaming = streaming) }

    fun toggleReasoning(
        entries: List<ChatEntry>,
        messageID: String,
        ordinal: Int,
    ): List<ChatEntry> = mapAssistant(entries, messageID) { assistant ->
        assistant.copy(
            blocks = assistant.blocks.map { block ->
                if (block is AssistantBlock.Reasoning && block.ordinal == ordinal) {
                    block.copy(expanded = !block.expanded)
                } else {
                    block
                }
            },
        )
    }

    /** Adds a live tool row without knowing which server assistant owns it. */
    fun startToolAny(
        entries: List<ChatEntry>,
        callId: String,
        name: String,
        input: String? = null,
    ): List<ChatEntry> {
        if (entries.any { entry -> entry is ChatEntry.Assistant && entry.blocks.any { it is AssistantBlock.Tool && it.callId == callId } }) {
            return entries
        }
        val tool = AssistantBlock.Tool(
            callId = callId,
            name = name,
            status = ToolStatus.Running,
            input = input,
        )
        val index = entries.indexOfLast { it is ChatEntry.Assistant && it.isStreaming }
        if (index != -1) {
            val assistant = entries[index] as ChatEntry.Assistant
            return entries.toMutableList().apply {
                this[index] = assistant.copy(blocks = assistant.blocks + tool)
            }
        }
        return entries + ChatEntry.Assistant(
            id = "live-tools",
            blocks = listOf(tool),
            createdAt = System.currentTimeMillis(),
            isStreaming = true,
        )
    }

    /** Updates a tool row by call id, whichever assistant row holds it. */
    fun updateToolAny(
        entries: List<ChatEntry>,
        callId: String,
        status: ToolStatus? = null,
        input: String? = null,
        output: String? = null,
        error: String? = null,
    ): List<ChatEntry> = entries.map { entry ->
        if (entry !is ChatEntry.Assistant) return@map entry
        val blocks = entry.blocks.map { block ->
            if (block !is AssistantBlock.Tool || block.callId != callId) return@map block
            block.copy(
                status = status ?: block.status,
                input = input ?: block.input,
                output = output ?: block.output,
                error = error ?: block.error,
            )
        }
        if (blocks == entry.blocks) entry else entry.copy(blocks = blocks)
    }

    /**
     * Applies [transform] to the assistant row with [messageID].
     *
     * If the row does not exist yet, one is created. That matters for the first
     * delta of a new turn: the message is only in the server's history *after*
     * it starts streaming, so a delta always arrives before any refetch can
     * introduce the row. Without this, the opening text of every reply was
     * silently dropped and the chat looked frozen until a manual refresh.
     */
    private fun mapAssistant(
        entries: List<ChatEntry>,
        messageID: String,
        transform: (ChatEntry.Assistant) -> ChatEntry.Assistant,
    ): List<ChatEntry> {
        val index = entries.indexOfFirst { it is ChatEntry.Assistant && it.id == messageID }
        if (index == -1) {
            val created = transform(
                ChatEntry.Assistant(
                    id = messageID,
                    blocks = emptyList(),
                    createdAt = System.currentTimeMillis(),
                    isStreaming = true,
                ),
            )
            // Drop a placeholder row if the timeline had one, so the empty
            // "Working" state does not linger above the real answer.
            return entries + created
        }
        return entries.toMutableList().apply { this[index] = transform(this[index] as ChatEntry.Assistant) }
    }

    private fun ChatEntry.Assistant.withBlock(
        match: (AssistantBlock) -> Boolean,
        create: () -> AssistantBlock,
        update: (AssistantBlock) -> AssistantBlock,
    ): ChatEntry.Assistant {
        val index = blocks.indexOfFirst(match)
        val next = if (index == -1) {
            blocks + create()
        } else {
            blocks.toMutableList().apply { this[index] = update(this[index]) }
        }
        return copy(blocks = next)
    }
}

