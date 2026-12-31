// Turns inline code that names a local file into a link node, so the Markdown
// renderer routes it through FileLink and the file viewer. URLs, flags and API
// routes stay plain code because fromInlineCode rejects them.

import { fileHref, fromInlineCode } from "./parse"

// The tree shape we walk. remark's Node type is not a direct dependency, and
// the transformer only reads type, value and children.
interface MdNode {
  type?: string
  value?: string
  url?: string
  children?: MdNode[]
}

function transform(node: MdNode): void {
  if (!Array.isArray(node.children)) return
  for (let i = 0; i < node.children.length; i++) {
    const child = node.children[i]
    if (child?.type === "inlineCode" && typeof child.value === "string") {
      const ref = fromInlineCode(child.value)
      if (ref) {
        node.children[i] = { type: "link", url: fileHref(ref), children: [child] }
      }
      continue
    }
    if (child?.type === "link") continue
    transform(child)
  }
}

export function remarkFileLinks() {
  return (tree: MdNode) => transform(tree)
}
