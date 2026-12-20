package dev.oi.android.ui.chat

import dev.oi.android.data.remote.OpenCodeApi
import dev.oi.android.data.remote.switchAgentOnServer
import dev.oi.android.data.remote.switchModelOnServer
import dev.oi.android.data.remote.switchAgentOnServer
import dev.oi.android.data.remote.switchModelOnServer

/**
 * Who answers this, and telling the server when that changes.
 *
 * A session records the agent and model it was last using, so opening a
 * session should show those rather than a global default — the same choice
 * the desktop client would make. The change is pushed to the server, so it
 * persists and the desktop client sees it too.
 */
class ChatSelectionController(
    private val sessionID: String,
    private val api: OpenCodeApi,
    private val sessionAgent: String?,
    private val sessionModelKey: String?,
) {

    /**
     * The catalog of agents and models, and the selection to open with.
     *
     * A session's own agent or model is used when the catalog still has it;
     * when the server no longer offers it, the default is used instead.
     */
    suspend fun load(): Pair<ChatCatalog, ChatSelection> {
        val catalog = ChatCatalog(api.agents(), api.models())

        val agentID = sessionAgent?.takeIf { id -> catalog.agent(id) != null }
            ?: catalog.primaryAgents.firstOrNull()?.id
        val model = sessionModelKey?.let(catalog::model)
            ?: api.currentModelKey?.let(catalog::model)
            ?: catalog.defaultSelection().modelKey?.let(catalog::model)
        val modelKey = model?.key
        val variant = model?.let { current ->
            val currentEffort = api.currentEffortKey
            if (current.key == api.currentModelKey && currentEffort != null &&
                catalog.efforts(current.key).any { it.id == currentEffort }
            ) {
                currentEffort
            } else {
                catalog.defaultEffort(current.key)
            }
        }
        if (agentID != null) api.switchAgent(sessionID, agentID)
        if (model != null) api.switchModel(sessionID, model.providerID, model.modelID, variant)

        return catalog to ChatSelection(agentID, modelKey, variant)
    }

    /** Switches the agent for later provider turns. */
    suspend fun switchAgent(agentID: String) {
        api.switchAgent(sessionID, agentID)
        runCatching { api.switchAgentOnServer(sessionID, agentID) }
    }

    /**
     * Switches the model for later provider turns.
     *
     * [variant] is the model's reasoning effort; the server treats an absent
     * variant as the model's default.
     */
    suspend fun switchModel(providerID: String, modelID: String, variant: String?) {
        api.switchModel(sessionID, providerID, modelID, variant)
        runCatching { api.switchModelOnServer(sessionID, "$providerID/$modelID", variant) }
    }
}
