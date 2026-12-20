// A native dialog gives focus trapping and Escape closure without another
// dependency.

import { useEffect, useRef, useState } from "react"
import { hideModal, showModal } from "../shell/modal"

export function RewindDialog({
  open,
  onOpenChange,
  onConfirm,
}: {
  open: boolean
  onOpenChange: (open: boolean) => void
  onConfirm: (files: boolean) => void
}) {
  const ref = useRef<HTMLDialogElement>(null)
  const [files, setFiles] = useState(true)

  useEffect(() => {
    const dialog = ref.current
    if (!dialog) return
    if (open) {
      setFiles(true)
      showModal(dialog)
    } else {
      hideModal(dialog)
    }
  }, [open])

  return (
    <dialog
      ref={ref}
      className="oi-rewind"
      aria-labelledby="oi-rewind-title"
      aria-describedby="oi-rewind-desc"
      onCancel={(e) => {
        e.preventDefault()
        onOpenChange(false)
      }}
      onClick={(e) => {
        if (e.target === ref.current) onOpenChange(false)
      }}
    >
      <div className="oi-rewind__panel">
        <h2 id="oi-rewind-title" className="oi-rewind__title">
          Edit from here?
        </h2>
        <p id="oi-rewind-desc" className="oi-rewind__desc">
          The session moves back to before this message, and the message returns to the composer. The later messages stay
          in the session's history as another branch.
        </p>
        <label className="oi-rewind__check">
          <input type="checkbox" checked={files} onChange={(e) => setFiles(e.target.checked)} />
          Also restore the files oi changed since then
        </label>
        <div className="oi-rewind__actions">
          <button type="button" className="oi-btn" onClick={() => onOpenChange(false)}>
            Cancel
          </button>
          <button
            type="button"
            className="oi-btn oi-btn--primary"
            onClick={() => {
              onOpenChange(false)
              onConfirm(files)
            }}
          >
            Rewind
          </button>
        </div>
      </div>
    </dialog>
  )
}
