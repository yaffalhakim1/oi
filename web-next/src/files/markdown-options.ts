// Shared Markdown renderer options with GFM and file links. One object keeps
// OpenUI's renderer memo from rebuilding on every render.

import type { ComponentProps } from "react"
import type { MarkDownRenderer } from "@openuidev/react-ui"
import remarkGfm from "remark-gfm"
import { FileLink } from "./FileLink"
import { remarkFileLinks } from "./remark-file-links"

type MarkdownOptions = NonNullable<ComponentProps<typeof MarkDownRenderer>["options"]>

export const fileMarkdownOptions: MarkdownOptions = {
  remarkPlugins: [[remarkGfm, { singleTilde: false }], remarkFileLinks],
  components: { a: FileLink },
}
