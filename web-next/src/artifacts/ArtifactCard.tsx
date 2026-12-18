// The artifact card shown in the conversation timeline for each stored or
// live artifact event. It reads the freshest metadata from the store, and
// falls back to the event snapshot when the artifact is not in the list.

import { MessageSquare } from "lucide-react"
import { useOi } from "../oi/store"
import type { ArtifactItem } from "../oi/timeline"
import { kindLabel, statusLabel, statusTone } from "./labels"
import { openArtifact } from "./useArtifacts"
import "./artifacts.css"

export function ArtifactCard({ item }: { item: ArtifactItem }) {
  const live = useOi((s) => s.artifacts.list.find((a) => a.id === item.artifactId))
  const title = live?.title || item.title || "Untitled artifact"
  const kind = live?.kind ?? item.kind
  const version = live?.current_version ?? item.version
  const status = live?.status ?? item.status
  const summary = live?.version?.summary || item.summary
  const openComments = live?.unsubmitted_comments ?? 0
  const review = status === "pending_review"

  return (
    <button
      type="button"
      className={`oi-artifact-card oi-artifact-card--${statusTone(status)}`}
      aria-label={`${review ? "Review" : "Open"} artifact: ${title}`}
      onClick={() => openArtifact(item.artifactId)}
    >
      <span className="oi-artifact-card__head">
        <span className="oi-artifact-kind">{kindLabel(kind)}</span>
        <span className="oi-artifact-card__title">{title}</span>
        {version > 0 && <span className="oi-artifact-card__version">v{version}</span>}
        <span className={`oi-artifact-status oi-artifact-status--${statusTone(status)}`}>{statusLabel(status)}</span>
      </span>
      {summary && <span className="oi-artifact-card__summary">{summary}</span>}
      <span className="oi-artifact-card__foot">
        {openComments > 0 && (
          <span className="oi-artifact-card__comments">
            <MessageSquare size={12} aria-hidden="true" /> {openComments} open
          </span>
        )}
        <span className="oi-btn oi-btn--primary oi-artifact-card__open">{review ? "Review" : "Open"}</span>
      </span>
    </button>
  )
}
