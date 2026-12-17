// Browser preferences, kept after a refresh. The dialog stays open after a
// change so a later preference can share the surface.

import { useEffect, useRef } from "react"
import { useShowTokenUsage } from "../oi/prefs"
import "./dialogs.css"

export function SettingsDialog({ open, onOpenChange }: { open: boolean; onOpenChange: (open: boolean) => void }) {
  const ref = useRef<HTMLDialogElement>(null)
  const [showUsage, setShowUsage] = useShowTokenUsage()

  useEffect(() => {
    const dialog = ref.current
    if (!dialog) return
    if (open && !dialog.open) dialog.showModal()
    else if (!open && dialog.open) dialog.close()
  }, [open])

  return (
    <dialog
      ref={ref}
      className="oi-settings"
      aria-labelledby="oi-settings-title"
      aria-describedby="oi-settings-desc"
      onCancel={(e) => {
        e.preventDefault()
        onOpenChange(false)
      }}
      onClick={(e) => {
        if (e.target === ref.current) onOpenChange(false)
      }}
    >
      <div className="oi-settings__panel">
        <h2 id="oi-settings-title" className="oi-settings__title">
          Settings
        </h2>
        <p id="oi-settings-desc" className="oi-settings__desc">
          These preferences are saved in this browser and stay after a refresh.
        </p>
        <label className="oi-settings__check">
          <input type="checkbox" checked={showUsage} onChange={(e) => setShowUsage(e.target.checked)} />
          Show token usage
        </label>
        <div className="oi-settings__actions">
          <button type="button" className="oi-settings__done" onClick={() => onOpenChange(false)}>
            Done
          </button>
        </div>
      </div>
    </dialog>
  )
}
