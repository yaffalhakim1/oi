import { useState } from "react"
import { FolderOpen, FolderPlus } from "lucide-react"
import { addProject, chooseProject, homeProject } from "../oi/actions"
import { useOi } from "../oi/store"
import { FolderPicker } from "./FolderPicker"
import { PickItem, PickerMenu } from "./Pickers"
import logoUrl from "../assets/oi-logo.svg"
import "./home.css"

function baseName(path: string): string {
  return path.split(/[\\/]/).filter(Boolean).pop() ?? path
}

/**
 * The home view above the composer: mascot, title and the project the next
 * session starts in. The full file browser stays out of the way.
 */
export function HomeHero() {
  const activeId = useOi((s) => s.current?.id ?? "")
  const projects = useOi((s) => s.projects)
  const defaultCwd = useOi((s) => s.defaultCwd)
  const models = useOi((s) => s.models)
  const project = useOi(() => homeProject())
  const [path, setPath] = useState("")
  const [busy, setBusy] = useState(false)
  const [browseOpen, setBrowseOpen] = useState(false)

  if (activeId) return null

  const options = [...projects]
  if (defaultCwd && !options.some((p) => p.path === defaultCwd)) {
    options.push({ path: defaultCwd, name: baseName(defaultCwd), sessions: 0, last_ns: 0 })
  }
  const current = options.find((p) => p.path === project)
  const label = current?.name || baseName(project) || "a project"

  return (
    <div className="oi-home">
      <img src={logoUrl} alt="" className="oi-home__logo" />
      <h1 className="oi-home__title">What can I help with?</h1>
      <div className="oi-home__project">
        in{" "}
        <PickerMenu label={label} ariaLabel={`Project: ${label}`} title={project} className="oi-home__picker">
          {(close) => (
            <>
              {options.map((p) => (
                <PickItem
                  key={p.path}
                  label={p.name || baseName(p.path)}
                  sub={p.path}
                  checked={p.path === project}
                  onPick={() => {
                    chooseProject(p.path)
                    close()
                  }}
                />
              ))}
              <div className="oi-home__add">
                <input
                  className="oi-home__add-input"
                  value={path}
                  onChange={(e) => setPath(e.target.value)}
                  placeholder="Add a project path"
                  aria-label="Project path to add"
                  spellCheck={false}
                  onKeyDown={(e) => {
                    if (e.key === "Enter") {
                      e.preventDefault()
                      void add(close)
                      return
                    }
                    // The menu moves focus on these keys; inside the text field they belong to it.
                    if (e.key === "ArrowDown" || e.key === "ArrowUp" || e.key === "Home" || e.key === "End") e.stopPropagation()
                  }}
                />
                <button
                  type="button"
                  className="oi-home__browse-btn"
                  aria-label="Browse folders"
                  title="Browse folders"
                  onClick={() => {
                    close()
                    setBrowseOpen(true)
                  }}
                >
                  <FolderOpen size={14} aria-hidden />
                </button>
                <button type="button" className="oi-home__add-btn" disabled={!path.trim() || busy} onClick={() => void add(close)}>
                  <FolderPlus size={14} aria-hidden />
                  {busy ? "Adding…" : "Add"}
                </button>
              </div>
            </>
          )}
        </PickerMenu>
      </div>
      {models.length === 0 && (
        <p className="oi-home__sub">
          No provider has credentials yet: run <code>oi</code> and use /provider, or <code>oi login</code>.
        </p>
      )}
      <FolderPicker
        open={browseOpen}
        onOpenChange={setBrowseOpen}
        onPick={async (picked) => {
          const result = await addProject(picked)
          if (!result.ok) return result.error || "Could not add that folder."
          setPath("")
          return null
        }}
      />
    </div>
  )

  async function add(close: () => void) {
    const next = path.trim()
    if (!next || busy) return
    setBusy(true)
    const result = await addProject(next)
    setBusy(false)
    if (result.ok) {
      setPath("")
      close()
    }
  }
}
