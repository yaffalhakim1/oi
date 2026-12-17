// Tool calls stay collapsed so a busy transcript stays a compact list. The
// open card shows the input, the result and the child session link.

import { openSubagent } from "../oi/actions"
import type { ToolItem } from "../oi/timeline"

interface ToolInput {
  label: string
  text: string
  diff?: boolean
}

function toolInput(item: ToolItem): ToolInput | null {
  const i = item.input ?? {}
  switch (item.name) {
    case "bash":
      return { label: "command", text: i.command ?? "" }
    case "write":
      return { label: i.path ?? "content", text: i.content ?? "" }
    case "edit": {
      const old = String(i.old_string ?? "")
        .split("\n")
        .map((l) => `-${l}`)
      const neu = String(i.new_string ?? "")
        .split("\n")
        .map((l) => `+${l}`)
      return { label: i.path ?? "edit", text: [...old, ...neu].join("\n"), diff: true }
    }
    case "codemode":
      return { label: "code", text: i.code ?? "" }
    case "agent":
      return { label: "task", text: i.task ?? i.message ?? "" }
    case "read":
    case "glob":
    case "grep":
    case "web_fetch":
    case "web_search":
      return null
    default:
      return Object.keys(i).length ? { label: "input", text: JSON.stringify(i, null, 2) } : null
  }
}

export function Diff({ text }: { text: string }) {
  const lines = text.replace(/\n$/, "").split("\n")
  return (
    <pre className="oi-code oi-diff">
      {lines.map((line, i) => {
        const tone =
          line.startsWith("+") && !line.startsWith("+++")
            ? " oi-diff__add"
            : line.startsWith("-") && !line.startsWith("---")
              ? " oi-diff__del"
              : line.startsWith("@@")
                ? " oi-diff__hunk"
                : ""
        return (
          <span key={i} className={`oi-diff__line${tone}`}>
            {line || " "}
          </span>
        )
      })}
    </pre>
  )
}

export function ToolCall({ item }: { item: ToolItem }) {
  const input = toolInput(item)
  const running = !item.done
  const resultLabel = running ? "running" : item.isError ? "error" : "result"

  return (
    <details className={`oi-tool${item.isError ? " oi-tool--error" : ""}`}>
      <summary className="oi-tool__head">
        <span className="oi-chev" aria-hidden="true">
          ›
        </span>
        <span className="oi-tool__name">{item.name}</span>
        <span className="oi-tool__title">{item.title}</span>
        {running && <span className="oi-spinner" role="status" aria-label="Running" />}
        {!running && item.isError && <span className="oi-tool__status">error</span>}
      </summary>
      {item.activity && running && <p className="oi-tool__activity">{item.activity}</p>}
      <div className="oi-tool__body">
        {input && (
          <div className="oi-tool__section">
            <span className="oi-label">{input.label}</span>
            {input.diff ? <Diff text={input.text} /> : <pre className="oi-code">{input.text}</pre>}
          </div>
        )}
        <div className="oi-tool__section">
          <span className="oi-label">{resultLabel}</span>
          <pre className={`oi-code${item.isError ? " oi-code--error" : ""}`}>{item.output ?? "…"}</pre>
        </div>
        {item.child && (
          <div className="oi-tool__section oi-tool__section--link">
            <a
              href={`/s/${encodeURIComponent(item.child)}`}
              className="oi-link"
              onClick={(e) => {
                e.preventDefault()
                if (item.child) openSubagent(item.child)
              }}
            >
              Open the sub-agent's session
            </a>
          </div>
        )}
      </div>
    </details>
  )
}
