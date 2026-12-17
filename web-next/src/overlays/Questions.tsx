// `question` tool calls waiting for answers: this session's and its
// sub-agents'. Each request is one card with one fieldset per question.

import { useState } from "react"
import { answerQuestion, dismissQuestion } from "../oi/actions"
import type { QuestionRequest } from "../oi/store"

export function Questions({ items }: { items: QuestionRequest[] }) {
  return (
    <section className="oi-questions" aria-label="Questions">
      {items.map((q) => (
        <QuestionCard key={q.id} request={q} />
      ))}
    </section>
  )
}

function QuestionCard({ request }: { request: QuestionRequest }) {
  const [picked, setPicked] = useState<string[][]>(() => request.questions.map(() => []))
  const [typed, setTyped] = useState<string[]>(() => request.questions.map(() => ""))
  const [message, setMessage] = useState("")

  const toggle = (qi: number, label: string) => {
    const q = request.questions[qi]
    setPicked((all) =>
      all.map((list, i) => {
        if (i !== qi) return list
        if (!q.multiple) return [label]
        return list.includes(label) ? list.filter((x) => x !== label) : [...list, label]
      }),
    )
  }

  const type = (qi: number, text: string) => {
    setTyped((all) => all.map((x, i) => (i === qi ? text : x)))
  }

  const isPicked = (qi: number, label: string) => picked[qi]?.includes(label) ?? false

  /** One list per question: the typed answer wins over the listed options. */
  const answers = () =>
    request.questions.map((q, i) => {
      const text = typed[i].trim()
      const chosen = picked[i] ?? []
      if (!q.multiple) return text ? [text] : chosen.slice(0, 1)
      return text ? [...chosen, text] : chosen
    })

  const submit = () => void answerQuestion(request.id, answers())

  return (
    <div className="oi-card oi-question" role="dialog" aria-label="Questions">
      {request.questions.map((q, qi) => (
        <fieldset className="oi-question__item" key={qi}>
          <legend className="oi-question__header">{q.header}</legend>
          <p className="oi-question__text">{q.question}</p>
          {q.options.length > 0 && (
            <div
              className="oi-question__options"
              role={q.multiple ? "group" : "radiogroup"}
              aria-label={q.question}
            >
              {q.options.map((o) => (
                <label className="oi-question__option" key={o.label} data-picked={isPicked(qi, o.label) || undefined}>
                  <input
                    type={q.multiple ? "checkbox" : "radio"}
                    name={`oi-q-${request.id}-${qi}`}
                    checked={isPicked(qi, o.label)}
                    onChange={() => toggle(qi, o.label)}
                  />
                  <span className="oi-question__option-body">
                    <span className="oi-question__option-label">{o.label}</span>
                    {o.description && <span className="oi-question__option-desc">{o.description}</span>}
                  </span>
                </label>
              ))}
            </div>
          )}
          <input
            className="oi-input"
            placeholder="Or type your own answer"
            aria-label={`Your answer: ${q.question}`}
            value={typed[qi] ?? ""}
            onChange={(e) => type(qi, e.target.value)}
            onKeyDown={(e) => {
              if (e.key === "Enter" && !(e.nativeEvent as KeyboardEvent).isComposing) {
                e.preventDefault()
                submit()
              }
            }}
          />
        </fieldset>
      ))}
      <div className="oi-actions">
        <input
          className="oi-input oi-question__message"
          placeholder="Why dismiss? (optional, sent to the agent)"
          aria-label="Message to the agent"
          value={message}
          onChange={(e) => setMessage(e.target.value)}
        />
        <button
          type="button"
          className="oi-ov-btn"
          onClick={() => void dismissQuestion(request.id, message.trim())}
        >
          Dismiss
        </button>
        <button type="button" className="oi-ov-btn oi-ov-btn--primary" onClick={submit}>
          Send
        </button>
      </div>
    </div>
  )
}
