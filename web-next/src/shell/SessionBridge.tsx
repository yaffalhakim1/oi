import { useEffect } from "react"
import { useThreadList } from "@openuidev/react-headless"
import { clearSession, loadSession } from "../oi/live"
import { routeSession, useOi } from "../oi/store"

/**
 * Keeps the OpenUI thread selection, the browser URL and the loaded oi session
 * in step. The URL is the source of truth: the sidebar and links change the
 * route, this component selects the thread, and the selected thread loads.
 */
export function SessionBridge() {
  const pathname = useOi((s) => s.pathname)
  const selectThread = useThreadList((s) => s.selectThread)
  const switchToNewThread = useThreadList((s) => s.switchToNewThread)
  const selectedThreadId = useThreadList((s) => s.selectedThreadId)

  // Route change -> select the thread (or the empty new-chat state).
  useEffect(() => {
    const id = routeSession(pathname)
    if (id) {
      if (id !== selectedThreadId) selectThread(id)
    } else if (selectedThreadId) {
      switchToNewThread()
    } else {
      clearSession()
    }
    // selectedThreadId is read only to avoid a redundant select on re-render.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [pathname])

  // OpenUI thread selection -> load its oi session.
  useEffect(() => {
    if (!selectedThreadId) {
      clearSession()
      return
    }
    if (useOi.getState().current?.id !== selectedThreadId) void loadSession(selectedThreadId)
  }, [selectedThreadId])

  // Back/forward navigated: the store's pathname listener already updated it;
  // nothing else to do here.
  return null
}
