// Preferences saved in this browser. Each preference owns one storage key and
// one signal, so adding a setting does not grow a shared settings object and a
// toggle applies at once instead of at the next load.

import { createSignal } from "solid-js"

function preference(key: string, fallback: boolean) {
  let initial = fallback
  try {
    const raw = localStorage.getItem(key)
    if (raw !== null) initial = raw === "true"
  } catch {}

  const [value, setValue] = createSignal(initial)

  // Another tab changed the same preference.
  window.addEventListener("storage", (e) => {
    if (e.key === key && e.newValue !== null) setValue(e.newValue === "true")
  })

  return [
    value,
    (next: boolean) => {
      setValue(next)
      try {
        localStorage.setItem(key, String(next))
      } catch {}
    },
  ] as const
}

/** The per-turn token line in the transcript; shown until the user hides it. */
export const [showTokenUsage, setShowTokenUsage] = preference("oi.show-token-usage", true)
