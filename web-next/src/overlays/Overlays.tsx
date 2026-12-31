import { dismissBanner, useOi } from "../oi/store"
import { FilePanel } from "../files/FilePanel"
import { Approvals } from "./Approvals"
import { Banner } from "./Banner"
import { Questions } from "./Questions"
import "./overlays.css"

export function OiOverlays() {
  const banner = useOi((s) => s.banner)
  const permissions = useOi((s) => s.permissions)
  const questions = useOi((s) => s.questions)
  const stacked = permissions.length > 0 || questions.length > 0
  return (
    <>
      {banner && <Banner message={banner} onDismiss={dismissBanner} />}
      {stacked && (
        <div className="oi-overlays-stack">
          {permissions.length > 0 && <Approvals items={permissions} />}
          {questions.length > 0 && <Questions items={questions} />}
        </div>
      )}
      <FilePanel />
    </>
  )
}
