// The recent sessions, newest first, from the list the sidebar already holds.
// Typing narrows by title or directory; choosing one follows the same route as
// the sidebar's session links, so the transcript loads the usual way. `onReveal`
// points the sidebar at the row before the route changes.

import { Command, CommandEmpty, CommandInput, CommandItem, CommandList } from "@ui-sdk/solid/command"
import { Dialog, DialogBackdrop, DialogContent, DialogDescription, DialogTitle } from "@ui-sdk/solid/dialog"
import { createMemo, createSignal, For, Show } from "solid-js"
import { navigate, pathname, routeSession, state } from "../state"
import { relativeTime } from "../time"
import { SearchIcon } from "./icons"

export function SessionFinder(props: { open: boolean; onOpenChange: (open: boolean) => void; onReveal: (id: string) => void }) {
  const [query, setQuery] = createSignal("")
  const current = () => routeSession(pathname())
  const sessions = createMemo(() => {
    const q = query().trim().toLowerCase()
    return state.sessions
      .filter((s) => {
        if (!q) return true
        const title = (s.title || "Untitled").toLowerCase()
        return title.includes(q) || s.cwd.toLowerCase().includes(q)
      })
      .slice()
      .sort((a, b) => b.created_ns - a.created_ns)
  })
  const choose = (id: string) => {
    props.onOpenChange(false)
    props.onReveal(id)
    navigate(`/s/${encodeURIComponent(id)}`)
  }

  return (
    <Dialog
      open={props.open}
      onOpenChange={(open) => {
        props.onOpenChange(open)
        if (open) setQuery("")
      }}
    >
      <DialogBackdrop class="backdrop" />
      <DialogContent
        class="dialog picker find-session"
        onKeyDown={(e) => {
          // the command list would first clear its search; here Escape always closes
          if (e.key === "Escape") {
            e.preventDefault()
            props.onOpenChange(false)
          }
        }}
      >
        <DialogTitle class="visually-hidden">Find session</DialogTitle>
        <DialogDescription class="visually-hidden">
          Recent sessions, newest first. Type to filter by title or directory. Use the arrow keys to move, Enter to open, and
          Escape to close.
        </DialogDescription>
        <Command
          query={query()}
          onQueryChange={(q) => setQuery(q)}
          filter={false}
          autoHighlight
          onAction={(id) => {
            if (id) choose(id)
          }}
        >
          <div class="picker-input">
            <SearchIcon class="icon" />
            <CommandInput
              aria-label="Search sessions"
              placeholder="Search by title or directory"
              spellcheck={false}
              autocomplete="off"
            />
          </div>
          <CommandEmpty class="picker-status">No sessions match that title or directory.</CommandEmpty>
          <CommandList class="picker-list">
            <For each={sessions()}>
              {(s) => {
                const active = () => current() === s.id
                const title = () => s.title || "Untitled"
                return (
                  <CommandItem
                    class="popup-item find-session-row"
                    value={s.id}
                    aria-current={active() ? "true" : undefined}
                    aria-label={`${title()}, ${s.cwd}, ${relativeTime(s.created_ns)}${active() ? ", current session" : ""}`}
                  >
                    <span class="find-session-text">
                      <span class="find-session-title">{title()}</span>
                      <span class="find-session-meta">
                        <span class="find-session-cwd" title={s.cwd}>
                          {s.cwd}
                        </span>
                        <span class="find-session-age">{relativeTime(s.created_ns)}</span>
                      </span>
                    </span>
                    <Show when={active()}>
                      <span class="find-session-current">Current</span>
                    </Show>
                  </CommandItem>
                )
              }}
            </For>
          </CommandList>
          <div class="picker-foot">
            <span>
              <kbd>Up</kbd>
              <kbd>Down</kbd> move
            </span>
            <span>
              <kbd>Enter</kbd> open
            </span>
            <span>
              <kbd>Esc</kbd> close
            </span>
          </div>
        </Command>
      </DialogContent>
    </Dialog>
  )
}
