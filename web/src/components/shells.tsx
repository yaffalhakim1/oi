// Background shells still running for the open session: a compact chip row
// above the composer. A shell reports its result by itself, so this is a
// status view, not a reader: the shell tool and the notice own the output.

import { For, Show } from "solid-js"
import { state } from "../state"
import { relativeTime } from "../time"

export function Shells() {
  return (
    <Show when={state.jobs.length > 0}>
      <section class="jobs" aria-label="Background jobs">
        <For each={state.jobs}>
          {(job) => (
            <span class="job-chip" title={job.summary}>
              <span class="dot dot-busy" />
              <span class="job-name">{job.id}</span>
              <span class="job-cmd">{job.summary}</span>
              <span class="job-age">{relativeTime(job.started_ns)}</span>
            </span>
          )}
        </For>
      </section>
    </Show>
  )
}
