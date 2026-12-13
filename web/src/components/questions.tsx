import { For, Show, createSignal } from "solid-js"
import { answerQuestion, dismissQuestion, type QuestionRequest } from "../state"

/** `question` tool calls waiting for answers: this session's and its sub-agents'. */
export function Questions(props: { items: QuestionRequest[] }) {
  return (
    <Show when={props.items.length}>
      <section class="approvals" aria-label="Questions">
        <For each={props.items}>{(q) => <QuestionCard request={q} />}</For>
      </section>
    </Show>
  )
}

function QuestionCard(props: { request: QuestionRequest }) {
  const [picked, setPicked] = createSignal<string[][]>(props.request.questions.map(() => []))
  const [typed, setTyped] = createSignal<string[]>(props.request.questions.map(() => ""))
  const [message, setMessage] = createSignal("")

  const toggle = (qi: number, label: string) => {
    const q = props.request.questions[qi]
    setPicked((all) =>
      all.map((list, i) => {
        if (i !== qi) return list
        if (!q.multiple) return [label]
        return list.includes(label) ? list.filter((x) => x !== label) : [...list, label]
      }),
    )
  }

  const type = (qi: number, text: string) => setTyped((all) => all.map((x, i) => (i === qi ? text : x)))

  const isPicked = (qi: number, label: string) => picked()[qi]?.includes(label) ?? false

  /** One list per question: the typed answer wins over the listed options. */
  const answers = () =>
    props.request.questions.map((q, i) => {
      const text = typed()[i].trim()
      const chosen = picked()[i]
      if (!q.multiple) return text ? [text] : chosen.slice(0, 1)
      return text ? [...chosen, text] : chosen
    })

  const submit = () => answerQuestion(props.request.id, answers())

  return (
    <div class="approval question" role="dialog" aria-label="Questions">
      <For each={props.request.questions}>
        {(q, qi) => (
          <fieldset class="question-item">
            <legend class="question-header">{q.header}</legend>
            <p class="question-text">{q.question}</p>
            <Show when={q.options.length}>
              <div class="question-options" role={q.multiple ? "group" : "radiogroup"} aria-label={q.question}>
                <For each={q.options}>
                  {(o) => (
                    <label class="question-option" data-picked={isPicked(qi(), o.label) || undefined}>
                      <input
                        type={q.multiple ? "checkbox" : "radio"}
                        name={`q-${props.request.id}-${qi()}`}
                        checked={isPicked(qi(), o.label)}
                        onChange={() => toggle(qi(), o.label)}
                      />
                      <span class="question-option-label">{o.label}</span>
                      <Show when={o.description}>
                        <span class="question-option-desc">{o.description}</span>
                      </Show>
                    </label>
                  )}
                </For>
              </div>
            </Show>
            <input
              class="input question-typed"
              placeholder="Or type your own answer"
              aria-label={`Your answer: ${q.question}`}
              value={typed()[qi()]}
              onInput={(e) => type(qi(), e.currentTarget.value)}
              onKeyDown={(e) => {
                if (e.key === "Enter") submit()
              }}
            />
          </fieldset>
        )}
      </For>
      <div class="approval-actions question-actions">
        <input
          class="input question-message"
          placeholder="Why dismiss? (optional, sent to the agent)"
          aria-label="Message to the agent"
          value={message()}
          onInput={(e) => setMessage(e.currentTarget.value)}
        />
        <button class="btn" onClick={() => dismissQuestion(props.request.id, message().trim())}>
          Dismiss
        </button>
        <button class="btn btn-solid" onClick={submit}>
          Send
        </button>
      </div>
    </div>
  )
}
