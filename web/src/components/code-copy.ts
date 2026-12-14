// Copy control on every fenced code block in the transcript.
//
// The markup comes from the model and goes through DOMPurify, which forbids
// <button>, so the control is built in the DOM after the HTML lands rather than
// written into the Markdown. Each block is wrapped so the button sits still
// while a wide block scrolls under it.

const RESET_MS = 2000

/** Marked ends a fenced block with a newline: copy the code, not the fence's gap. */
function codeText(el: HTMLElement): string {
  return (el.textContent ?? "").replace(/\n$/, "")
}

/** The clipboard needs a secure context, and the daemon is often plain http. */
async function copyText(text: string): Promise<boolean> {
  try {
    if (navigator.clipboard?.writeText) {
      await navigator.clipboard.writeText(text)
      return true
    }
  } catch {
    // fall through to the selection fallback
  }
  const sink = document.createElement("textarea")
  sink.value = text
  sink.readOnly = true
  sink.className = "copy-sink"
  document.body.append(sink)
  sink.select()
  let ok = false
  try {
    ok = document.execCommand("copy")
  } catch {
    ok = false
  }
  sink.remove()
  return ok
}

function control(pre: HTMLElement, code: HTMLElement): HTMLElement {
  const wrap = document.createElement("div")
  wrap.className = "code-block"
  const button = document.createElement("button")
  button.type = "button"
  button.className = "code-copy"
  button.setAttribute("aria-label", "Copy code")
  const label = document.createElement("span")
  label.textContent = "Copy"
  const said = document.createElement("span")
  said.className = "visually-hidden"
  said.setAttribute("role", "status")
  button.append(label, said)

  let timer = 0
  button.addEventListener("click", async () => {
    if (!(await copyText(codeText(code)))) {
      said.textContent = "Could not copy"
      return
    }
    button.dataset.copied = ""
    label.textContent = "Copied"
    said.textContent = "Copied to clipboard"
    clearTimeout(timer)
    timer = window.setTimeout(() => {
      delete button.dataset.copied
      label.textContent = "Copy"
      said.textContent = ""
    }, RESET_MS)
  })

  pre.replaceWith(wrap)
  wrap.append(pre, button)
  return wrap
}

/**
 * Adds the copy control to each fenced block under `root`. Idempotent, so the
 * caller may run it on every token of a streaming message.
 */
export function decorateCodeBlocks(root: HTMLElement): void {
  for (const pre of root.querySelectorAll<HTMLElement>("pre")) {
    if (pre.dataset.copy || pre.parentElement?.classList.contains("code-block")) continue
    const code = pre.querySelector("code")
    // a Mermaid fence becomes a diagram, not code
    if (!code || code.classList.contains("language-mermaid") || code.classList.contains("lang-mermaid")) continue
    pre.dataset.copy = ""
    control(pre, code)
  }
}
