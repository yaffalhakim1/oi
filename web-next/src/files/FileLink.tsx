// Markdown anchor override. A link to a local file opens the file viewer;
// every other link keeps normal new-tab behavior.

import type { ReactNode } from "react"
import { FILE_HREF_PREFIX, fileRefFromHref } from "./parse"
import { openFile } from "./viewer-state"

interface FileLinkProps {
  href?: string
  title?: string
  children?: ReactNode
}

export function FileLink({ href, title, children }: FileLinkProps) {
  const ref = href ? fileRefFromHref(href) : null
  if (ref && href) {
    const inline = href.startsWith(FILE_HREF_PREFIX)
    const label = `Open ${ref.path}${ref.line ? `:${ref.line}` : ""}`
    return (
      <button
        type="button"
        className={`oi-file-ref${inline ? " oi-file-ref--inline" : ""}`}
        title={title || label}
        onClick={() => openFile(ref)}
      >
        {children}
      </button>
    )
  }
  if (href?.startsWith("#")) {
    return (
      <a href={href} title={title} className="openui-markdown-renderer-link">
        {children}
      </a>
    )
  }
  return (
    <a href={href} title={title} target="_blank" rel="noopener noreferrer" className="openui-markdown-renderer-link">
      {children}
    </a>
  )
}
