// Artifact comments: a general box, a line-anchored box for the selected range,
// and the comment list. Unsubmitted comments can be deleted.

import { useState } from "react"
import type { ArtifactComment } from "../oi/api"
import { addComment, deleteComment } from "./useArtifacts"

export interface CommentSelection {
  start: number
  end: number
  quote: string
}

function rangeLabel(selection: { start: number; end: number }): string {
  return selection.start === selection.end
    ? `line ${selection.start}`
    : `lines ${selection.start}–${selection.end}`
}

function CommentBox({
  version,
  selection,
  onDone,
}: {
  version: number
  selection?: CommentSelection
  onDone?: () => void
}) {
  const [body, setBody] = useState("")
  const [busy, setBusy] = useState(false)

  const submit = async () => {
    const text = body.trim()
    if (!text || busy) return
    setBusy(true)
    const ok = await addComment(version, {
      body: text,
      ...(selection
        ? { line_start: selection.start, line_end: selection.end, quote: selection.quote }
        : {}),
    })
    setBusy(false)
    if (!ok) return
    setBody("")
    onDone?.()
  }

  return (
    <div className={`oi-artifact-comment-box${selection ? " oi-artifact-comment-box--line" : ""}`}>
      {selection && (
        <div className="oi-artifact-comment-box__anchor">
          <span className="oi-label">{rangeLabel(selection)}</span>
          {selection.quote && <pre className="oi-artifact-comment__quote">{selection.quote}</pre>}
        </div>
      )}
      <textarea
        className="oi-artifact-comment-box__input"
        value={body}
        rows={selection ? 2 : 3}
        onChange={(e) => setBody(e.target.value)}
        placeholder={selection ? `Comment on ${rangeLabel(selection)}` : "Leave a general comment"}
        aria-label={selection ? `Comment on ${rangeLabel(selection)}` : "General comment"}
      />
      <div className="oi-artifact-comment-box__actions">
        {selection && (
          <button type="button" className="oi-text-btn" onClick={onDone}>
            Cancel
          </button>
        )}
        <button
          type="button"
          className="oi-btn oi-btn--primary"
          disabled={busy || !body.trim()}
          onClick={() => void submit()}
        >
          {busy ? "Adding…" : "Add comment"}
        </button>
      </div>
    </div>
  )
}

function CommentRow({ comment }: { comment: ArtifactComment }) {
  const range = comment.line_start
    ? comment.line_end && comment.line_end !== comment.line_start
      ? `lines ${comment.line_start}–${comment.line_end}`
      : `line ${comment.line_start}`
    : ""
  return (
    <article className={`oi-artifact-comment${comment.submitted ? " oi-artifact-comment--submitted" : ""}`}>
      <header className="oi-artifact-comment__head">
        <span className="oi-artifact-comment__author">{comment.author || "user"}</span>
        {range && <span className="oi-artifact-comment__range">{range}</span>}
        {comment.submitted && <span className="oi-artifact-comment__tag">Submitted</span>}
        {!comment.submitted && (
          <button
            type="button"
            className="oi-text-btn oi-artifact-comment__delete"
            onClick={() => void deleteComment(comment.id)}
          >
            Delete
          </button>
        )}
      </header>
      {comment.quote && <pre className="oi-artifact-comment__quote">{comment.quote}</pre>}
      <p className="oi-artifact-comment__body">{comment.body}</p>
    </article>
  )
}

export function Comments({
  version,
  comments,
  selection,
  onClear,
}: {
  version: number
  comments: ArtifactComment[]
  selection: CommentSelection | null
  onClear: () => void
}) {
  const open = comments.filter((c) => !c.submitted).length
  return (
    <section className="oi-artifact-comments" aria-label="Comments">
      <h3 className="oi-artifact-section__title">
        Comments {open > 0 && <span className="oi-artifact-count">{open} open</span>}
      </h3>
      <CommentBox version={version} />
      {selection && (
        <CommentBox
          key={`${selection.start}:${selection.end}`}
          version={version}
          selection={selection}
          onDone={onClear}
        />
      )}
      {comments.length === 0 ? (
        <p className="oi-note">No comments yet.</p>
      ) : (
        <div className="oi-artifact-comment-list">
          {comments.map((comment) => (
            <CommentRow key={comment.id} comment={comment} />
          ))}
        </div>
      )}
    </section>
  )
}
