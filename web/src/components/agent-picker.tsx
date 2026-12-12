import { Menu, MenuContent, MenuItem, MenuTrigger } from "@ui-sdk/solid/menu"
import { For, Show } from "solid-js"
import { chooseAgent, chosenAgent, state } from "../state"
import { DownIcon } from "./icons"

/**
 * The agent this prompt runs as. Picking one sends its profile with the prompt:
 * its instructions join the system prompt, and its permission mode and tool
 * list bound what the turn may do. "Default" runs with the root prompt.
 */
export function AgentPicker(props: { sessionId: string }) {
  const value = () => chosenAgent(props.sessionId)
  const label = () => value() || "Default"
  return (
    <Menu
      onAction={(v) => {
        chooseAgent(props.sessionId, String(v) === "\u0000default" ? "" : String(v))
      }}
    >
      <MenuTrigger class="btn agent-btn" aria-label={`Agent: ${label()}`} title="Agent for this prompt">
        <span>{label()}</span>
        <DownIcon class="icon chev" />
      </MenuTrigger>
      <MenuContent class="popup" side="top" align="start">
        <MenuItem class="popup-item" value="\u0000default">
          <span class="popup-sub">Default</span>
        </MenuItem>
        <Show when={state.agents.length} fallback={<p class="popup-empty">No agent profiles</p>}>
          <For each={state.agents}>
            {(a) => (
              <MenuItem class="popup-item" value={a.name}>
                <span>{a.name}</span>
                <span class="popup-sub">{a.description}</span>
              </MenuItem>
            )}
          </For>
        </Show>
      </MenuContent>
    </Menu>
  )
}
