import { Dialog, DialogBackdrop, DialogClose, DialogContent, DialogDescription, DialogTitle } from "@ui-sdk/solid/dialog"
import { setShowTokenUsage, showTokenUsage } from "../prefs"

/**
 * Preferences for this browser. One row per stored preference; the dialog
 * stays open after a change so a later preference can share the surface.
 */
export function SettingsDialog(props: { open: boolean; onOpenChange: (open: boolean) => void }) {
  return (
    <Dialog open={props.open} onOpenChange={props.onOpenChange}>
      <DialogBackdrop class="backdrop" />
      <DialogContent
        class="dialog"
        onKeyDown={(e) => {
          if (e.key === "Escape") {
            e.preventDefault()
            props.onOpenChange(false)
          }
        }}
      >
        <DialogTitle render={(p) => <h2 {...p} />}>Settings</DialogTitle>
        <DialogDescription render={(p) => <p {...p} />}>
          These preferences are saved in this browser and stay after a refresh.
        </DialogDescription>
        <label class="check">
          <input
            type="checkbox"
            checked={showTokenUsage()}
            onChange={(e) => setShowTokenUsage(e.currentTarget.checked)}
          />
          Show token usage
        </label>
        <div class="dialog-actions">
          <DialogClose class="btn">Done</DialogClose>
        </div>
      </DialogContent>
    </Dialog>
  )
}
