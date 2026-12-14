// A sub-agent's report as the page shows it: a structured report (the JSON a
// child returns for an `output_schema`) as labelled fields, anything else as
// prose. Both the composer chip and the child's own transcript render it, so one
// long JSON line never appears as an escaped blob.

import { createEffect, createMemo, For, Show } from "solid-js"
import { decorateCodeBlocks } from "./code-copy"
import { renderMarkdown } from "../markdown"
import { looksMarkdown, parseReportJson } from "../report"

/** A report's prose: Markdown when it uses Markdown syntax, plain text otherwise. */
function ReportText(props: { text: string }) {
  const html = createMemo(() => (looksMarkdown(props.text) ? renderMarkdown(props.text) : ""))
  let host: HTMLDivElement | undefined
  createEffect(
    () => html(),
    (text) => {
      if (text && host) decorateCodeBlocks(host)
    },
  )
  return (
    <Show when={html()} fallback={<p class="subagent-text">{props.text}</p>}>
      <div class="prose" ref={host} innerHTML={html()} />
    </Show>
  )
}

/** One report value: objects keep their keys, arrays their order, strings are prose. */
function ReportValue(props: { value: unknown }) {
  const kind = () =>
    Array.isArray(props.value) ? "list" : props.value !== null && typeof props.value === "object" ? "fields" : "scalar"
  return (
    <Show when={kind() === "list"} fallback={<ReportMiddle value={props.value} kind={kind()} />}>
      <ol class="report-list">
        <For each={props.value as unknown[]}>{(item) => <li><ReportValue value={item} /></li>}</For>
      </ol>
    </Show>
  )
}

function ReportMiddle(props: { value: unknown; kind: string }) {
  return (
    <Show when={props.kind === "fields"} fallback={<ReportScalar value={props.value} />}>
      <dl class="report-fields">
        <For each={Object.entries(props.value as Record<string, unknown>)}>
          {([key, value]) => (
            <>
              <dt>{key}</dt>
              <dd>
                <ReportValue value={value} />
              </dd>
            </>
          )}
        </For>
      </dl>
    </Show>
  )
}

function ReportScalar(props: { value: unknown }) {
  const text = () => (props.value === null ? "null" : String(props.value))
  return (
    <Show when={typeof props.value === "string"} fallback={<code class="report-scalar">{text()}</code>}>
      <ReportText text={text()} />
    </Show>
  )
}

export function Report(props: { text: string }) {
  const json = createMemo(() => parseReportJson(props.text))
  return (
    <Show when={json() !== null} fallback={<ReportText text={props.text} />}>
      <ReportValue value={json()} />
    </Show>
  )
}
