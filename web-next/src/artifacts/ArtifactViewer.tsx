// The artifact viewer: header, version switch, content renderer, comments and
// review actions. The content comes from the store, fetched by useArtifacts.

import { useEffect, useState } from "react"
import { Markdown } from "../chat/Markdown"
import { MermaidDiagram } from "../chat/Mermaid"
import type { Artifact } from "../oi/api"
import { useOi, type ArtifactContentState } from "../oi/store"
import { Comments, type CommentSelection } from "./Comments"
import { DiffView, SourceLines, type LineSelection } from "./DiffView"
import { HtmlFrame } from "./HtmlFrame"
import { isMarkdownKind, kindLabel, statusLabel, statusTone } from "./labels"
import { reviewArtifact, selectVersion } from "./useArtifacts"

function ViewerHead({
  artifact,
  version,
  versions,
  summary,
}: {
  artifact: Artifact
  version: number
  versions: { version: number }[]
  summary: string
}) {
  const openComments = artifact.unsubmitted_comments
  return (
    <div className="oi-artifact-view__head">
      <div className="oi-artifact-view__title-row">
        <span className="oi-artifact-kind">{kindLabel(artifact.kind)}</span>
        <h2 className="oi-artifact-view__title">{artifact.title || "Untitled artifact"}</h2>
        <span className={`oi-artifact-status oi-artifact-status--${statusTone(artifact.status)}`}>
          {statusLabel(artifact.status)}
        </span>
      </div>
      <div className="oi-artifact-view__meta">
        <span>v{version}</span>
        {version !== artifact.current_version && <span>current v{artifact.current_version}</span>}
        {openComments > 0 && (
          <span>
            {openComments} open comment{openComments === 1 ? "" : "s"}
          </span>
        )}
        {versions.length > 1 && (
          <select
            className="oi-artifact-version-select"
            value={version}
            aria-label="Artifact version"
            onChange={(e) => selectVersion(Number(e.target.value))}
          >
            {versions.map((v) => (
              <option key={v.version} value={v.version}>
                v{v.version}
                {v.version === artifact.current_version ? " (current)" : ""}
              </option>
            ))}
          </select>
        )}
      </div>
      {summary && <p className="oi-artifact-view__summary">{summary}</p>}
    </div>
  )
}

function ArtifactBody({
  artifact,
  version,
  content,
  lineMode,
  selection,
  onPick,
}: {
  artifact: Artifact
  version: number
  content: ArtifactContentState | null
  lineMode: boolean
  selection: LineSelection | null
  onPick: (line: number) => void
}) {
  const current = content
  if (!current || current.version !== version || current.loading) {
    return (
      <div className="oi-artifact-view__loading" role="status">
        <span className="oi-spinner" aria-hidden="true" />
        <span>Loading content…</span>
      </div>
    )
  }
  if (current.error) return <p className="oi-note oi-note--error">{current.error}</p>
  if (artifact.kind === "image") {
    return current.url ? (
      <img className="oi-artifact-image" src={current.url} alt={artifact.title || "Artifact image"} />
    ) : (
      <p className="oi-note">The image is empty.</p>
    )
  }
  if (artifact.kind === "html") return <HtmlFrame html={current.text} />
  if (artifact.kind === "diagram") return <MermaidDiagram code={current.text} />
  if (artifact.kind === "diff") {
    return <DiffView text={current.text} selectable={lineMode} selection={selection} onPick={onPick} />
  }
  if (lineMode) return <SourceLines text={current.text} selectable selection={selection} onPick={onPick} />
  return <Markdown text={current.text} />
}

function ReviewActions({ artifact, version }: { artifact: Artifact; version: number }) {
  const [busy, setBusy] = useState(false)
  const [asking, setAsking] = useState(false)
  const [note, setNote] = useState("")
  const reviewable = artifact.status === "pending_review" && version === artifact.current_version

  if (!reviewable) {
    return (
      <section className="oi-artifact-review" aria-label="Review">
        <span className="oi-label">Status</span>
        <span className={`oi-artifact-status oi-artifact-status--${statusTone(artifact.status)}`}>
          {statusLabel(artifact.status)}
        </span>
      </section>
    )
  }

  const send = async (decision: "approve" | "reject") => {
    setBusy(true)
    const ok = await reviewArtifact(decision, note)
    setBusy(false)
    if (ok) {
      setAsking(false)
      setNote("")
    }
  }

  return (
    <section className="oi-artifact-review" aria-label="Review">
      <p className="oi-artifact-review__hint">This version is waiting for review. The session resumes after your decision.</p>
      {asking && (
        <textarea
          className="oi-artifact-review__note"
          rows={2}
          value={note}
          autoFocus
          onChange={(e) => setNote(e.target.value)}
          placeholder="Optional note for the agent"
          aria-label="Review note"
        />
      )}
      <div className="oi-artifact-review__actions">
        {asking && (
          <button type="button" className="oi-text-btn" disabled={busy} onClick={() => setAsking(false)}>
            Cancel
          </button>
        )}
        <button
          type="button"
          className="oi-btn"
          disabled={busy}
          onClick={() => (asking ? void send("reject") : setAsking(true))}
        >
          {asking ? (busy ? "Sending…" : "Send request changes") : "Request changes"}
        </button>
        <button
          type="button"
          className="oi-btn oi-btn--primary"
          disabled={busy}
          onClick={() => void send("approve")}
        >
          {busy && !asking ? "Sending…" : "Approve and continue"}
        </button>
      </div>
    </section>
  )
}

export function ArtifactViewer({ artifact }: { artifact: Artifact }) {
  const versions = useOi((s) => s.artifacts.versions)
  const version = useOi((s) => s.artifacts.version)
  const comments = useOi((s) => s.artifacts.comments)
  const content = useOi((s) => s.artifacts.content)
  const openId = useOi((s) => s.artifacts.openId)
  const error = useOi((s) => s.artifacts.error)
  const [lineMode, setLineMode] = useState(false)
  const [sel, setSel] = useState<LineSelection | null>(null)

  useEffect(() => {
    setLineMode(false)
    setSel(null)
  }, [openId, version])

  const meta = versions.find((v) => v.version === version) ?? artifact.version
  const text = content && content.version === version && !content.loading ? content.text : ""
  const canLine = isMarkdownKind(artifact.kind) || artifact.kind === "diff"
  const quote = sel && text ? text.split("\n").slice(sel.start - 1, sel.end).join("\n").slice(0, 1024) : ""
  const selection: CommentSelection | null = sel ? { ...sel, quote } : null

  const pick = (line: number) => {
    setSel((prev) => {
      if (!prev || prev.start !== prev.end) return { start: line, end: line }
      return { start: Math.min(prev.start, line), end: Math.max(prev.start, line) }
    })
  }

  return (
    <div className="oi-artifact-view">
      <ViewerHead artifact={artifact} version={version} versions={versions} summary={meta.summary} />
      {error && <p className="oi-note oi-note--error">{error}</p>}
      <div className="oi-artifact-view__toolbar">
        {canLine && (
          <button
            type="button"
            className="oi-btn"
            disabled={!text}
            onClick={() => {
              setLineMode((v) => !v)
              setSel(null)
            }}
          >
            {artifact.kind === "diff"
              ? lineMode
                ? "Done selecting"
                : "Comment on lines"
              : lineMode
                ? "Preview"
                : "Source lines"}
          </button>
        )}
        {lineMode && <span className="oi-label">Click a line or a range to comment.</span>}
      </div>
      <div className="oi-artifact-view__content">
        <ArtifactBody
          artifact={artifact}
          version={version}
          content={content}
          lineMode={lineMode}
          selection={sel}
          onPick={pick}
        />
      </div>
      <Comments version={version} comments={comments} selection={selection} onClear={() => setSel(null)} />
      <ReviewActions artifact={artifact} version={version} />
    </div>
  )
}
