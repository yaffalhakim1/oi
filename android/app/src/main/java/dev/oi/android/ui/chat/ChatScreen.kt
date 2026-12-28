package dev.oi.android.ui.chat

import dev.oi.android.core.net.ConnectionStatus

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SmallFloatingActionButton
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.oi.android.ui.artifacts.ArtifactChatCard
import dev.oi.android.ui.artifacts.ArtifactsScreen
import dev.oi.android.ui.artifacts.ArtifactsViewModel
import dev.oi.android.data.chat.Subagent
import dev.oi.android.data.files.FileReference
import dev.oi.android.data.remote.FilesApi
import dev.oi.android.ui.components.AssistantMessage
import dev.oi.android.ui.components.ChatComposer
import dev.oi.android.ui.components.Glyphs
import dev.oi.android.ui.components.NoticeMessage
import dev.oi.android.ui.components.PermissionCard
import dev.oi.android.ui.components.QuestionCard
import dev.oi.android.ui.components.StateMessage
import dev.oi.android.ui.components.UserMessage
import dev.oi.android.ui.components.isQuestionCard
import dev.oi.android.ui.files.FileViewerScreen
import dev.oi.android.ui.markdown.LocalServer
import dev.oi.android.ui.theme.extendedColors

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ChatScreen(
    viewModel: ChatViewModel,
    artifactsViewModel: ArtifactsViewModel,
    filesApi: FilesApi,
    onBack: () -> Unit,
    onOpenSubagent: (Subagent) -> Unit = {},
) {
    val state by viewModel.state.collectAsStateWithLifecycle()
    val listState = rememberLazyListState()
    var artifactsOpen by rememberSaveable { mutableStateOf(false) }
    var openFile by remember { mutableStateOf<FileReference?>(null) }
    val directory = LocalServer.directory.current

    val lifecycleOwner = LocalLifecycleOwner.current
    // The view model is activity-scoped, so the stream follows the screen and the app lifecycle.
    DisposableEffect(viewModel, lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_START -> viewModel.resume()
                Lifecycle.Event.ON_STOP -> viewModel.pause()
                else -> {}
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose {
            lifecycleOwner.lifecycle.removeObserver(observer)
            viewModel.pause()
        }
    }
    var sheetOpen by remember { mutableStateOf(false) }
    var renameOpen by remember { mutableStateOf(false) }
    var moveOpen by remember { mutableStateOf(false) }

    val filePicker = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenMultipleDocuments(),
    ) { uris -> uris.forEach(viewModel::attach) }

    /*
     * The list is inverted, the way a chat is: the newest message is the
     * first item and it sits at the bottom of the screen, with the history
     * running up from there.
     *
     * That is what makes the latest response always visible. The list is
     * anchored to the bottom, so a reply that grows pushes the history up
     * rather than the text out of view — no scroll bookkeeping, and nothing
     * to get out of step with the stream.
     *
     * Keyed on the newest row rather than on the number of rows: loading an
     * older page adds rows without changing the newest one, and the view must
     * not move when the user scrolls back through history.
     */
    val newestKey = state.timeline.rows.lastOrNull()?.key
    LaunchedEffect(newestKey) {
        if (newestKey != null) listState.scrollToItem(0)
    }

    // An explicit jump (the button, or sending a prompt) always wins.
    LaunchedEffect(state.timeline.scrollRequest) {
        if (state.timeline.entries.isNotEmpty()) {
            listState.animateScrollToItem(0)
        }
    }

    /*
     * Whether the newest message is on screen. The list is inverted, so index
     * 0 is the bottom of the screen and this is exact — there is no guessing
     * from offsets or total counts.
     */
    val atNewest by remember {
        derivedStateOf { listState.firstVisibleItemIndex == 0 }
    }

    // Reaching the top pulls the next older page, so a long conversation can be
    // read back to its start rather than stopping at the newest window. The
    // oldest end is the highest index, because the list is inverted.
    val atTop by remember {
        derivedStateOf {
            val visible = listState.layoutInfo.visibleItemsInfo
            val oldest = visible.lastOrNull() ?: return@derivedStateOf false
            oldest.index >= listState.layoutInfo.totalItemsCount - 3 &&
                !state.timeline.loadingOlder
        }
    }
    LaunchedEffect(atTop, state.timeline.olderCursor) {
        if (atTop && state.timeline.olderCursor != null) viewModel.loadOlder()
    }

    Scaffold(
        topBar = {
            TopAppBar(
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Glyphs.Back, contentDescription = "Back to sessions")
                    }
                },
                title = {
                    Text(
                        text = state.timeline.title.ifBlank { "Session" },
                        style = MaterialTheme.typography.titleMedium,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                },
                actions = {
                    ChatOverflowMenu(
                        onRename = { renameOpen = true },
                        onMove = { moveOpen = true },
                        onCompact = viewModel::compactSession,
                        onFork = viewModel::forkSession,
                    )
                    ArtifactsAction(
                        pending = state.artifacts.pendingReviewCount,
                        onClick = {
                            artifactsOpen = true
                            viewModel.refreshArtifacts()
                        },
                    )
                    if (state.timeline.isRunning) {
                        CircularProgressIndicator(
                            modifier = Modifier
                                .padding(end = 16.dp)
                                .size(16.dp),
                            strokeWidth = 2.dp,
                            color = MaterialTheme.extendedColors.brand,
                        )
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = MaterialTheme.colorScheme.surface,
                ),
            )
        },
        bottomBar = {
            Column(modifier = Modifier.navigationBarsPadding().imePadding()) {
                AnimatedVisibility(
                    visible = state.connection != ConnectionStatus.Connected,
                    enter = fadeIn(),
                    exit = fadeOut(),
                ) {
                    ConnectionBanner(status = state.connection, onRetry = viewModel::reconnect)
                }
                AnimatedVisibility(visible = state.error != null, enter = fadeIn(), exit = fadeOut()) {
                    ErrorBanner(
                        message = state.error.orEmpty(),
                        onDismiss = viewModel::dismissError,
                    )
                }
                SubagentChips(
                    subagents = state.subagents,
                    onOpen = onOpenSubagent,
                )
                JobChips(jobs = state.jobs)
                state.outbox.filter { it.status == dev.oi.android.data.chat.OutboxStatus.Failed }.forEach { item ->
                    OutboxRow(
                        item = item,
                        onRetry = { viewModel.retryOutbox(item.id) },
                        onEdit = { viewModel.editOutbox(item.id, item.text) },
                        onDelete = { viewModel.deleteOutbox(item.id) },
                    )
                }
                ChatComposer(
                    value = state.composer.draft,
                    caret = state.composer.caret,
                    onValueChange = viewModel::onDraftChange,
                    onSend = {
                        viewModel.send()
                        viewModel.jumpToBottom()
                    },
                    onStop = viewModel::stop,
                    isRunning = state.timeline.isRunning,
                    enabled = !state.timeline.isLoading,
                    selection = state.composer.selection,
                    selectionLabel = state.selectionLabel(),
                    attachments = state.composer.attachments,
                    onAttach = { filePicker.launch(arrayOf("*/*")) },
                    onDetach = { viewModel.detach(it) },
                    onOpenSelector = { sheetOpen = true },
                    mention = state.mention,
                    onPickMention = viewModel::mentionPicked,
                    delivery = state.composer.delivery,
                    onDeliveryChange = viewModel::setDelivery,
                    onRemoveMention = viewModel::removeMention,
                    onOpenMention = { file -> openFile = FileReference(path = file.relativePath) },
                )
            }
        },
    ) { innerPadding ->
        Box(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
        ) {
            when {
                state.timeline.isLoading -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    CircularProgressIndicator()
                }

                state.timeline.entries.isEmpty() -> StateMessage(
                    title = "Empty session",
                    body = "Send the first instruction and your agent starts working on your machine.",
                    glyph = Glyphs.Sparkle,
                )

                else -> LazyColumn(
                    state = listState,
                    // Inverted: the first item is the bottom of the screen.
                    reverseLayout = true,
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(
                        start = 16.dp,
                        end = 16.dp,
                        top = 12.dp,
                        bottom = 16.dp,
                    ),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    /*
                     * The data is reversed to match the layout: the first item
                     * is the bottom of the screen, so the newest message goes
                     * first and the history runs up from it.
                     */

                    // Questions and permission requests sit at the bottom:
                    // the agent is blocked on them, so they belong where the
                    // user is already looking.
                    items(state.blocking.permissions.asReversed(), key = { "perm-${it.id}" }) { request ->
                        PermissionCard(
                            request = request,
                            onDecide = { decision -> viewModel.answerPermission(request, decision) },
                        )
                    }

                    // A form the agent raised that is *not* a question card
                    // already in the timeline. A `question` tool now renders
                    // from its own tool call, so drawing its form here as well
                    // would put two copies of the same question on screen.
                    state.blocking.forms
                        .firstOrNull { !it.isQuestionCard() }
                        ?.let { form ->
                            item(key = "form-${form.id}") {
                                QuestionCard(
                                    form = form,
                                    onAnswer = { answer -> viewModel.answerForm(form, answer) },
                                )
                            }
                        }

                    // The prompts the server has accepted and not delivered
                    // yet. They sit at the bottom, where the user is looking,
                    // and each one can be withdrawn or steered.
                    items(state.composer.queued, key = { "queued-${it.id}" }) { prompt ->
                        QueuedPromptRow(
                            prompt = prompt,
                            onSteer = { viewModel.steerQueued(prompt) },
                            onCancel = { viewModel.cancelQueued(prompt) },
                        )
                    }

                    items(state.timeline.rows.asReversed(), key = { it.key }) { row ->
                        when (row) {
                            is ChatRow.User -> UserMessage(
                                entry = row.entry,
                                onOpenFile = { openFile = it },
                            )
                            is ChatRow.AssistantRun -> AssistantMessage(
                                entries = row.entries,
                                onToggleReasoning = { messageID, ordinal ->
                                    viewModel.toggleReasoning(messageID, ordinal)
                                },
                                // A question drawn from the tool call is answered
                                // through whichever form is pending for it.
                                questionAnswer = ChatQuestionAnswering(
                                    forms = { state.blocking.forms },
                                    submit = viewModel::answerForm,
                                    dismissQuestion = { form, message -> viewModel.dismissForm(form, message) },
                                ),
                                showUsage = state.showTokenUsage,
                                onOpenFile = { openFile = it },
                            )

                            is ChatRow.Notice -> NoticeMessage(row.entry)
                            is ChatRow.Artifact -> ArtifactChatCard(
                                entry = row.entry,
                                onClick = {
                                    artifactsViewModel.open(row.entry.artifactId)
                                    artifactsOpen = true
                                },
                            )
                        }
                    }
                }
            }

            /*
             * The way back to the newest message. It is shown while the view is
             * away from the bottom, and hidden when the newest message is
             * already on screen — an inverted list makes that a plain check on
             * the first visible index, so it does not flicker.
             */
            AnimatedVisibility(
                visible = !atNewest && state.timeline.entries.isNotEmpty(),
                enter = fadeIn() + scaleIn(initialScale = 0.8f),
                exit = fadeOut() + scaleOut(targetScale = 0.8f),
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .padding(end = 16.dp, bottom = 16.dp),
            ) {
                SmallFloatingActionButton(
                    onClick = { viewModel.jumpToBottom() },
                    shape = CircleShape,
                    containerColor = MaterialTheme.colorScheme.surfaceVariant,
                    contentColor = MaterialTheme.colorScheme.onSurface,
                ) {
                    Icon(
                        imageVector = Glyphs.ArrowDown,
                        contentDescription = "Jump to the newest message",
                        modifier = Modifier.size(18.dp),
                    )
                }
            }
        }
    }

    if (sheetOpen) {
        ChatSelectionSheet(
            catalog = state.composer.catalog,
            selection = state.composer.selection,
            onSelectAgent = viewModel::selectAgent,
            onSelectModel = viewModel::selectModel,
            onSelectEffort = viewModel::selectEffort,
            onDismiss = { sheetOpen = false },
        )
    }

    if (renameOpen) {
        ChatTextDialog(
            title = "Rename session",
            label = "Title",
            initial = state.timeline.title,
            confirm = "Rename",
            onConfirm = {
                viewModel.renameSession(it)
                renameOpen = false
            },
            onDismiss = { renameOpen = false },
        )
    }

    if (moveOpen) {
        ChatTextDialog(
            title = "Move to folder",
            label = "Absolute path",
            initial = directory.orEmpty(),
            confirm = "Move",
            onConfirm = {
                viewModel.moveSession(it)
                moveOpen = false
            },
            onDismiss = { moveOpen = false },
        )
    }

    if (artifactsOpen) {
        ArtifactsScreen(
            viewModel = artifactsViewModel,
            artifacts = state.artifacts,
            onRefreshArtifacts = viewModel::refreshArtifacts,
            onReviewed = viewModel::refreshAfterArtifactReview,
            onBack = { artifactsOpen = false },
        )
    }

    openFile?.let { reference ->
        FileViewerScreen(
            reference = reference,
            directory = directory,
            api = filesApi,
            onBack = { openFile = null },
        )
    }
}

/** `Build · DeepSeek V4.1 Flash` — enough to identify the pair without a wall of text. */
private fun ChatUiState.selectionLabel(): String {
    if (composer.selectionLoading) return "Loading models…"
    val agent = composer.catalog.agent(composer.selection.agentID)?.name
    val model = composer.catalog.model(composer.selection.modelKey)?.name
    return when {
        agent != null && model != null -> "$agent · $model"
        model != null -> model
        agent != null -> agent
        else -> "Choose a model"
    }
}
