// Requests to run a tool, waiting for an answer: this session's and its
// sub-agents'. Cards sit above the composer.

import { answerPermission } from "../oi/actions"
import type { Permission } from "../oi/store"

/** A unified diff with its lines colored. */
function Diff({ text }: { text: string }) {
  const lines = text.replace(/\n$/, "").split("\n")
  return (
    <pre className="oi-ov-code oi-ov-diff">
      {lines.map((line, i) => (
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
      ))}
    </pre>
  )
}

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
        <span className="oi-approval__tool">{p.tool}</span>
        <p className="oi-approval__summary">
          {p.agent && <span className="oi-approval__agent">{p.agent} · </span>}
          {p.summary}
        </p>
      </div>
      {p.diff && <Diff text={p.diff} />}
      {!p.diff && p.command && <pre className="oi-ov-code">{p.command}</pre>}
      <div className="oi-actions">
        <span className="oi-actions__hint">
          {p.rules.length
            ? `Always saves: ${p.rules.join(", ")}`
            : "Allow once, or reject to have the agent try another way."}
        </span>
        <button type="button" className="oi-ov-btn" onClick={() => void answerPermission(p.id, "reject")}>
          Reject
        </button>
        {p.rules.length > 0 && (
          <button type="button" className="oi-ov-btn" onClick={() => void answerPermission(p.id, "always")}>
            Always allow
          </button>
        )}
        <button type="button" className="oi-ov-btn oi-ov-btn--primary" onClick={() => void answerPermission(p.id, "allow")}>
          Allow
        </button>
      </div>
    </div>
  )
}
