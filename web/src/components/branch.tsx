import { createEffect, Show } from "solid-js"
import { refreshBranch, state } from "../state"

/** The checked-out branch beside a path; hidden outside a repository. */
export function Branch(props: { cwd: string }) {
  createEffect(
    () => props.cwd,
    () => {
      const cwd = props.cwd
      if (cwd) void refreshBranch(cwd)
    },
  )
  return (
    <Show when={state.branches[props.cwd]}>
      {(b) => (
        <span class="branch" title={b()}>
          {b()}
        </span>
      )}
    </Show>
  )
}
