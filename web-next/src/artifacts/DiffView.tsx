// Line-based views for diff artifacts and Markdown source mode. Both accept
// optional line selection so the user can anchor a comment to a line or range.

import type { KeyboardEvent } from "react"

export interface LineSelection {
  start: number
  end: number
}

interface LineProps {
  selectable?: boolean
  selection?: LineSelection | null
  onPick?: (line: number) => void
}

function isSelected(n: number, selection?: LineSelection | null): boolean {
  return !!selection && n >= selection.start && n <= selection.end
}

function lineProps(n: number, p: LineProps) {
  if (!p.selectable) return {}
  return {
    role: "button" as const,
    tabIndex: 0,
    "aria-pressed": isSelected(n, p.selection),
    onClick: () => p.onPick?.(n),
    onKeyDown: (e: KeyboardEvent) => {
      if (e.key === "Enter" || e.key === " ") {
        e.preventDefault()
        p.onPick?.(n)
      }
    },
  }
}

function diffKind(line: string): string {
  if (line.startsWith("@@")) return "oi-artifact-diff__line--hunk"
  if (line.startsWith("+") && !line.startsWith("+++")) return "oi-artifact-diff__line--add"
  if (line.startsWith("-") && !line.startsWith("---")) return "oi-artifact-diff__line--del"
  return ""
}

export function DiffView({ text, ...p }: { text: string } & LineProps) {
  const lines = text.replace(/\n$/, "").split("\n")
  return (
    <pre className={`oi-artifact-diff${p.selectable ? " oi-artifact-diff--selectable" : ""}`}>
      {lines.map((line, i) => {
        const n = i + 1
        const classes = ["oi-artifact-diff__line", diffKind(line), isSelected(n, p.selection) ? "is-selected" : ""]
        return (
          <span key={n} className={classes.filter(Boolean).join(" ")} {...lineProps(n, p)}>
            <span className="oi-artifact-line-no" aria-hidden="true">
              {n}
            </span>
            <span className="oi-artifact-diff__text">{line || " "}</span>
          </span>
        )
      })}
    </pre>
  )
}

export function SourceLines({ text, ...p }: { text: string } & LineProps) {
  const lines = text.replace(/\n$/, "").split("\n")
  return (
    <pre className={`oi-artifact-source${p.selectable ? " oi-artifact-source--selectable" : ""}`}>
      {lines.map((line, i) => {
        const n = i + 1
        const classes = ["oi-artifact-source__line", isSelected(n, p.selection) ? "is-selected" : ""]
        return (
          <span key={n} className={classes.filter(Boolean).join(" ")} {...lineProps(n, p)}>
            <span className="oi-artifact-line-no" aria-hidden="true">
              {n}
            </span>
            <span className="oi-artifact-source__text">{line || " "}</span>
          </span>
        )
      })}
    </pre>
  )
}
