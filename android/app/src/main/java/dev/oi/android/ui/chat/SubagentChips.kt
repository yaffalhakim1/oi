package dev.oi.android.ui.chat

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.oi.android.data.chat.Subagent
import dev.oi.android.data.chat.activeSubagents
import dev.oi.android.ui.theme.extendedColors

/**
 * The active sub-agents of the open session.
 *
 * Mirrors the web client's chips above the composer: only queued or running
 * children get a chip, because a finished child is already a report in the
 * transcript. Tapping a chip opens that child's own conversation.
 */
@Composable
internal fun SubagentChips(
    subagents: List<Subagent>,
    onOpen: (Subagent) -> Unit,
    modifier: Modifier = Modifier,
) {
    val active = remember(subagents) { subagents.activeSubagents() }
    if (active.isEmpty()) return

    Row(
        modifier = modifier
            .fillMaxWidth()
            .background(MaterialTheme.colorScheme.surface)
            .horizontalScroll(rememberScrollState())
            .padding(start = 14.dp, end = 14.dp, top = 4.dp, bottom = 6.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        active.forEach { subagent ->
            SubagentChip(subagent = subagent, onClick = { onOpen(subagent) })
        }
    }
}

@Composable
private fun SubagentChip(subagent: Subagent, onClick: () -> Unit) {
    val scheme = MaterialTheme.colorScheme
    val shape = MaterialTheme.shapes.extraLarge
    val label = subagent.statusLabel
    Row(
        modifier = Modifier
            .heightIn(min = 36.dp)
            .clip(shape)
            .background(MaterialTheme.extendedColors.cardSurface)
            .border(1.dp, scheme.outlineVariant.copy(alpha = 0.7f), shape)
            .clickable(onClick = onClick)
            .semantics(mergeDescendants = true) {
                contentDescription = "${subagent.label}, $label, ${subagent.title.ifBlank { "sub-agent" }}"
            }
            .padding(horizontal = 12.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        if (subagent.state == Subagent.StateQueued) {
            Box(
                modifier = Modifier
                    .size(7.dp)
                    .background(scheme.onSurfaceVariant, CircleShape),
            )
        } else {
            CircularProgressIndicator(
                modifier = Modifier.size(11.dp),
                strokeWidth = 1.5.dp,
                color = MaterialTheme.extendedColors.brand,
            )
        }
        Text(
            text = subagent.label,
            style = MaterialTheme.typography.labelMedium,
            color = scheme.onSurface,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        Text(
            text = label,
            style = MaterialTheme.typography.labelSmall,
            color = scheme.onSurfaceVariant,
            maxLines = 1,
        )
    }
}
