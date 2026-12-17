// Trigger lists shown above the composer: slash commands and @ mentions.

import { useEffect, useRef } from "react"
import { FileText, Folder } from "lucide-react"
import type { Command } from "../oi/api"
import type { MentionItem } from "./mention"

/** Keeps the highlighted row inside the list's scroll window. */
function useActiveRow(active: number) {
  const ref = useRef<HTMLDivElement>(null)
  useEffect(() => {
    const list = ref.current
    const row = list?.children[active] as HTMLElement | undefined
    if (!list || !row) return
    if (row.offsetTop < list.scrollTop) list.scrollTop = row.offsetTop
    else if (row.offsetTop + row.offsetHeight > list.scrollTop + list.clientHeight) {
      list.scrollTop = row.offsetTop + row.offsetHeight - list.clientHeight
    }
  }, [active])
  return ref
}

export function CommandList(props: {
  items: Command[]
  active: number
  onActive: (index: number) => void
  onPick: (command: Command) => void
}) {
  const ref = useActiveRow(props.active)
  return (
    <div className="oi-trigger" role="listbox" id="oi-composer-triggers" aria-label="Slash commands" ref={ref}>
      {props.items.map((c, i) => (
        <button
          key={c.name}
          id={`oi-trigger-option-${i}`}
          type="button"
          role="option"
          aria-selected={i === props.active}
          className="oi-trigger__row"
          data-active={i === props.active || undefined}
          onMouseDown={(e) => {
            e.preventDefault()
            props.onPick(c)
          }}
          onMouseEnter={() => props.onActive(i)}
        >
          <span className="oi-trigger__name">/{c.name}</span>
          {c.argument_hint && <span className="oi-trigger__hint">{c.argument_hint}</span>}
          <span className="oi-trigger__desc">{c.description}</span>
        </button>
      ))}
    </div>
  )
}

export function MentionList(props: {
  items: MentionItem[]
  active: number
  onActive: (index: number) => void
  onPick: (item: MentionItem) => void
}) {
  const ref = useActiveRow(props.active)
  return (
    <div className="oi-trigger" role="listbox" id="oi-composer-triggers" aria-label="Matching paths" ref={ref}>
      {props.items.map((item, i) => (
        <button
          key={item.value}
          id={`oi-trigger-option-${i}`}
          type="button"
          role="option"
          aria-selected={i === props.active}
          className="oi-trigger__row"
          data-active={i === props.active || undefined}
          title={item.value}
          onMouseDown={(e) => {
            e.preventDefault()
            props.onPick(item)
          }}
          onMouseEnter={() => props.onActive(i)}
        >
          <span className="oi-trigger__icon" aria-hidden>
            {item.dir ? <Folder size={14} /> : <FileText size={14} />}
          </span>
          <span className="oi-trigger__name">{item.label}</span>
        </button>
      ))}
    </div>
  )
}
