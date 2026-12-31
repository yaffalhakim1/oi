// The right-hand file viewer drawer: a top-layer popover dialog so Escape and
// light dismiss are native. One effect syncs the popover with the open file.

import { useEffect, useMemo, useRef, useState } from "react"
import { Download, FileText, RotateCw, X } from "lucide-react"
import { useOi } from "../oi/store"
import { fileRawUrl, fileReadUrl } from "./api"
import { FileContent } from "./FileContent"
import { formatBytes, typeLabel } from "./reference"
import { fileTarget } from "./target"
import { useFileContent } from "./useFileContent"
import { restoreOpenerFocus, useFileViewer } from "./viewer-state"
import "./file-viewer.css"

export function FilePanel() {
  const openFile = useFileViewer((s) => s.file)
  const close = useFileViewer((s) => s.close)
  const sessionId = useOi((s) => s.current?.id ?? "")
  const dialogRef = useRef<HTMLDialogElement>(null)
  const [reloadKey, setReloadKey] = useState(0)
  const active = openFile && openFile.sessionId === sessionId ? openFile : null
  const open = active !== null
  const phase = useFileContent(active, reloadKey)
  const target = useMemo(
    () => (active ? fileTarget(active.ref.path, active.cwd, active.home) : null),
    [active],
  )
  const fileKey = active ? `${active.sessionId}:${active.ref.path}:${active.ref.line ?? 0}` : ""
  const ref = active?.ref ?? null

  // Keep the popover and keyboard focus in step with the open file.
  useEffect(() => {
    const dialog = dialogRef.current
    if (!dialog) return
    const shown = dialog.matches(":popover-open")
    if (open) {
      if (!shown) dialog.showPopover()
      dialog.querySelector<HTMLElement>(".oi-files__close")?.focus()
      return
    }
    if (shown) dialog.hidePopover()
  }, [open, fileKey])

  const ready = phase.status === "ready" ? phase : null
  const rawUrl =
    ready && target
      ? fileRawUrl(target, ready.probe.etag || ready.probe.lastModified || undefined)
      : undefined

  return (
    <>
      <div className={`oi-files__scrim${open ? " is-open" : ""}`} aria-hidden="true" onClick={close} />
      <dialog
        ref={dialogRef}
        popover="auto"
        className="oi-files"
        aria-labelledby="oi-files-title"
        onToggle={(event) => {
          const next = (event.nativeEvent as Event & { newState?: string }).newState
          if (next !== "closed") return
          close()
          restoreOpenerFocus()
        }}
      >
        {active && ref ? (
          <div className="oi-files__panel">
            <header className="oi-files__head">
              <div className="oi-files__heading">
                <FileText size={16} aria-hidden="true" className="oi-files__icon" />
                <div className="oi-files__titles">
                  <h2 id="oi-files-title" className="oi-files__title" title={ref.path}>
                    {ref.name}
                    {ref.line ? `:${ref.line}` : ""}
                  </h2>
                  <p className="oi-files__path" title={ref.path}>
                    {ref.path}
                  </p>
                </div>
              </div>
              <button type="button" className="oi-files__close" aria-label="Close file viewer" onClick={close}>
                <X size={16} aria-hidden="true" />
              </button>
            </header>
            <div className="oi-files__bar">
              <span className="oi-files__meta">
                {ready
                  ? `${typeLabel(ref.name, ready.preview.kind, ready.probe.mime || ref.mime)}${
                      ready.probe.size !== null ? ` · ${formatBytes(ready.probe.size)}` : ""
                    }`
                  : ""}
              </span>
              <div className="oi-files__tools">
                {ready && target && (
                  <a className="oi-files__download" href={fileReadUrl(target)} download={ref.name}>
                    <Download size={13} aria-hidden="true" />
                    <span>Download</span>
                  </a>
                )}
              </div>
            </div>
            <div className="oi-files__body">
              {phase.status === "loading" && (
                <div className="oi-files__loading" role="status">
                  <span className="oi-spinner" aria-hidden="true" />
                  <span>Loading file…</span>
                </div>
              )}
              {phase.status === "error" && (
                <div className="oi-files__error" role="alert">
                  <p className="oi-note oi-note--error">{phase.message}</p>
                  <button
                    type="button"
                    className="oi-files__retry"
                    onClick={() => setReloadKey((n) => n + 1)}
                  >
                    <RotateCw size={13} aria-hidden="true" />
                    <span>Try again</span>
                  </button>
                </div>
              )}
              {ready && (
                <FileContent
                  key={fileKey}
                  reference={ref}
                  probeSize={ready.probe.size}
                  probeMime={ready.probe.mime}
                  mode={ready.preview.mode}
                  kind={ready.preview.kind}
                  text={ready.preview.text}
                  url={rawUrl}
                  note={ready.preview.note}
                />
              )}
            </div>
          </div>
        ) : null}
      </dialog>
    </>
  )
}
