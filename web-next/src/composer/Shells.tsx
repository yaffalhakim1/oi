// Background shells still running for the open session: a compact chip row
// above the composer. The shell tool and the notice own the output.

import { useOi } from "../oi/store"

/** A short age for a job chip: "now", "5m", "3h", or a date. */
function relativeTime(ns: number): string {
  const s = Math.max(0, (Date.now() - ns / 1e6) / 1000)
  if (s < 60) return "now"
  if (s < 3600) return `${Math.floor(s / 60)}m`
  if (s < 86400) return `${Math.floor(s / 3600)}h`
  if (s < 86400 * 30) return `${Math.floor(s / 86400)}d`
  return new Date(ns / 1e6).toLocaleDateString(undefined, { month: "short", day: "numeric" })
}

export function Shells() {
  const jobs = useOi((s) => s.jobs)
  if (jobs.length === 0) return null
  return (
    <section className="oi-shells" aria-label="Background jobs">
      {jobs.map((job) => (
        <span
          className="oi-chip oi-chip--job"
          key={job.id}
          title={job.summary}
          aria-label={`${job.kind} ${job.id}, ${job.status}: ${job.summary}`}
        >
          <span className="oi-chip-dot oi-chip-dot--busy" aria-hidden />
          <span className="oi-chip__name">{job.id}</span>
          <span className="oi-chip__text">{job.summary}</span>
          <span className="oi-chip__meta">
            {job.status && job.status !== "running" ? `${job.status} · ` : ""}
            {relativeTime(job.started_ns)}
          </span>
        </span>
      ))}
    </section>
  )
}
