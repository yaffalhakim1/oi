import { useState, type FormEvent } from "react"
import { Button, Input } from "@openuidev/react-ui"
import { exchangeToken } from "../oi/api"
import { connect } from "../oi/live"
import { useOi } from "../oi/store"
import "./shell.css"

export function TokenGate() {
  const [value, setValue] = useState("")
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState("")
  const banner = useOi((s) => s.banner)
  const token = value.trim()
  const message = error || banner

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault()
    if (!token || busy) return
    setBusy(true)
    setError("")
    try {
      await exchangeToken(token)
    } catch (err) {
      setError(err instanceof Error ? err.message : "That token was not accepted.")
      setBusy(false)
      return
    }
    await connect()
    // Success swaps this view out for the app; only a refused token stays here.
    const state = useOi.getState()
    if (state.auth !== "needed") return
    setError(state.banner || "That token was not accepted.")
    setBusy(false)
  }

  return (
    <main className="oi-gate">
      <form className="oi-gate__card" onSubmit={(e) => void submit(e)}>
        <div className="oi-gate__brand">
          <span className="oi-gate__mark">oi</span>
          <h1 className="oi-gate__title">Access token</h1>
        </div>
        <p className="oi-gate__text">
          <code>oi serve</code> asks for its access token. Open the link it printed with{" "}
          <code>--web</code>, or paste the token from <code>serve.json</code> in oi's data directory.
          After you connect, oi keeps a revocable session in an HttpOnly cookie. Remove a device
          with <code>oi tokens</code>.
        </p>
        <div className="oi-gate__field">
          <label className="oi-gate__label" htmlFor="oi-token">
            Token
          </label>
          <Input
            id="oi-token"
            value={value}
            onChange={(e) => setValue(e.currentTarget.value)}
            autoComplete="off"
            spellCheck={false}
            autoFocus
            disabled={busy}
            hasError={!!message}
            aria-describedby={message ? "oi-token-error" : undefined}
          />
        </div>
        {message && (
          <p className="oi-gate__error" id="oi-token-error" role="alert">
            {message}
          </p>
        )}
        <div className="oi-gate__actions">
          <Button type="submit" variant="primary" size="medium" disabled={!token || busy} aria-busy={busy}>
            {busy ? "Connecting…" : "Connect"}
          </Button>
        </div>
      </form>
    </main>
  )
}
