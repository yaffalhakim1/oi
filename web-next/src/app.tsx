import { useEffect } from "react"
import { AgentInterface, useThemeModePreference } from "@openuidev/react-ui"
import { connect } from "./oi/live"
import { openRoute, routeSession, useOi } from "./oi/store"
import { oiLLM, oiStorage } from "./oi/storage"
import { OiSidebar } from "./shell/Sidebar"
import { OiThreadHeader } from "./shell/ThreadHeader"
import { TokenGate } from "./shell/TokenGate"
import { OiTimeline } from "./chat/Timeline"
import { OiComposer } from "./composer/Composer"
import { OiOverlays } from "./overlays/Overlays"
import { ArtifactsPanel } from "./artifacts/ArtifactsPanel"
import { SessionBridge } from "./shell/SessionBridge"
import { ThemeChoiceContext } from "./shell/theme"
import logoUrl from "./assets/oi-logo.svg"

export function App() {
  const auth = useOi((s) => s.auth)
  const pathname = useOi((s) => s.pathname)
  const home = useOi((s) => routeSession(s.pathname) === null)
  const { mode, setPreference } = useThemeModePreference()

  useEffect(() => {
    if (auth === "checking") void connect()
  }, [auth])

  if (auth === "checking") {
    return (
      <div className="oi-splash" role="status" aria-live="polite">
        <img src={logoUrl} alt="" className="oi-splash__logo" />
        <span className="oi-splash__hint">Connecting to oi serve…</span>
      </div>
    )
  }
  if (auth === "needed") return <TokenGate />

  return (
    <ThemeChoiceContext.Provider value={{ mode, setPreference }}>
      <div className={home ? "oi-app oi-app--home" : "oi-app"}>
        <AgentInterface
          llm={oiLLM}
          storage={oiStorage}
          agentName="oi"
          theme={{ mode }}
          path={pathname}
          onNavigate={(next) => openRoute(next ?? "/")}
          components={{ AssistantMessage: OiTimeline }}
        >
          <AgentInterface.Sidebar>
            <OiSidebar />
          </AgentInterface.Sidebar>
          <AgentInterface.ThreadHeader start={<OiThreadHeader />} showChatTitle={false} showChatActions={false} />
          <AgentInterface.Composer>
            <OiComposer />
          </AgentInterface.Composer>
          <SessionBridge />
          <OiOverlays />
          <ArtifactsPanel />
        </AgentInterface>
      </div>
    </ThemeChoiceContext.Provider>
  )
}
