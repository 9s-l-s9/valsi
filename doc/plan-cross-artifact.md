# Following references in a plan

Press `C-c n RET` on a task line to visit the referenced file,
requirement or user story.

## Trace resolution

`valsi-plan-follow-trace` tries these references in order.

1. **Backtick path-ref** — `` `app/models/user.rb:42` `` → visit the file, jump
   to the line.
2. **Requirement trace** — `_Requirements: 1.2, 2.1_` → open the sibling
   `requirements.md` (or `spec.md`) and jump to the first matching EARS item
   (`1.2`). The sibling is discovered next to the current file (the Kiro
   `.kiro/specs/<name>/{tasks,requirements,design}.md` convention).
3. **Story tag** — `[US1]` → open `spec.md` and jump to the user story.

Requirement/story ids are matched as **whole tokens** (`\_<1.1\_>`), so `1.1`
never matches inside `11.1`.

File references resolve against the project root first, then the plan's own
directory. Lint, Flymake, navigation, stale checks, and terminal handoff use
this same order, including plans under `specs/`, `.kiro/specs/`, and `.planning/`.
Terminal prompts name the base directory and adjust plan-local references to
that base. AAP context bundles retain the paths as written in the document.
Flymake skips filesystem checks for remote buffers; explicit lint still checks
remote references when requested.

## Coverage

`valsi-plan-coverage` lists the tasks that cover each requirement.
It combines the ids cited in tasks with numbered acceptance criteria
such as `1.2` from the adjacent `requirements.md`. Highlighted rows
identify requirements with no tasks.

## Staleness

`valsi-plan-stale-check` lists tasks whose referenced files are newer
than the plan in `*valsi-plan-stale*`. This check uses file modification
times. Saving the plan clears older findings, and a fresh checkout can
change the timestamps.

## Project dashboard

`valsi-plan-dashboard` lists the project's plans, including `PLAN.md`,
`specs/*/tasks.md`, `.kiro/specs/*/tasks.md` and `.planning/*.md`. Each
row shows the dialect, progress and number of tasks in progress. Press
`RET` to visit the plan.

`valsi-plan-next-actionable` searches in document order for an open task
with satisfied dependencies and no subtasks other than cancelled ones.
To prepare a prompt for that task, see
[Sending a plan task to an agent](plan-agent.md).
