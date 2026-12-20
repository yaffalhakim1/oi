// Requests to run a tool, waiting for an answer: this session's and its
// sub-agents'. Cards sit above the composer.

import { answerPermission } from "../oi/actions"
import type { Permission } from "../oi/store"

/** A unified diff with its lines colored. Long diffs fold after the preview. */
function Diff({ text }: { text: string }) {
  const lines = text.replace(/\n$/, "").split("\n")
  const shown = lines.slice(0, MAX_PREVIEW_LINES)
  const hidden = lines.length - shown.length

  const render = (list: string[]) =>
    list.map((line, i) => (
      <span
        key={i}
        className={
          line.startsWith("@@")
            ? "oi-ov-diff__line oi-ov-diff__hunk"
            : line.startsWith("+") && !line.startsWith("+++")
              ? "oi-ov-diff__line oi-ov-diff__add"
              : line.startsWith("-") && !line.startsWith("---")
                ? "oi-ov-diff__line oi-ov-diff__del"
                : "oi-ov-diff__line"
        }
      >
        {line || " "}
      </span>
    ))

  return (
    <div className="oi-approval__preview">
      <pre className="oi-ov-code oi-ov-diff">{render(shown)}</pre>
      {hidden > 0 && (
        <details className="oi-approval__more">
          <summary>{`Show all ${lines.length} lines`}</summary>
          <pre className="oi-ov-code oi-ov-diff">{render(lines.slice(MAX_PREVIEW_LINES))}</pre>
        </details>
      )}
    </div>
  )
}

/** Commands and diffs stay readable at a glance; long ones expand on request. */
function CommandPreview({ command }: { command: string }) {
  const lines = command.replace(/\n$/, "").split("\n")
  const shown = lines.slice(0, MAX_PREVIEW_LINES)
  const hidden = lines.length - shown.length
  return (
    <div className="oi-approval__preview">
      <pre className="oi-ov-code">{shown.join("\n")}</pre>
      {hidden > 0 && (
        <details className="oi-approval__more">
          <summary>{`Show all ${lines.length} lines`}</summary>
          <pre className="oi-ov-code">{lines.slice(MAX_PREVIEW_LINES).join("\n")}</pre>
        </details>
      )}
    </div>
  )
}

const MAX_PREVIEW_LINES = 8

export function Approvals({ items }: { items: Permission[] }) {
  return (
    <section className="oi-approvals" aria-label="Approvals">
      {items.map((p) => (
        <Approval key={p.id} p={p} />
      ))}
    </section>
  )
}

function Approval({ p }: { p: Permission }) {
  return (
    <div className="oi-card" role="alertdialog" aria-label={`Allow ${p.tool}?`}>
      <div className="oi-approval__head">
        <h3 className="oi-approval__title">
          Allow <span className="oi-approval__tool">{p.tool}</span>?
        </h3>
        <p className="oi-approval__summary">
          {p.agent && <span className="oi-approval__agent">{p.agent} · </span>}
          {p.summary}
        </p>
      </div>
      {p.diff && <Diff text={p.diff} />}
      {!p.diff && p.command && <CommandPreview command={p.command} />}
      <div className="oi-actions">
        <span className="oi-actions__hint">
          {p.rules.length
            ? `Always saves: ${p.rules.join(", ")}`
            : "Allow once, or reject to have the agent try another way."}
        </span>
        <button type="button" className="oi-btn" onClick={() => void answerPermission(p.id, "reject")}>
          Reject
        </button>
        {p.rules.length > 0 && (
          <button type="button" className="oi-btn" onClick={() => void answerPermission(p.id, "always")}>
            Always allow
          </button>
        )}
        <button type="button" className="oi-btn oi-btn--primary" onClick={() => void answerPermission(p.id, "allow")}>
          Allow
        </button>
      </div>
    </div>
  )
}
