# Editing and checking plans

Press `C-c n m` in a plan to see the commands available for its format.
Edits update the Markdown directly. You can undo a split, move,
renumbering or subtree completion in one step.

## State

| Command | Effect |
|---|---|
| `valsi-plan-toggle` | Cycle the task at point: open → in-progress (`- [-]`) → done → open. |
| `valsi-plan-complete-with-children` | Mark the task **and every descendant task** done (Kiro interior tasks). Length-preserving, one undo group. |
| `valsi-plan-block` | Record a `- Blocked: <reason> (<date>)` child bullet under the task. |

## Structure

| Command | Effect |
|---|---|
| `valsi-plan-insert-task` | Insert a new open task after point, numbered in the buffer's dialect (`Tnnn` for Spec-Kit, next integer for Kiro, unnumbered otherwise). |
| `valsi-plan-split-task` | Split the task at point in two — text after point becomes a new numbered task below. |
| `valsi-plan-promote-step` | Turn a plain step bullet (`- text`) into a full task with a new dialect id. |
| `valsi-plan-demote-task` | Turn a task into a plain step bullet, dropping the checkbox and id. |
| `valsi-plan-move-task-up` / `-down` | Swap two sibling tasks with their subtrees. Both subtrees must fit within the current buffer restriction. Valsi checks dependencies between all tasks in the two subtrees, including descendants. |

### Renumbering

`valsi-plan-renumber` numbers Spec-Kit tasks in document order and updates
their `(depends on …)` references in a **single undo group**. When `T009`
becomes `T002`, its child `T009.1` becomes `T002.1`. The command computes
all replacements from the original ids and leaves prose and code fences intact.

Widen the buffer before renumbering (`C-x n w`). A partial plan can hide ids
and references that the command must consider together. Valsi also refuses
to renumber other dialects, duplicate ids, or subtasks without a parent id.

### Dependencies

`valsi-plan-add-dep` adds a `depends on` reference to the task at point,
merging into an existing `(depends on …)` group when present. It **refuses to
create a cycle**: before adding `A depends on B`, it checks whether `B` already
transitively depends on `A` and aborts if so.

## Lint

`valsi-plan-lint` reports these problems in `*valsi-plan-lint*`.

- **duplicate ids**
- **dangling deps** — a `depends on` reference to an id that does not exist
- **dependency cycles** — a task that transitively depends on itself
- **interior-state contradictions** — a task marked done whose effective state
  (derived from its children) is not done
- **unknown state chars** — a checkbox char outside the recognized set
- **missing manifest files** — a done task whose backtick path-refs no longer
  resolve on disk
- **placeholders** — `TXXX`, `NEEDS CLARIFICATION`, `[FEATURE NAME]`

### Live diagnostics (flymake)

`valsi-plan-flymake-setup` registers a [flymake](https://www.gnu.org/software/emacs/manual/html_node/flymake/)
backend that surfaces the same findings inline as you edit, anchored to the
offending task line. In remote buffers, run `valsi-plan-lint` explicitly
to check for missing files.
