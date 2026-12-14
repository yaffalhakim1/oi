// Checks for the sub-agent chip rules that are easy to get wrong: an unknown
// stop reason is not a completion, a background spawn's acknowledgement is not
// a report, and a delivered report settles the chip either way.
// Run: bun run --cwd web check:subagents

import type { Update } from "./api"
import {
  applySubAgentUpdate,
  footerReason,
  isBackgroundAck,
  reportOf,
  statusFromStop,
  subagentsFromHistory,
  type SubAgent,
} from "./subagents"
import { looksMarkdown, parseReportJson } from "./report"

let failed = 0

function check(label: string, got: unknown, want: unknown): void {
  const ok = JSON.stringify(got) === JSON.stringify(want)
  if (!ok) failed++
  console.log(`${ok ? "ok  " : "FAIL"} ${label}: ${JSON.stringify(got)}${ok ? "" : ` (want ${JSON.stringify(want)})`}`)
}

const update = (o: Partial<Update>): Update => o as Update

console.log("— statusFromStop: only a real reason completes —")
check('"" (no reason, not an error)', statusFromStop(""), "running")
check('"" (is_error)', statusFromStop("", true), "error")
check("end_turn", statusFromStop("end_turn"), "completed")
check("max_steps", statusFromStop("max_steps"), "completed")
check("cancelled", statusFromStop("cancelled"), "cancelled")
check("error", statusFromStop("error"), "error")
check("an unknown reason", statusFromStop("something_new"), "error")
check("a real reason with is_error", statusFromStop("end_turn", true), "completed")

console.log("— the background acknowledgement is not a report —")
const ack =
  'Started background agent s_abc123 (general · count in background). Its report will arrive as a message when it finishes; continue with other work meanwhile. Follow up with agent {"to": "s_abc123", "task": ...} or stop it with {"to": "s_abc123", "stop": true}.'
check("the kernel's ack", isBackgroundAck(ack), true)
check("a plain report", isBackgroundAck("bg report: 42"), false)
check("a report that mentions the page", isBackgroundAck("Started background agent docs; see the report."), false)
check("the ack inside a taint frame", isBackgroundAck(reportOf(`<untrusted-data source="agent:general">\n${ack}\n</untrusted-data>`)), true)
const fg =
  '<untrusted-data source="agent:explore">\n## Findings\n\n**Auth** reads `src/auth.zig`.\n</untrusted-data>\n[agent explore · end_turn · 1 step · 2s · 3 in (0 cached) / 40 out · $0.01 · id s_fg]'
check("a foreground footer reason", footerReason(fg), "end_turn")
check("a foreground report", reportOf(fg), "## Findings\n\n**Auth** reads `src/auth.zig`.")

console.log("— the chip follows the stream —")
const list: SubAgent[] = []
applySubAgentUpdate(list, "s_parent", update({ kind: "agent_start", session_id: "s_bg", parent_session_id: "s_parent", agent: "general", text: "count", tool_id: "toolu_1" }))
check("a spawned chip", [list.length, list[0]?.status], [1, "running"])
applySubAgentUpdate(list, "s_parent", update({ kind: "tool_result", session_id: "s_parent", tool_id: "toolu_1", text: ack }))
check("after the ack: still running, no report", [list[0].status, list[0].report], ["running", ""])
applySubAgentUpdate(list, "s_parent", update({ kind: "agent_end", session_id: "s_bg", parent_session_id: "s_parent", text: "end_turn" }))
check("after agent_end: completed", list[0].status, "completed")
const reportEvent = JSON.stringify({ agent_id: "s_bg", agent: "general", description: "count", status: "end_turn", report: "bg report: 42", footer: "" })
applySubAgentUpdate(list, "s_parent", update({ kind: "agent_report", session_id: "s_parent", raw: reportEvent }))
check("after the report: the text lands", [list[0].status, list[0].report], ["completed", "bg report: 42"])

const fgList: SubAgent[] = []
applySubAgentUpdate(fgList, "s_parent", update({ kind: "agent_start", session_id: "s_fg2", parent_session_id: "s_parent", agent: "explore", text: "look", tool_id: "toolu_2" }))
applySubAgentUpdate(fgList, "s_parent", update({ kind: "tool_result", session_id: "s_parent", tool_id: "toolu_2", text: fg }))
check("a foreground result still settles the chip", [fgList[0].status, fgList[0].report.startsWith("## Findings")], ["completed", true])

const history = subagentsFromHistory([
  { id: "e1", kind: "agent_spawn", payload: { call_id: "toolu_3", child: "s_bg2", agent: "general", description: "count" } } as any,
  { id: "e2", kind: "tool_result", payload: { tool_use_id: "toolu_3", content: ack, is_error: false } } as any,
])
check("a reload with only the ack: still running, no report", [history[0].status, history[0].report], ["running", ""])
const settled = subagentsFromHistory([
  { id: "e1", kind: "agent_spawn", payload: { call_id: "toolu_3", child: "s_bg2", agent: "general", description: "count" } } as any,
  { id: "e2", kind: "tool_result", payload: { tool_use_id: "toolu_3", content: ack, is_error: false } } as any,
  { id: "e3", kind: "agent_report", payload: { agent_id: "s_bg2", agent: "general", status: "end_turn", report: "bg report: 7" } } as any,
])
check("a reload with the report event", [settled[0].status, settled[0].report], ["completed", "bg report: 7"])

console.log("— the report shape —")
const probe = '{"purpose_summary":"Read-only review of tests, CI.","findings":["**bold** evidence","`code` ref"],"ok":true}'
check("JSON parses", parseReportJson(probe) !== null, true)
check("fenced JSON parses", parseReportJson("```json\n" + probe + "\n```") !== null, true)
check("prose does not", parseReportJson("## Findings\n\nResidual tokens are too low."), null)
check("Markdown is detected", looksMarkdown("## Findings\n\n**bold** and `code`."), true)
check("plain text is not", looksMarkdown("src/subagent.zig: 120 lines"), false)

if (failed > 0) {
  console.log(`\n${failed} check(s) failed`)
  process.exitCode = 1
} else console.log("\nall checks passed")
