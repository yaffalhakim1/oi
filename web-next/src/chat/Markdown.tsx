// Mermaid fences are cut out before MarkDownRenderer so diagrams render
// through MermaidDiagram and the rest keeps OpenUI's default code blocks.

import { MarkDownRenderer } from "@openuidev/react-ui"
import { useMemo } from "react"
import remarkGfm from "remark-gfm"
import { MermaidDiagram } from "./Mermaid"

interface Segment {
  kind: "prose" | "mermaid"
  text: string
}

export function splitMermaid(src: string): Segment[] {
  const out: Segment[] = []
  const lines = src.split("\n")
  let prose: string[] = []
  let diagram: string[] | null = null
  let fence = "`"

  const flushProse = () => {
    if (!prose.length) return
    const text = prose.join("\n")
    if (text.trim()) out.push({ kind: "prose", text })
    prose = []
  }

  for (const line of lines) {
    if (diagram) {
      const close = fence === "`" ? /^ {0,3}`{3,}\s*$/ : /^ {0,3}~{3,}\s*$/
      if (close.test(line)) {
        const text = diagram.join("\n")
        if (text.trim()) out.push({ kind: "mermaid", text })
        diagram = null
      } else {
        diagram.push(line)
      }
      continue
    }
    const open = /^ {0,3}(`{3,}|~{3,})\s*mermaid\s*$/i.exec(line)
    if (open) {
      flushProse()
      fence = open[1][0]
      diagram = []
      continue
    }
    prose.push(line)
  }

  if (diagram) {
    // A fence still streaming has no closing line yet. Show it as a diagram so
    // it renders as soon as the closing fence arrives.
    const text = diagram.join("\n")
    if (text.trim()) out.push({ kind: "mermaid", text })
  }
  flushProse()
  return out
}

export function Markdown({ text, className }: { text: string; className?: string }) {
  const segments = useMemo(() => splitMermaid(text), [text])
  return (
    <div className={className ? `oi-md ${className}` : "oi-md"}>
      {segments.map((seg, i) => {
        if (seg.kind === "mermaid") return <MermaidDiagram key={i} code={seg.text} />
        return (
          <div key={i} className="oi-prose">
            <MarkDownRenderer
              textMarkdown={seg.text}
              options={{ remarkPlugins: [[remarkGfm, { singleTilde: false }]] }}
            />
          </div>
        )
      })}
    </div>
  )
}
