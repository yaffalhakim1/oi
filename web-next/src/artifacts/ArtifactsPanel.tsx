// The right-hand artifacts drawer: a native dialog with the session artifact
// list and the viewer for the open artifact.

import { useEffect, useRef } from "react"
import { X } from "lucide-react"
import type { Artifact } from "../oi/api"
import { useOi } from "../oi/store"
import { hideModal, showNonModal } from "../shell/modal"
import { ArtifactViewer } from "./ArtifactViewer"
import { kindLabel, statusLabel, statusTone } from "./labels"
import { closeArtifacts, openArtifact, showArtifactList } from "./useArtifacts"
import "./artifacts.css"

function ArtifactRow({ artifact }: { artifact: Artifact }) {
  return (
    <li>
      <button
        type="button"
        className={`oi-artifacts__row oi-artifacts__row--${statusTone(artifact.status)}`}
        onClick={() => openArtifact(artifact.id)}
      >
        <span className="oi-artifact-kind">{kindLabel(artifact.kind)}</span>
        <span className="oi-artifacts__row-title">{artifact.title || "Untitled artifact"}</span>
        <span className="oi-artifacts__row-meta">
          v{artifact.current_version}
          <span className={`oi-artifact-status oi-artifact-status--${statusTone(artifact.status)}`}>
            {statusLabel(artifact.status)}
          </span>
        </span>
        {artifact.version?.summary && <span className="oi-artifacts__row-summary">{artifact.version.summary}</span>}
        {artifact.unsubmitted_comments > 0 && (
          <span className="oi-artifacts__row-comments">{artifact.unsubmitted_comments} open comments</span>
        )}
      </button>
    </li>
  )
}

function ArtifactList({ list, loading, error }: { list: Artifact[]; loading: boolean; error: string }) {
  return (
    <div className="oi-artifacts__body">
      {error && <p className="oi-note oi-note--error">{error}</p>}
      {loading && list.length === 0 && (
        <div className="oi-artifacts__loading" role="status">
          <span className="oi-spinner" aria-hidden="true" />
          <span>Loading artifacts…</span>
        </div>
      )}
      {!loading && !error && list.length === 0 && (
        <p className="oi-note">No artifacts yet. The agent creates them as it works.</p>
      )}
      <ul className="oi-artifacts__list">
        {list.map((artifact) => (
          <ArtifactRow key={artifact.id} artifact={artifact} />
        ))}
      </ul>
    </div>
  )
}

export function ArtifactsPanel() {
  const open = useOi((s) => s.artifacts.panel)
  const list = useOi((s) => s.artifacts.list)
  const openId = useOi((s) => s.artifacts.openId)
  const loading = useOi((s) => s.artifacts.loading)
  const error = useOi((s) => s.artifacts.error)
  const ref = useRef<HTMLDialogElement>(null)
  const previousFocus = useRef<Element | null>(null)
  const artifact = openId ? (list.find((a) => a.id === openId) ?? null) : null

  // A non-modal dialog does not return focus on close, so the drawer does it.
  const restoreFocus = () => {
    const target = previousFocus.current
    previousFocus.current = null
    if (target instanceof HTMLElement && target.isConnected) target.focus()
  }

  useEffect(() => {
    const dialog = ref.current
    if (!dialog) return
    if (open) {
      previousFocus.current = document.activeElement
      showNonModal(dialog)
      dialog.querySelector<HTMLElement>(".oi-artifacts__close")?.focus()
    } else {
      restoreFocus()
      hideModal(dialog)
    }
  }, [open])

  useEffect(() => {
    if (!open) return
    const onKeyDown = (e: KeyboardEvent) => {
      // A modal on top (Settings, Find) handles its own Escape first.
      if (e.key !== "Escape" || document.querySelector("dialog:modal")) return
      closeArtifacts()
    }
    document.addEventListener("keydown", onKeyDown)
    return () => document.removeEventListener("keydown", onKeyDown)
  }, [open])

  return (
    <>
      <div
        className={`oi-artifacts__scrim${open ? " is-open" : ""}`}
        aria-hidden="true"
        onClick={closeArtifacts}
      />
      <dialog ref={ref} className="oi-artifacts" aria-label="Artifacts">
        <div className="oi-artifacts__panel">
          <header className="oi-artifacts__head">
            {artifact ? (
              <button type="button" className="oi-text-btn oi-artifacts__back" onClick={showArtifactList}>
                ‹ All artifacts
              </button>
            ) : (
              <h2 className="oi-artifacts__title">Artifacts</h2>
            )}
            <button
              type="button"
              className="oi-artifacts__close"
              aria-label="Close artifacts"
              onClick={closeArtifacts}
            >
              <X size={16} aria-hidden="true" />
            </button>
          </header>
          {artifact ? (
            <div className="oi-artifacts__body">
              <ArtifactViewer artifact={artifact} />
            </div>
          ) : (
            <ArtifactList list={list} loading={loading} error={error} />
          )}
        </div>
      </dialog>
    </>
  )
}
