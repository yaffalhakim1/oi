import { useOi } from "./store"

export function useChosenModel(sessionId: string): string {
  return useOi((s) => s.modelChoice[sessionId] || (s.current?.id === sessionId ? s.current.lastModel : "") || s.defaultModel)
}

export function useChosenAgent(sessionId: string): string {
  return useOi((s) => s.agentChoice[sessionId] ?? "")
}

export function useChosenEffort(sessionId: string): string {
  return useOi((s) => s.effortChoice[sessionId] || s.defaultEffort)
}

export function useChosenFast(sessionId: string): boolean {
  return useOi((s) => s.fastChoice[sessionId] ?? s.defaultFast)
}

export function useRunning(sessionId: string): boolean {
  return useOi((s) => !!s.running[sessionId])
}

const NO_QUEUE: never[] = []

export function useQueued(sessionId: string) {
  return useOi((s) => s.queued[sessionId] ?? NO_QUEUE)
}
