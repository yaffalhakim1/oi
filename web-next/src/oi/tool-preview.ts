// Tool summaries for the transcript. Kept apart from the timeline reducer so
// the reducer stays small enough to read in one pass.

function firstLine(s: string, max = 200): string {
  const line = (s ?? "").split("\n", 1)[0]
  return line.length > max ? `${line.slice(0, max)}…` : line
}

/** The one-line summary oi shows for a tool call (dispatch.preview). */
export function toolPreview(name: string, input: any): string {
  const i = input ?? {}
  switch (name) {
    case "read":
    case "write":
    case "edit":
      return i.path ?? ""
    case "bash":
      return firstLine(i.command ?? "")
    case "grep":
      return `${i.pattern ?? ""}${i.path ? ` in ${i.path}` : ""}`
    case "glob":
      return i.pattern ?? ""
    case "web_fetch":
      return i.url ?? ""
    case "web_search":
    case "tool_search":
      return i.query ?? ""
    case "bash_output":
    case "bash_kill":
      return i.id ?? ""
    case "codemode":
      return firstLine(i.code ?? "")
    case "question": {
      const first = Array.isArray(i.questions) ? i.questions[0] : null
      return first ? firstLine(first.question || first.header || "") : ""
    }
    case "agent":
      if (i.to) return `→ ${i.to}${i.stop ? " (stop)" : ""}`
      return `${i.type ?? "general"}${i.background ? " (background)" : ""} · ${i.description || firstLine(i.task ?? "", 80)}`
    default:
      return firstLine(JSON.stringify(i))
  }
}
