// Browser preferences, kept after a refresh. The dialog stays open after a
// change so a later preference can share the surface.

import { useContext, useEffect, useRef } from "react"
import { useThemeModePreference } from "@openuidev/react-ui"
import { useShowTokenCounts, useShowTokenUsage } from "../oi/prefs"
import { ThemeChoiceContext, type ThemePreference } from "./theme"
import { hideModal, showModal } from "./modal"
import "./dialogs.css"

export function SettingsDialog({ open, onOpenChange }: { open: boolean; onOpenChange: (open: boolean) => void }) {
  const ref = useRef<HTMLDialogElement>(null)
  const [showUsage, setShowUsage] = useShowTokenUsage()
  const [showCounts, setShowCounts] = useShowTokenCounts()
  const shared = useContext(ThemeChoiceContext)
  const fallback = useThemeModePreference()
  const { mode, setPreference } = shared ?? fallback

  useEffect(() => {
    const dialog = ref.current
    if (!dialog) return
    if (open) showModal(dialog)
    else hideModal(dialog)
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
        <div className="oi-settings__row">
          <span className="oi-settings__label" id="oi-settings-theme">
            Theme
          </span>
          <div className="oi-settings__segment" role="group" aria-labelledby="oi-settings-theme">
            {THEMES.map((choice) => (
              <button
                key={choice.value}
                type="button"
                className="oi-settings__seg"
                aria-pressed={mode === choice.value}
                onClick={() => setPreference(choice.value)}
              >
                {choice.label}
              </button>
            ))}
          </div>
        </div>
        <label className="oi-settings__check">
          <input type="checkbox" checked={showUsage} onChange={(e) => setShowUsage(e.target.checked)} />
          Show token usage
        </label>
        <label className="oi-settings__check">
          <input type="checkbox" checked={showCounts} onChange={(e) => setShowCounts(e.target.checked)} />
          Show token counts (in / out)
        </label>
        <div className="oi-settings__actions">
          <button type="button" className="oi-btn" onClick={() => onOpenChange(false)}>
            Done
          </button>
        </div>
      </div>
    </dialog>
  )
}

const THEMES: { value: ThemePreference; label: string }[] = [
  { value: "light", label: "Light" },
  { value: "dark", label: "Dark" },
]
