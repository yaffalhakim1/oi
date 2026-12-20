import { useEffect, useState } from "react"

function readBool(key: string, fallback: boolean): boolean {
  try {
    const raw = localStorage.getItem(key)
    return raw === null ? fallback : raw === "true"
  } catch {
    return fallback
  }
}

/** A boolean preference saved in this browser, kept in sync across tabs. */
export function useBoolPref(key: string, fallback: boolean): [boolean, (next: boolean) => void] {
  const [value, setValue] = useState(() => readBool(key, fallback))
  useEffect(() => {
    const onStorage = (e: StorageEvent) => {
      if (e.key === key) setValue(readBool(key, fallback))
    }
    window.addEventListener("storage", onStorage)
    return () => window.removeEventListener("storage", onStorage)
  }, [key, fallback])
  const set = (next: boolean) => {
    setValue(next)
    try {
      localStorage.setItem(key, String(next))
    } catch {
      // Storage can be blocked in a private window: the toggle still works for this visit.
    }
  }
  return [value, set]
}

/** The per-turn token line in the transcript; shown until the user hides it. */
export function useShowTokenUsage(): [boolean, (next: boolean) => void] {
  return useBoolPref("oi.show-token-usage", true)
}

/** The "N in / N out" counts beside the turn model; shown until hidden. */
export function useShowTokenCounts(): [boolean, (next: boolean) => void] {
  return useBoolPref("oi.show-token-counts", true)
}
