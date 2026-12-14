# Prompts, commands and skills

## Mentions

- `@path` attaches a file. `@path:10-20` attaches a range, `@dir/` a listing, `@image.png` the image.
- Quote paths with spaces: `@"my notes.md"`.
- Up to 20 files and 1 MB are attached. Files a `read(...)` deny rule covers are skipped.

## Built-in commands

- `/compact [focus]` summarizes the conversation now. It also happens automatically when the context fills up (see [Context](tools.md#context)).
- `/mcp__server__prompt args` runs an MCP prompt.

## Custom commands

Put Markdown files in `~/.config/oi/commands/` or `.oi/commands/`. `review.md` becomes `/review`, and `git/commit.md` becomes `/git:commit`.

```markdown
---
description: Review a change for bugs
argument-hint: <path>
model: openai/gpt-6.2-sol        # optional
---
Review the changes in $1 for correctness bugs. Context: $ARGUMENTS
```

`$ARGUMENTS` is everything after the command, and `$1`..`$9` are its words. Without placeholders, the arguments are appended. Plugins can add commands with `oi.registerCommand`.

## Skills

A skill is a folder with a `SKILL.md` (frontmatter `name` and `description`, then instructions) and any files it uses. By default oi looks in `~/.agents/skills/`, `~/.config/oi/skills/`, `.agents/skills/` and `.oi/skills/` (a later skill replaces an earlier one of the same name).

You can configure skill discovery in `~/.config/oi/config.json`, `.oi/config.json`, or `~/.config/oi/projects.json`:

```json
{
  "skills": {
    "shared_roots": false,
    "exclude": ["noisy-skill"],
    "roots": ["~/team-skills", "tools/skills"]
  }
}
```

- `shared_roots`: set to `false` to skip `~/.agents/skills/` and `.agents/skills/`. A repository's `.oi/config.json` may disable shared roots, but cannot re-enable them after your user config disabled them.
- `exclude`: skill names to suppress across all roots. Exclusions accumulate across config files so a repository cannot clear your exclusions.
- `roots`: additional skill directories, scanned after the built-in roots. Paths from `.oi/config.json` are restricted to subdirectories inside the project.

Run `oi doctor` to inspect loaded skills, active roots, and any broken symlinks, unreadable targets, missing `SKILL.md` files, or invalid frontmatter.

The system prompt lists each skill's name, description and path. The model reads `SKILL.md` with `read` when a task matches; the `skill` tool loads the same text in one call. You can also run one directly with `/name task`. `/skills` lists them.

Commands, skills and agent profiles load at startup. Run `/reload` after changing them.
