// File chips under a user message. Each chip opens that file in the viewer.

import { FileText } from "lucide-react"
import { typeLabel, type FileReference } from "./reference"
import { openFile } from "./viewer-state"

export function FileChips({ files }: { files: FileReference[] }) {
  if (!files.length) return null
  return (
    <div className="oi-user__files">
      {files.map((ref, index) => (
        <button
          key={`${ref.path}:${ref.line ?? 0}:${index}`}
          type="button"
          className="oi-file-chip"
          title={ref.line ? `${ref.path}:${ref.line}` : ref.path}
          onClick={() => openFile(ref)}
        >
          <FileText size={14} aria-hidden="true" className="oi-file-chip__icon" />
          <span className="oi-file-chip__name">
            {ref.name}
            {ref.line ? `:${ref.line}` : ""}
          </span>
          <span className="oi-file-chip__type">{typeLabel(ref.name, ref.kind, ref.mime)}</span>
        </button>
      ))}
    </div>
  )
}
