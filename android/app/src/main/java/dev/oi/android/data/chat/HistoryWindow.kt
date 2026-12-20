package dev.oi.android.data.chat

/** Result of folding a newest-window page into the loaded timeline. */
data class WindowMerge(val entries: List<ChatEntry>, val reset: Boolean)

/**
 * Decides whether a page still overlaps what is loaded.
 *
 * History rows carry a branch seq. If the newest page starts after the newest
 * loaded row, rows in between were skipped, and merging would stitch two
 * windows together with a hole. A reset drops the old window instead.
 */
object HistoryWindow {
    fun hasGap(loadedNewestSeq: Long?, incomingOldestSeq: Long?): Boolean =
        loadedNewestSeq != null && incomingOldestSeq != null &&
            incomingOldestSeq > loadedNewestSeq + 1

    fun merge(
        loaded: List<ChatEntry>,
        incoming: List<ChatEntry>,
        loadedNewestSeq: Long?,
        incomingOldestSeq: Long?,
    ): WindowMerge =
        if (hasGap(loadedNewestSeq, incomingOldestSeq)) {
            WindowMerge(incoming, reset = true)
        } else {
            WindowMerge(TimelineReducer.merge(loaded, incoming), reset = false)
        }
}