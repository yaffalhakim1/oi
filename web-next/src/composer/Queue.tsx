import { useMemo } from "react"
import { X } from "lucide-react"
import { removeQueued, sendQueued, takeBackQueued } from "../oi/actions"
import { useQueued, useRunning } from "../oi/select"

/** Prompts waiting behind the running turn, above the composer. */
export function Queue({
  sessionId,
  onFocusComposer,
}: {
  sessionId: string
  /** Puts the caret back in the composer after a prompt is taken back. */
  onFocusComposer?: () => void
}) {
  const all = useQueued(sessionId)
  const running = useRunning(sessionId)
  const items = useMemo(() => all.filter((q) => q.delivery === "queue"), [all])
  if (!sessionId || items.length === 0) return null
  return (
    <div className="oi-queue" aria-label="Queued messages">
      {items.map((q) => (
        <div className="oi-queue__row" key={q.id}>
          <span className="oi-queue__text" title={q.text}>
            {q.text}
          </span>
          <button
            type="button"
            className="oi-chip-button"
            title={running ? "Steer this message now" : "Send this message now"}
            onMouseDown={(e) => e.preventDefault()}
            onClick={() => void sendQueued(sessionId, q.id)}
          >
            {running ? "Steer" : "Send"}
          </button>
          <button
            type="button"
            className="oi-chip-button"
            title="Edit in the composer"
            onMouseDown={(e) => e.preventDefault()}
            onClick={() => {
              void takeBackQueued(sessionId, q.id).then(() => onFocusComposer?.())
            }}
          >
            Edit
          </button>
          <button
            type="button"
            className="oi-icon-button"
            aria-label="Remove queued message"
            title="Remove queued message"
            onMouseDown={(e) => e.preventDefault()}
            onClick={() => removeQueued(sessionId, q.id)}
          >
            <X size={14} aria-hidden />
          </button>
        </div>
      ))}
    </div>
  )
}
