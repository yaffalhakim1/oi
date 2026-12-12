import { resolved, toggleTheme } from "../theme"

/** Sun in light, moon in dark: the icon shows the scheme you are in. */
function SunIcon() {
  return (
    <svg class="icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" aria-hidden="true">
      <circle cx="12" cy="12" r="4" />
      <path d="M12 2v2M12 20v2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M2 12h2M20 12h2M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4" />
    </svg>
  )
}

function MoonIcon() {
  return (
    <svg class="icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" aria-hidden="true">
      <path d="M20 14.5A8.5 8.5 0 1 1 9.5 4a7 7 0 0 0 10.5 10.5Z" />
    </svg>
  )
}

/**
 * One press pins the opposite scheme; pressing it again, when the target is the
 * system's own preference, returns to following the system.
 */
export function ThemeToggle() {
  // No effect: `resolved()` reads the theme signal, and the JSX attributes
  // below are tracked, so the icon and label update on their own.
  const dark = () => resolved() === "dark"
  return (
    <button
      type="button"
      class="btn btn-icon"
      aria-label={dark() ? "Switch to light theme" : "Switch to dark theme"}
      title={dark() ? "Light theme" : "Dark theme"}
      onClick={() => toggleTheme()}
    >
      {dark() ? <SunIcon /> : <MoonIcon />}
    </button>
  )
}
