import { BookOpen, Bug, FileSearch, FlaskConical, GitPullRequest, ListTodo, Search, Wrench } from "lucide-react"

/** Starter prompts are filled into the composer, not sent, so the reader can edit first. */
const STARTERS = [
  {
    label: "Explain this project",
    prompt: "Explain this project: its structure, main entry points, and how the parts fit together.",
    icon: <BookOpen size={16} aria-hidden="true" />,
  },
  {
    label: "Find and fix a bug",
    prompt: "Look through this project for a real bug. Explain it, then fix it with the smallest safe change.",
    icon: <Bug size={16} aria-hidden="true" />,
  },
  {
    label: "Review my changes",
    prompt: "Review my uncommitted changes like a tech lead. List problems by severity and give concrete fixes.",
    icon: <GitPullRequest size={16} aria-hidden="true" />,
  },
  {
    label: "Run the tests",
    prompt: "Run the test suite. If anything fails, find the cause and fix it.",
    icon: <FlaskConical size={16} aria-hidden="true" />,
  },
  {
    label: "Add tests",
    prompt: "Find important behavior that has no test and add an end-to-end test for it.",
    icon: <ListTodo size={16} aria-hidden="true" />,
  },
  {
    label: "Refactor a file",
    prompt: "Find the file that is hardest to maintain and split it by responsibility.",
    icon: <Wrench size={16} aria-hidden="true" />,
  },
  {
    label: "Explain a function",
    prompt: "Pick an important function, explain what it does, its edge cases, and its risks.",
    icon: <FileSearch size={16} aria-hidden="true" />,
  },
  {
    label: "Search the code",
    prompt: "Ask me for a symbol or string, then find where it is defined and used.",
    icon: <Search size={16} aria-hidden="true" />,
  },
]

export function HomeStarters({ onPick }: { onPick: (prompt: string) => void }) {
  return (
    <div className="oi-starters">
      <div className="openui-agent-conversation-starter openui-agent-conversation-starter--card oi-starters__grid">
        {STARTERS.map((s) => (
          <button
            key={s.label}
            type="button"
            className="openui-agent-conversation-starter-item-card oi-starter"
            onClick={() => onPick(s.prompt)}
          >
            <span className="openui-agent-conversation-starter-item-card__icon">{s.icon}</span>
            <span className="openui-agent-conversation-starter-item-card__text">{s.label}</span>
          </button>
        ))}
      </div>
    </div>
  )
}
