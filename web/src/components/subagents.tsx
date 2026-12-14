// The open session's sub-agents as small chips at the top left of the composer:
// one chip per child with its status mark and colour, and a detail popover with
// the report and the way to its transcript. Everything shown here comes from the
// session path and the event stream.

import { createMemo, createSignal, For, Show } from "solid-js"
import { openSubagent, state } from "../state"
import type { SubAgent, SubAgentStatus } from "../subagents"
import { CloseIcon } from "./icons"
import { Report } from "./report"

/** More chips than this hide behind a count, so the composer keeps one line. */
const SHOWN = 3

const words: Record<SubAgentStatus, string> = {
  running: "running",
  completed: "completed",
  cancelled: "cancelled",
  error: "error",
}

/**
 * The status mark, as the terminal uses it: a filled dot for completed, a
 * hollow circle for cancelled, a diamond for error, a pulsing dot while running.
 */
function StatusMark(props: { status: SubAgentStatus }) {
  return <span class={["subagent-mark", props.status]} aria-hidden="true" />
}

function StatusWord(props: { status: SubAgentStatus }) {
  return <span class={["subagent-status", props.status]}>{words[props.status]}</span>
}

/** How a screen reader hears one chip: profile, status, task. */
function chipLabel(sa: SubAgent): string {
  return `${sa.agent || "sub-agent"}, ${words[sa.status]}, ${sa.task || "no task"}`
}

export function Subagents() {
  // While a session loads, the list still holds the previous session's chips.
  // Only live children get a chip: a finished one is in the transcript as its
  // report, and a row of old chips would sit there for the rest of the session.
  const list = () => (state.current?.loading ? [] : state.subagents.filter((x) => x.status === "running"))
  const [expanded, setExpanded] = createSignal(false)
  const [selected, setSelected] = createSignal("")
  const shown = () => (expanded() || list().length <= SHOWN ? list() : list().slice(0, SHOWN))
  const hidden = () => list().length - shown().length
  const detail = createMemo(() => list().find((x) => x.child === selected()))

  return (
    <Show when={list().length > 0}>
      <section
        class="subagents"
        aria-label="Sub-agents"
        onKeyDown={(e) => {
          if (e.key === "Escape" && detail()) {
            e.stopPropagation()
            setSelected("")
          }
        }}
      >
        <div class="subagents-inner">
          <div class="subagents-chips">
            <For each={shown()}>
              {(sa) => (
                <button
                  type="button"
                  class={["subagent-chip", { selected: selected() === sa.child }]}
                  aria-pressed={selected() === sa.child ? "true" : "false"}
                  aria-label={chipLabel(sa)}
                  title={sa.task}
                  onClick={() => setSelected(selected() === sa.child ? "" : sa.child)}
                >
                  <StatusMark status={sa.status} />
                  <span class="subagent-name">{sa.agent || "agent"}</span>
                </button>
              )}
            </For>
            <Show when={hidden() > 0}>
              <button
                type="button"
                class="subagent-chip subagent-more"
                aria-expanded="false"
                aria-label={`Show ${hidden()} more sub-agents`}
                onClick={() => setExpanded(true)}
              >
                +{hidden()}
              </button>
            </Show>
            <Show when={expanded() && list().length > SHOWN}>
              <button
                type="button"
                class="subagent-chip subagent-more"
                aria-expanded="true"
                aria-label="Show fewer sub-agents"
                onClick={() => setExpanded(false)}
              >
                &minus;
              </button>
            </Show>
          </div>
          <Show when={detail()}>{(sa) => <Detail sa={sa()} onClose={() => setSelected("")} />}</Show>
        </div>
      </section>
    </Show>
  )
}

function Detail(props: { sa: SubAgent; onClose: () => void }) {
  const missing = () => (props.sa.status === "running" ? "It is still working. Its report arrives when it ends." : "No report was recorded.")
  return (
    <div class="subagent-detail" role="group" aria-label={`${props.sa.agent || "sub-agent"} details`}>
      <div class="subagent-detail-head">
        <StatusMark status={props.sa.status} />
        <span class="subagent-detail-name">{props.sa.agent || "agent"}</span>
        <StatusWord status={props.sa.status} />
        <button type="button" class="btn btn-icon btn-quiet subagent-close" aria-label="Close the sub-agent details" onClick={() => props.onClose()}>
          <CloseIcon />
        </button>
      </div>
      <Show when={props.sa.task}>
        <p class="subagent-task">{props.sa.task}</p>
      </Show>
      <Show when={props.sa.worktree}>
        <p class="subagent-note mono">worktree {props.sa.worktree}</p>
      </Show>
      <Show when={props.sa.activity}>
        <p class="subagent-note mono">{props.sa.activity}</p>
      </Show>
      <Show when={props.sa.report} fallback={<p class="note">{missing()}</p>}>
        <div class="subagent-report" aria-label="Report">
          <Report text={props.sa.report} />
        </div>
      </Show>
      <div class="subagent-actions">
        <button type="button" class="btn" onClick={() => void openSubagent(props.sa.child)}>
          Read transcript
        </button>
      </div>
    </div>
  )
}
