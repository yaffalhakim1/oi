// A session's sub-agents as the web client shows them: built from the session's
// stored branch, then kept current from /events. Nothing here asks the server
// for a new shape: a spawn, the `agent` call's result and its report events
// already name the child, the profile, the task and the outcome.
//
// A background child does not return its report to the parent's tool call: that
// call settles at once with an acknowledgement ("Started background agent s_…").
// The report comes later, as an `agent_report` event on the parent's branch,
// so the acknowledgement must never settle the chip.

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

/**
 * The chip status a child's stop reason means. Only `agent_end` or a delivered
 * report settles a chip: an empty reason means the child is still working, and a
 * background spawn's tool result carries no footer at all.
 */
export function statusFromStop(reason: string, isError = false): SubAgentStatus {
  if (reason === "cancelled") return "cancelled"
  if (DONE.has(reason)) return "completed"
  if (reason || isError) return "error"
  return "running"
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

/**
 * The parent's tool result for a background spawn (subagent.zig's ack): the
 * child has started but has not reported, so the chip stays running.
 */
const BACKGROUND_ACK = /^Started background agent \S+ \(/

export function isBackgroundAck(text: string): boolean {
  return BACKGROUND_ACK.test(text) && text.includes("Its report will arrive as a message when it finishes")
}

/**
 * Settles a chip with a report that arrived. The arrival itself completes the
 * child: a report with no stop reason of its own is still a finished report.
 */
function applyReport(sa: SubAgent, report: string, reason: string, isError = false): void {
  if (report) sa.report = report
  const status = statusFromStop(reason, isError)
  sa.status = status === "running" ? "completed" : status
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

/** Applies one `agent_report` payload (subagent.zig: agent_id, status, report). */
function applyReportEvent(list: SubAgent[], v: any): void {
  const child = String(v.agent_id ?? "")
  if (!child) return
  const sa = find(list, (x) => x.child === child)
  if (sa) {
    applyReport(sa, String(v.report ?? ""), String(v.status ?? ""))
    return
  }
  // the spawn event is not in this branch (a report from an earlier branch head)
  const fresh = record({ agent: v.agent, description: v.description }, child)
  applyReport(fresh, String(v.report ?? ""), String(v.status ?? ""))
  list.push(fresh)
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
      applyReportEvent(list, v)
      continue
    }
    if (ev.kind !== "tool_result") continue
    // a foreground child, or the acknowledgement of a background one
    const call = String(v.tool_use_id ?? "")
    const sa = find(list, (x) => x.call === call) ?? find(list, (x) => !!v.child && x.child === String(v.child))
    if (!sa) continue
    const content = String(v.content ?? "")
    if (isBackgroundAck(reportOf(content))) continue
    applyReport(sa, reportOf(content), footerReason(content), !!v.is_error)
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
  // A finished background child reports on the parent's own session. The /events
  // stream does not forward this kind today (a branch reload brings it through
  // subagentsFromHistory); the fields are the kernel's, so both paths agree.
  if (u.kind === "agent_report" && u.session_id === parentId) {
    let payload: any = {}
    try {
      payload = JSON.parse(u.raw || "{}")
    } catch {
      return
    }
    applyReportEvent(list, payload)
    return
  }
  // The parent's own call settles later than agent_end, and carries the report
  // for a foreground child. A background spawn's result is only the greeting.
  if (u.kind !== "tool_result" || u.session_id !== parentId) return
  const sa = find(list, (x) => x.call === u.tool_id)
  if (!sa) return
  const report = reportOf(u.text)
  if (isBackgroundAck(report)) {
    sa.status = "running"
    sa.activity = ""
    return
  }
  applyReport(sa, report, footerReason(u.text), u.is_error)
}

function isJsonContainer(v: unknown): v is Record<string, unknown> | unknown[] {
  return v !== null && typeof v === "object"
}

/**
 * The report as JSON, when it is JSON: a child asked for an `output_schema`
 * answers with one object, sometimes fenced. Returns null for prose reports.
 */
export function parseReportJson(text: string): unknown | null {
  let t = text.trim()
  const fence = /^```[A-Za-z0-9_-]*\n([\s\S]*?)\n```$/.exec(t)
  if (fence) t = fence[1].trim()
  if (!t.startsWith("{") && !t.startsWith("[")) return null
  try {
    const v: unknown = JSON.parse(t)
    return isJsonContainer(v) ? v : null
  } catch {
    return null
  }
}

const MARKDOWN_BLOCK = /(^|\n)\s{0,3}(#{1,6}\s|[-*+]\s|\d+[.)]\s|>\s|```|\|)/
const MARKDOWN_INLINE = /\*\*[^*\n]+\*\*|`[^`\n]+`|\[[^\]\n]+\]\([^)\s]+\)|~~[^~\n]+~~/

/** True when the text uses Markdown syntax, so the popover can render it as prose. */
export function looksMarkdown(text: string): boolean {
  return MARKDOWN_BLOCK.test(text) || MARKDOWN_INLINE.test(text)
}
