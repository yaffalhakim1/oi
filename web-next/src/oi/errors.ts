import { ApiError } from "./api"
import { useOi } from "./store"

export function showError(e: unknown) {
  if (e instanceof ApiError && e.status === 401) {
    useOi.setState({ auth: "needed" })
    return
  }
  useOi.setState({ banner: e instanceof Error ? e.message : String(e) })
}
