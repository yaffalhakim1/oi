// Session usage read from stored assistant events.

import type { StoredEvent } from "./api"

/** Context tokens at the latest step, and the total session cost in USD. */
export function sessionUsage(path: StoredEvent[]): { contextTokens: number; costUsd: number } {
  let contextTokens = 0
  let costUsd = 0
  for (const ev of path) {
    if (ev.kind !== "assistant") continue
    contextTokens = (ev.tokens_in || 0) + (ev.tokens_out || 0)
    const cost = ev.payload?.usage?.cost_usd
    if (typeof cost === "number") costUsd += cost
  }
  return { contextTokens, costUsd }
}
