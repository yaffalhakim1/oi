// Context-window ring and session cost, shown beside the composer pickers.

import { useOi } from "../oi/store"
import { useChosenModel } from "../oi/select"

const RADIUS = 5.5
const CIRCUMFERENCE = 2 * Math.PI * RADIUS

function compactTokens(n: number): string {
  if (n >= 1_000_000) return `${(n / 1_000_000).toFixed(1).replace(/\.0$/, "")}M`
  if (n >= 1000) return `${Math.round(n / 1000)}k`
  return String(n)
}

export function ContextMeter({ sessionId }: { sessionId: string }) {
  const current = useOi((s) => s.current)
  const models = useOi((s) => s.models)
  const modelId = useChosenModel(sessionId)
  if (!sessionId || !current || current.id !== sessionId) return null
  const tokens = current.contextTokens
  const cost = current.costUsd
  if (!tokens && !cost) return null
  const window = models.find((m) => m.id === modelId)?.context_window ?? 0
  const pct = window > 0 ? Math.min(1, tokens / window) : 0
  const tokenText = compactTokens(tokens)
  const costText = `$${cost.toFixed(2)}`
  const title = `Context ${tokenText}${window > 0 ? ` of ${compactTokens(window)}` : ""} · Usage ${costText}`
  return (
    <span className="oi-context-meter" title={title} aria-label={title}>
      <svg viewBox="0 0 14 14" width="14" height="14" aria-hidden="true">
        <circle cx="7" cy="7" r={RADIUS} className="oi-context-meter__track" />
        <circle
          cx="7"
          cy="7"
          r={RADIUS}
          className="oi-context-meter__fill"
          strokeDasharray={`${CIRCUMFERENCE * pct} ${CIRCUMFERENCE}`}
          transform="rotate(-90 7 7)"
        />
      </svg>
      <span>{tokenText}</span>
      <span aria-hidden="true">·</span>
      <span>{costText}</span>
    </span>
  )
}
