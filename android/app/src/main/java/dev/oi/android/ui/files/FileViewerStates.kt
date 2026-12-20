package dev.oi.android.ui.files

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import dev.oi.android.data.files.FileKind
import dev.oi.android.data.files.FileReference
import dev.oi.android.data.files.formatBytes
import dev.oi.android.ui.components.Glyphs

/**
 * The downloaded file: a preview where one exists, and the external actions
 * every file kind gets. Video and audio always land here as a summary.
 */
@Composable
internal fun ReadyState(
    phase: FileViewerPhase.Ready,
    reference: FileReference,
    notice: String?,
    onNotice: (String) -> Unit,
) {
    val context = LocalContext.current
    val save = rememberSaveLauncher(phase.mime, onNotice)
    val kind = reference.kind
    val mode = FilePreviewRules.previewFor(kind, phase.size, phase.mime)

    Column(modifier = Modifier.fillMaxSize()) {
        Box(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth(),
        ) {
            when (mode) {
                FilePreviewMode.Image -> ImagePreview(phase.file)
                FilePreviewMode.Pdf -> PdfPreview(phase.file)
                FilePreviewMode.Markdown,
                FilePreviewMode.Text,
                -> TextPreview(phase.file, phase.mime)
                FilePreviewMode.SummaryOnly -> SummaryCard(
                    name = reference.name,
                    typeLabel = reference.typeLabel,
                    size = phase.size,
                    kind = kind,
                )
            }
        }

        Surface(
            modifier = Modifier.fillMaxWidth(),
            color = MaterialTheme.colorScheme.surfaceContainerLow,
        ) {
            Column(
                modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    if (kind != FileKind.Text) {
                        Button(
                            onClick = {
                                val opened = FileExporter.openInAnotherApp(context, phase.file, phase.mime)
                                if (!opened) onNotice("No app can open this file.")
                            },
                            modifier = Modifier.weight(1f),
                        ) {
                            Text("Open in another app")
                        }
                    }
                    TextButton(
                        onClick = { save(phase.file, reference.name) },
                        modifier = Modifier.weight(1f),
                    ) {
                        Text("Save")
                    }
                    TextButton(
                        onClick = {
                            val shared = FileExporter.share(context, phase.file, phase.mime)
                            if (!shared) onNotice("No app can share this file.")
                        },
                        modifier = Modifier.weight(1f),
                    ) {
                        Text("Share")
                    }
                }
                if (notice != null) {
                    Text(
                        text = notice,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        }
    }
}

@Composable
private fun SummaryCard(
    name: String,
    typeLabel: String,
    size: Long,
    kind: FileKind,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier = modifier
            .fillMaxSize()
            .padding(24.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Icon(
            imageVector = Glyphs.Document,
            contentDescription = null,
            modifier = Modifier.size(48.dp),
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Text(
            text = name,
            style = MaterialTheme.typography.titleMedium,
            textAlign = TextAlign.Center,
            modifier = Modifier.padding(top = 12.dp),
        )
        Text(
            text = "$typeLabel · ${formatBytes(size)}",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(top = 4.dp),
        )
        val hint = when (kind) {
            FileKind.Video -> "This video opens in another app."
            FileKind.Audio -> "This audio opens in another app."
            else -> "This file has no in-app preview."
        }
        Text(
            text = hint,
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            textAlign = TextAlign.Center,
            modifier = Modifier.padding(top = 12.dp),
        )
    }
}
