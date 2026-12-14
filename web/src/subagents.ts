// A session's sub-agents as the web client shows them: built from the session's
// stored branch, then kept current from /events. Nothing here asks the server
// for a new shape: a spawn, the `agent` call's result and its report events
// already name the child, the profile, the task and the outcome.

import type { StoredEvent, Update } from "./api"
import { stripTaint } from "./timeline"

export type SubAgentStatus = "running" | "completed" | "cancelled" | "error"

/** One child agent the open session started. */
export interface SubAgent {
  /** The child's session: what "read transcript" opens. */
  child: string
  /** The agent profile name ("explore", "general"). */
  agent: string
  /** The task the parent gave it. */
  task: string
  status: SubAgentStatus
  /** The parent's `agent` tool call, so its result finds this record. */
  call: string
  /** The child's own checkout, when it ran isolated. */
  worktree: string
  /** A progress line while it runs. */
  activity: string
  /** Its final report, once the parent has it. */
  report: string
}

/** Stop reasons that mean the child finished its work (subagent.zig says ok). */
const DONE = new Set(["end_turn", "max_steps", "max_tokens", "stop_sequence"])

/** The chip status a child's stop reason means. */
export function statusFromStop(reason: string, isError = false): SubAgentStatus {
  if (reason === "cancelled") return "cancelled"
  if (DONE.has(reason)) return "completed"
  if (reason) return "error"
  return isError ? "error" : "completed"
}

/**
 * The stop reason a report's footer carries:
 * "[agent explore · end_turn · 1 step · 2s · …]". A child's own turn_end is not
 * stored, so the parent's tool result is the only record of how it ended.
 */
export function footerReason(text: string): string {
  const m = /\[agent [^\]]*? · ([a-z_]+) · /.exec(text)
  return m ? m[1] : ""
}

/** A sub-agent's result without its taint frame and footer: the report alone. */
export function reportOf(text: string): string {
  return stripTaint(text)
    .replace(/\n\[agent [^\]]*\]\s*$/, "")
    .trim()
}

function record(v: any, child: string, status: SubAgentStatus = "running"): SubAgent {
  return {
    child,
    agent: String(v.agent ?? ""),
    task: String(v.description ?? ""),
    status,
    call: String(v.call_id ?? ""),
    worktree: String(v.worktree ?? ""),
    activity: "",
    report: "",
  }
}

function find(list: SubAgent[], pick: (x: SubAgent) => boolean): SubAgent | undefined {
  for (let i = list.length - 1; i >= 0; i--) if (pick(list[i])) return list[i]
}

/** The sub-agents of a stored branch, in the order the session started them. */
export function subagentsFromHistory(path: StoredEvent[]): SubAgent[] {
  const list: SubAgent[] = []
  for (const ev of path) {
    const v = ev.payload ?? {}
    if (ev.kind === "agent_spawn") {
      const child = String(v.child ?? "")
      if (child && !find(list, (x) => x.child === child)) list.push(record(v, child))
      continue
    }
    if (ev.kind === "agent_report") {
      // the background child's own report: it carries the status
      const child = String(v.agent_id ?? "")
      const status = statusFromStop(String(v.status ?? ""))
      const report = String(v.report ?? "")
      const sa = find(list, (x) => x.child === child)
      if (sa) {
        sa.status = status
        sa.report = report
      } else if (child) list.push({ ...record(v, child, status), report })
      continue
    }
    if (ev.kind !== "tool_result") continue
    // a foreground child, or a follow-up on a background one
    const call = String(v.tool_use_id ?? "")
    const sa = find(list, (x) => x.call === call) ?? find(list, (x) => !!v.child && x.child === String(v.child))
    if (!sa) continue
    const content = String(v.content ?? "")
    sa.report = reportOf(content)
    sa.status = statusFromStop(footerReason(content), !!v.is_error)
  }
  return list
}

/** Applies one live update to the open session's list, in place. */
export function applySubAgentUpdate(list: SubAgent[], parentId: string, u: Update): void {
  // The child's own updates arrive with this session as their parent.
  if (u.parent_session_id === parentId) {
    const sa = find(list, (x) => x.child === u.session_id)
    if (u.kind === "agent_start") {
      if (!sa) {
        list.push({ ...record({ agent: u.agent, description: u.text, call_id: u.tool_id }, u.session_id) })
        return
      }
      sa.status = "running"
      sa.activity = ""
      sa.report = ""
      sa.call = u.tool_id || sa.call
      return
    }
    if (!sa) return
    if (u.kind === "agent_status") sa.activity = u.text
    else if (u.kind === "agent_end") {
      sa.status = statusFromStop(u.text, u.is_error)
      sa.activity = ""
    }
    return
  }
  // The parent's own call settles later than agent_end, and carries the report.
  if (u.kind !== "tool_result" || u.session_id !== parentId) return
  const sa = find(list, (x) => x.call === u.tool_id)
  if (!sa) return
  sa.report = reportOf(u.text)
  sa.status = statusFromStop(footerReason(u.text), u.is_error)
}
