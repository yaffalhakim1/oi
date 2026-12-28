package dev.oi.android.ui.files

import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.dp
import dev.oi.android.ui.components.CodeBlock
import dev.oi.android.ui.markdown.MarkdownText
import java.io.File

/** A zoomable image preview decoded off the main thread. */
@Composable
internal fun ImagePreview(file: File, modifier: Modifier = Modifier) {
    var bitmap by remember(file.path) { mutableStateOf<ImageBitmap?>(null) }
    var failed by remember(file.path) { mutableStateOf(false) }
    LaunchedEffect(file.path) {
        val decoded = ImageDecode.decode(file)
        bitmap = decoded?.asImageBitmap()
        failed = decoded == null
    }
    var transform by remember(file.path) { mutableStateOf(ImageTransform()) }
    val image = bitmap
    Box(
        modifier = modifier
            .fillMaxSize()
            .pointerInput(file.path) {
                detectTransformGestures { _, pan, zoom, _ ->
                    transform = transform.transformedBy(zoom, pan)
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        when {
            image != null -> androidx.compose.foundation.Image(
                bitmap = image,
                contentDescription = file.name,
                contentScale = ContentScale.Fit,
                modifier = Modifier
                    .fillMaxSize()
                    .graphicsLayer(
                        scaleX = transform.scale,
                        scaleY = transform.scale,
                        translationX = transform.offset.x,
                        translationY = transform.offset.y,
                    ),
            )
            failed -> Text(
                text = "Cannot show this image. Save or share it instead.",
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            else -> Text(
                text = "Loading image…",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

/** A PDF's pages, rendered one at a time. */
@Composable
internal fun PdfPreview(file: File, modifier: Modifier = Modifier) {
    val pages = remember(file.path) { PdfPages.open(file) }
    androidx.compose.runtime.DisposableEffect(pages) {
        onDispose { pages?.close() }
    }
    if (pages == null) {
        Text(
            text = "Cannot open this PDF. Save or share it instead.",
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = modifier.padding(16.dp),
        )
        return
    }
    LazyColumn(
        modifier = modifier.fillMaxSize(),
        contentPadding = androidx.compose.foundation.layout.PaddingValues(12.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        items(pages.pageCount) { index ->
            PdfPage(pages, index)
        }
    }
}

@Composable
private fun PdfPage(pages: PdfPages, index: Int) {
    var bitmap by remember(index) { mutableStateOf<ImageBitmap?>(null) }
    LaunchedEffect(index) {
        bitmap = pages.render(index, 1400)?.asImageBitmap()
    }
    val image = bitmap
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 2.dp),
        contentAlignment = Alignment.Center,
    ) {
        if (image != null) {
            androidx.compose.foundation.Image(
                bitmap = image,
                contentDescription = "Page ${index + 1}",
                contentScale = ContentScale.FillWidth,
                modifier = Modifier.fillMaxWidth(),
            )
        } else {
            Text(
                text = "Page ${index + 1}",
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(24.dp),
            )
        }
    }
}

/** Markdown preview with a source toggle, or plain text for any other text file. */
@Composable
internal fun TextPreview(file: File, mime: String, modifier: Modifier = Modifier) {
    val text = remember(file.path) { FileTextReader.read(file, FilePreviewRules.TEXT_LIMIT) }
    if (text == null) {
        Text(
            text = "This file is not readable as text. Save or share it instead.",
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = modifier.padding(16.dp),
        )
        return
    }
    val isMarkdown = mime.contains("markdown", ignoreCase = true)
    var showSource by remember(file.path) { mutableStateOf(!isMarkdown) }
    Column(modifier = modifier.fillMaxSize()) {
        if (isMarkdown) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 12.dp, vertical = 6.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                FilterChip(
                    selected = !showSource,
                    onClick = { showSource = false },
                    label = { Text("Preview", style = MaterialTheme.typography.labelSmall) },
                )
                FilterChip(
                    selected = showSource,
                    onClick = { showSource = true },
                    label = { Text("Source", style = MaterialTheme.typography.labelSmall) },
                )
            }
        }
        // A long file scrolls in this column; the action bar below the preview
        // stays fixed, so Save and Share are reachable at any scroll position.
        Column(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .verticalScroll(rememberScrollState()),
        ) {
            if (showSource) {
                CodeBlock(
                    text = text.take(FilePreviewRules.SOURCE_LIMIT_CHARS),
                    label = file.name,
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 12.dp, vertical = 8.dp),
                )
            } else {
                MarkdownText(
                    markdown = text,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
                )
            }
        }
    }
}
