# Prompts, commands and skills

## Mentions

- `@path` attaches a file. `@path:10-20` attaches a range. `@dir/` attaches a listing. `@image.png` attaches the image.
- Quote paths that contain spaces: `@"my notes.md"`.
- oi attaches up to 20 files and 1 MB of content. oi skips files that a `read(...)` deny rule covers.

## Built-in commands

- `/compact [instructions]` summarizes the conversation now. oi also summarizes the conversation automatically when the context fills up (see [Context](tools.md#context)).
- `/plan [task]` plans the task and creates an implementation plan artifact for review. The model does not edit files until you approve the plan.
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

`$ARGUMENTS` is everything after the command. `$1`..`$9` are its words. If the command has no placeholders, oi appends the arguments. Plugins can add commands with `oi.registerCommand`.

## Skills

A skill is a folder with a `SKILL.md` file and any files it uses. The `SKILL.md` file contains frontmatter with `name` and `description`. The frontmatter is followed by instructions. By default, oi looks in `~/.agents/skills/`, `~/.config/oi/skills/`, `.agents/skills/` and `.oi/skills/`. A later skill replaces an earlier skill of the same name.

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

- `shared_roots`: set it to `false` to skip `~/.agents/skills/` and `.agents/skills/`. A repository's `.oi/config.json` can disable shared roots. It cannot re-enable them after your user configuration disables them.
- `exclude`: skill names to suppress across all roots. Exclusions accumulate across configuration files. A repository cannot clear your exclusions.
- `roots`: additional skill directories. oi scans them after the built-in roots. Paths from `.oi/config.json` must be subdirectories inside the project.

Run `oi doctor` to inspect loaded skills and active roots. It also reports broken symlinks, unreadable targets, missing `SKILL.md` files, and invalid frontmatter.

The system prompt lists the name, description, and path of each skill. If a task matches a skill, the model reads `SKILL.md` with `read`. The `skill` tool loads the same text in one call. You can also run a skill directly with `/name task`. The `/skills` command lists the installed skills.

Commands, skills and agent profiles load at startup. Run `/reload` after changing them.
