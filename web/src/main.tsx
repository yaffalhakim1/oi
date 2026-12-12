import "./inter.css"
import "./styles.css"
import { render } from "@solidjs/web"
import { takeTokenFromUrl } from "./api"
import { App } from "./app"
import { initTheme } from "./theme"
import { connect } from "./state"

takeTokenFromUrl()
render(() => <App />, document.getElementById("app")!)
// Boot the store explicitly: Solid 2 does not run the old onSettled hook.
connect()
// After render: the theme signal must not be written outside an owner.
initTheme()
