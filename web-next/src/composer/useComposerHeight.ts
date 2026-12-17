// Publishes the composer's height on the document root. OpenUI reports the
// slot height on the chat panel only, and the overlay cards render outside
// that panel, so they cannot inherit it.

import { useEffect, type RefObject } from "react"

export function useComposerHeight(ref: RefObject<HTMLElement | null>) {
  useEffect(() => {
    const el = ref.current
    if (!el) return
    const slot = el.closest<HTMLElement>(".openui-agent-composer-slot") ?? el
    const root = document.documentElement
    const update = () => {
      root.style.setProperty("--openui-agent-composer-slot-height", `${slot.offsetHeight}px`)
    }
    update()
    const observer = new ResizeObserver(update)
    observer.observe(slot)
    return () => {
      observer.disconnect()
      root.style.removeProperty("--openui-agent-composer-slot-height")
    }
  }, [ref])
}
