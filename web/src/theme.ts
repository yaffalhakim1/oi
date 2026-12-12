// Color scheme: follow the system by default, let the user pin light or dark.
//
// The override lives in <meta name="color-scheme">, not in a class. The meta is
// applied before first paint by an inline script in index.html (no flash), and
// CSS maps it back onto the `color-scheme` property so the cascade follows it.
// Colours then need no JavaScript at all.

import { createSignal } from "solid-js"

const KEY = "oi.color-scheme"
const media = matchMedia("(prefers-color-scheme: dark)")

/** Bumped on every change so components that need the resolved scheme re-run. */
export const [themeVersion, setThemeVersion] = createSignal(0)

export type Scheme = "light" | "dark"

function meta(): HTMLMetaElement | null {
  return document.querySelector('meta[name="color-scheme"]')
}

function read(): Scheme | null {
  try {
    const v = localStorage.getItem(KEY)
    return v === "light" || v === "dark" ? v : null
  } catch {
    return null
  }
}

function write(value: Scheme | null) {
  try {
    if (value) localStorage.setItem(KEY, value)
    else localStorage.removeItem(KEY)
  } catch {}
}

/** The scheme on screen: the pinned one, else the system's. Reading the
 * version signal here makes any JSX expression that calls this re-run when the
 * theme changes. */
export function resolved(): Scheme {
  themeVersion()
  return read() ?? (media.matches ? "dark" : "light")
}

export function isPinned(): boolean {
  return read() !== null
}

/** Push the stored override (or "follow the system") into the document. */
export function applyTheme(bump = true) {
  const m = meta()
  if (m) m.content = read() ?? "light dark"
  if (bump) setThemeVersion((n) => n + 1)
}

/**
 * Two-state toggle: the only states are "follow the system" and "the opposite
 * of what is on screen right now". Pinning the scheme that already matches the
 * system would silently freeze it against later OS changes.
 */
export function toggleTheme() {
  const system: Scheme = media.matches ? "dark" : "light"
  const target: Scheme = resolved() === "dark" ? "light" : "dark"
  write(target === system ? null : target)
  applyTheme()
}

export function initTheme() {
  // First paint already has the right meta (the inline script set it); do not
  // touch the signal before the app has an owner.
  applyTheme(false)
  // another tab changed it
  window.addEventListener("storage", (e) => {
    if (e.key === KEY) applyTheme()
  })
  // the OS switched while we follow it
  media.addEventListener?.("change", () => {
    if (!isPinned()) applyTheme()
  })
}
