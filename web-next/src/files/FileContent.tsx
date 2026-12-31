// Renders one loaded file in the mode chosen by the preview rules. Markdown
// gets a Preview/Source switch; images and PDFs load directly from their read
// URL with a version value so a watch reload shows the new bytes.

import { useState } from "react"
import { FileText } from "lucide-react"
import { Markdown } from "../chat/Markdown"
import { SourceView } from "./SourceView"
import { formatBytes, typeLabel, type FileKind, type FileReference } from "./reference"

interface FileContentProps {
  reference: FileReference
  probeSize: number | null
  probeMime: string
  mode: "markdown" | "source" | "image" | "pdf" | "summary"
  kind: FileKind
  text?: string
  url?: string
  note?: string
}

function Summary({
  reference,
  kind,
  mime,
  size,
  note,
}: {
  reference: FileReference
  kind: FileKind
  mime: string
  size: number | null
  note?: string
}) {
  return (
    <div className="oi-file-summary">
      <span className="oi-file-summary__icon" aria-hidden="true">
        <FileText size={22} />
      </span>
      <p className="oi-file-summary__name">{reference.name}</p>
      <p className="oi-file-summary__meta">
        {typeLabel(reference.name, kind, mime)}
        {size !== null ? ` · ${formatBytes(size)}` : ""}
      </p>
      {note && <p className="oi-file-summary__note">{note}</p>}
    </div>
  )
}

export function FileContent({ reference, probeSize, probeMime, mode, kind, text, url, note }: FileContentProps) {
  const [view, setView] = useState<"preview" | "source">(reference.line ? "source" : "preview")

  if (mode === "markdown") {
    const body = text ?? ""
    return (
      <div className="oi-file-view">
        <div className="oi-file-view__modes" role="group" aria-label="File view mode">
          <button
            type="button"
            className="oi-file-mode"
            aria-pressed={view === "preview"}
            onClick={() => setView("preview")}
          >
            Preview
          </button>
          <button
            type="button"
            className="oi-file-mode"
            aria-pressed={view === "source"}
            onClick={() => setView("source")}
          >
            Source
          </button>
        </div>
        {view === "source" ? (
          <SourceView text={body} line={reference.line} />
        ) : (
          <Markdown text={body} className="oi-file-markdown" />
        )}
      </div>
    )
  }
  if (mode === "source") return <SourceView text={text ?? ""} line={reference.line} />
  if (mode === "image") {
    return url ? <img className="oi-file-image" src={url} alt={reference.name} /> : null
  }
  if (mode === "pdf") {
    return url ? <iframe className="oi-file-pdf" src={url} title={reference.name} /> : null
  }
  return (
    <Summary
      reference={reference}
      kind={kind}
      mime={probeMime || reference.mime}
      size={probeSize}
      note={note}
    />
  )
}
