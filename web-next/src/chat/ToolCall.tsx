// Tool calls stay collapsed so a busy transcript stays a compact list. The
// open card shows the input, the result and the child session link.

import {
  FilePen,
  FileSearch,
  FileText,
  Globe,
  Search,
  Terminal,
  Wrench,
  Zap,
  type LucideIcon,
} from "lucide-react"
import { useState } from "react"
import { openSubagent } from "../oi/actions"
import type { ToolItem } from "../oi/timeline"
import { CodeBlock } from "./CodeBlock"

interface ToolInput {
  label: string
  text: string
  diff?: boolean
}

/** Icon per tool family. The name badge still carries the exact tool name. */
const TOOL_ICONS: Record<string, LucideIcon> = {
  bash: Terminal,
  bash_output: Terminal,
  bash_kill: Terminal,
  read: FileText,
  write: FilePen,
  edit: FilePen,
  grep: Search,
  glob: FileSearch,
  web_fetch: Globe,
  web_search: Globe,
  tool_search: Search,
  codemode: Zap,
  agent: Wrench,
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

export function ToolCall({ item }: { item: ToolItem }) {
  const input = toolInput(item)
  const running = !item.done
  const resultLabel = running ? "Running" : item.isError ? "Error" : "Result"
  const Icon = TOOL_ICONS[item.name] ?? Wrench
  const [open, setOpen] = useState(false)

  return (
    <details
      className={`oi-tool${item.isError ? " oi-tool--error" : ""}`}
      onToggle={(e) => setOpen(e.currentTarget.open)}
    >
      <summary className="oi-tool__head">
        <span className="oi-chev" aria-hidden="true">
          ›
        </span>
        <Icon className="oi-tool__icon" size={14} aria-hidden="true" />
        <span className="oi-tool__name">{item.name}</span>
        <span className="oi-tool__title">{item.title}</span>
        {running && <span className="oi-spinner" role="status" aria-label="Running" />}
        {!running && item.isError && <span className="oi-tool__status">error</span>}
      </summary>
      {item.activity && running && <p className="oi-tool__activity">{item.activity}</p>}
      {open && (
        <div className="oi-tool__body">
          {input && (
            <div className="oi-tool__section">
              <CodeBlock label={input.label} text={input.text} diff={input.diff} />
            </div>
          )}
          <div className="oi-tool__section">
            <CodeBlock label={resultLabel} text={item.output ?? "…"} error={item.isError} cap />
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
      )}
    </details>
  )
}
