import { createRoot } from "react-dom/client"
import "@openuidev/react-ui/styles/index.css"
import "./tokens.css"
import "./styles.css"
import "./controls.css"
import "./motion.css"
import { App } from "./app"
import { takeTokenFromUrl } from "./oi/api"

takeTokenFromUrl()

// OpenUI starts the desktop sidebar collapsed. oi's session list is primary
// navigation, so open it on a wide screen's first visit; a later choice is
// remembered. On a phone the drawer stays closed.
try {
  if (window.matchMedia("(min-width: 768px)").matches && localStorage.getItem("openui-agent-sidebar-open") === null) {
    localStorage.setItem("openui-agent-sidebar-open", "true")
  }
} catch {
  // Blocked storage: the sidebar still has its expand control.
}

const root = document.getElementById("root")
if (!root) throw new Error("oi: #root is missing")
createRoot(root).render(<App />)
