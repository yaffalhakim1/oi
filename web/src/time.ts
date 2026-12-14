// A short age for a session row: "now", "5m", "3h", "2d", or a date.
// Shared by the sidebar rows and the Find session dialog.

export function relativeTime(ns: number): string {
  const s = Math.max(0, (Date.now() - ns / 1e6) / 1000)
  if (s < 60) return "now"
  if (s < 3600) return `${Math.floor(s / 60)}m`
  if (s < 86400) return `${Math.floor(s / 3600)}h`
  if (s < 86400 * 30) return `${Math.floor(s / 86400)}d`
  return new Date(ns / 1e6).toLocaleDateString(undefined, { month: "short", day: "numeric" })
}
