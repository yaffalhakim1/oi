import { X } from "lucide-react"

/** A dismissible message at the top of the page. */
export function Banner({ message, onDismiss }: { message: string; onDismiss: () => void }) {
  return (
    <div className="oi-banner" role="alert">
      <span className="oi-banner__text">{message}</span>
      <button type="button" className="oi-banner__close" aria-label="Dismiss message" onClick={onDismiss}>
        <X size={14} aria-hidden />
      </button>
    </div>
  )
}
