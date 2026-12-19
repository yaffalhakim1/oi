package dev.oi.android.ui.files

import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.oi.android.data.files.FileCache
import dev.oi.android.data.files.FileReference
import dev.oi.android.data.files.formatBytes
import dev.oi.android.data.remote.FilesApi
import dev.oi.android.ui.components.Glyphs
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

/**
 * Full-screen file viewer and downloader for one referenced file.
 *
 * Video and audio have no in-app player: they open in another app, save through
 * the system picker, or share. Every phase keeps a way back to the chat.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FileViewerScreen(
    reference: FileReference,
    directory: String?,
    api: FilesApi,
    onBack: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val cache = remember(context) { FileCache(context.cacheDir) }
    val model = remember(reference.key, directory, api) {
        FileViewerModel(reference, directory, api, cache, scope)
    }
    var notice by remember(reference.key) { mutableStateOf<String?>(null) }

    LaunchedEffect(model) { model.open() }
    DisposableEffect(model) {
        onDispose { model.cancel() }
    }
    BackHandler(onBack = onBack)

    val phase = model.phase

    Scaffold(
        topBar = {
            TopAppBar(
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Glyphs.Back, contentDescription = "Back to the conversation")
                    }
                },
                title = {
                    Text(
                        text = reference.name,
                        style = MaterialTheme.typography.titleMedium,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = MaterialTheme.colorScheme.surface,
                ),
            )
        },
    ) { innerPadding ->
        Box(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
        ) {
            when (phase) {
                FileViewerPhase.Opening -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    CircularProgressIndicator()
                }

                is FileViewerPhase.Downloading -> DownloadingState(
                    received = phase.received,
                    total = phase.total,
                    onCancel = {
                        model.cancel()
                        onBack()
                    },
                )

                is FileViewerPhase.ConfirmLarge -> ConfirmLargeState(
                    size = phase.size,
                    onConfirm = model::confirmDownload,
                    onCancel = onBack,
                )

                is FileViewerPhase.Failed -> FailedState(
                    message = phase.message,
                    onRetry = model::retry,
                    onBack = onBack,
                )

                is FileViewerPhase.Ready -> ReadyState(
                    phase = phase,
                    reference = reference,
                    notice = notice,
                    onNotice = { notice = it },
                )
            }
        }
    }
}

@Composable
private fun DownloadingState(received: Long, total: Long?, onCancel: () -> Unit) {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .padding(24.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(
            text = if (total != null) {
                "Downloading ${formatBytes(received)} of ${formatBytes(total)}"
            } else {
                "Downloading ${formatBytes(received)}"
            },
            style = MaterialTheme.typography.bodyMedium,
            textAlign = TextAlign.Center,
        )
        Box(modifier = Modifier.padding(top = 16.dp).fillMaxWidth()) {
            if (total != null && total > 0) {
                LinearProgressIndicator(
                    progress = { (received.toFloat() / total.toFloat()).coerceIn(0f, 1f) },
                    modifier = Modifier.fillMaxWidth(),
                )
            } else {
                LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
            }
        }
        TextButton(onClick = onCancel, modifier = Modifier.padding(top = 12.dp)) {
            Text("Cancel")
        }
    }
}

@Composable
private fun ConfirmLargeState(size: Long, onConfirm: () -> Unit, onCancel: () -> Unit) {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .padding(24.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(
            text = "This file is ${formatBytes(size)}.",
            style = MaterialTheme.typography.titleMedium,
            textAlign = TextAlign.Center,
        )
        Text(
            text = "Download it to view, save or share it.",
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            textAlign = TextAlign.Center,
            modifier = Modifier.padding(top = 8.dp),
        )
        Row(
            modifier = Modifier.padding(top = 20.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            TextButton(onClick = onCancel) { Text("Cancel") }
            Button(onClick = onConfirm) { Text("Download") }
        }
    }
}

@Composable
private fun FailedState(message: String, onRetry: () -> Unit, onBack: () -> Unit) {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .padding(24.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(
            text = message,
            style = MaterialTheme.typography.bodyLarge,
            textAlign = TextAlign.Center,
        )
        Row(
            modifier = Modifier.padding(top = 20.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            TextButton(onClick = onBack) { Text("Close") }
            Button(onClick = onRetry) { Text("Retry") }
        }
    }
}

/** Saves one cached file through the system document picker. */
@Composable
internal fun rememberSaveLauncher(
    mime: String,
    notice: (String) -> Unit,
): (File, String) -> Unit {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var pending by remember { mutableStateOf<Pair<File, String>?>(null) }
    val launcher = rememberLauncherForActivityResult(
        ActivityResultContracts.CreateDocument(mime),
    ) { uri ->
        val request = pending
        pending = null
        if (uri == null || request == null) return@rememberLauncherForActivityResult
        scope.launch {
            val ok = withContext(Dispatchers.IO) { FileExporter.copyTo(context, request.first, uri) }
            notice(if (ok) "Saved." else "Could not save this file.")
        }
    }
    return { file, name ->
        pending = file to name
        launcher.launch(name)
    }
}
