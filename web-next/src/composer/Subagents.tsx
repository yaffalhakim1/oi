// The open session's live sub-agents: small chips above the composer. Clicking a
// chip opens the child's transcript. A finished child is already in the
// transcript as its report, so only running children get a chip.

import { useState } from "react"
import { openSubagent } from "../oi/actions"
import { useOi } from "../oi/store"
import type { SubAgent, SubAgentStatus } from "../oi/subagents"

/** More chips than this hide behind a count, so the composer keeps one line. */
const SHOWN = 3

const WORDS: Record<SubAgentStatus, string> = {
  running: "running",
  completed: "completed",
  cancelled: "cancelled",
  error: "error",
}

function chipLabel(sa: SubAgent): string {
  return `${sa.agent || "sub-agent"}, ${WORDS[sa.status]}, ${sa.task || "no task"}`
}

export function Subagents() {
  const loading = useOi((s) => !!s.current?.loading)
  const list = useOi((s) => s.subagents)
  const [expanded, setExpanded] = useState(false)
  // While a session loads the list still holds the previous session's chips.
  const live = loading ? [] : list.filter((x) => x.status === "running")
  if (live.length === 0) return null
  const shown = expanded || live.length <= SHOWN ? live : live.slice(0, SHOWN)
  const hidden = live.length - shown.length

  return (
    <section className="oi-subagents" aria-label="Sub-agents">
      {shown.map((sa) => (
        <button
          type="button"
          className="oi-chip oi-chip--subagent"
          key={sa.child}
          aria-label={chipLabel(sa)}
          title={sa.task ? `${WORDS[sa.status]} · ${sa.task}` : WORDS[sa.status]}
          onClick={() => openSubagent(sa.child)}
        >
          <span className={`oi-chip-dot oi-chip-dot--${sa.status}`} aria-hidden />
          <span className="oi-chip__name">{sa.agent || "agent"}</span>
          <span className="oi-chip__meta">{WORDS[sa.status]}</span>
        </button>
      ))}
      {hidden > 0 && (
        <button
          type="button"
          className="oi-chip oi-chip--subagent"
          aria-label={`Show ${hidden} more sub-agents`}
          onClick={() => setExpanded(true)}
        >
          +{hidden}
        </button>
      )}
      {expanded && live.length > SHOWN && (
        <button
          type="button"
          className="oi-chip oi-chip--subagent"
          aria-label="Show fewer sub-agents"
          onClick={() => setExpanded(false)}
        >
          −
        </button>
      )}
    </section>
  )
}
