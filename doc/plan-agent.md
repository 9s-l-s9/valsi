# Plan × agent — dispatch, verify, review (rung 6)

This is the payoff: the flagship grammar can hand a structured task to the
user's selected terminal agent. A task remains a **context-rich, verifiable unit
of work**, and proposed task-state changes land as a **reviewable node-diff**,
never a silent overwrite. The bridge is client-side and is *not* part of AAP.

## Dispatch

`valsi-plan-dispatch-task` (on a task line):

1. **Assembles a context bundle** (`valsi-plan-context-bundle`) — the task id and
   description, its enclosing group/phase, its file manifest (path-refs on the
   task and in its `**Files:**` meta), dependencies, requirement traces, step
   sub-bullets, and the `**Verify:**` block.
2. **Renders a dispatch prompt** (`valsi-plan-bundle->prompt`) from the bundle.
3. **Adds the task source and a manifest note** to the prompt. The manifest is
   context, not a filesystem allow-list; a normal coding agent may inspect
   other project files when needed. Instruction files (`AGENTS.md`,
   `CLAUDE.md`, …) are **not** copied into the prompt: the agent CLI owns its
   context and loads them itself (ADR 0006), so pasting them would duplicate
   that context. In an instruction file, `valsi-instruction-effective-at-point`
   shows the nearest-wins scope that applies.
4. **Selects the recipient** when more than one agent is running in this
   project, including when one is named `primary`. The only live agent
   receives the prompt directly. With none running, Valsi starts `primary`.
5. **Pastes for review** and labels the receiving agent in `valsi-agents`
   with the task reference. Submission remains a separate user action.
   If startup paste readiness times out, check the terminal and retry.

Pi can provide richer artifact resolution through the Valsi extension and AAP.
Other CLIs may use a future MCP/AAP face. Valsi never scrapes terminal output to
infer that a task completed; the user invokes node review explicitly.

`valsi-plan-dispatch-next` composes `next-actionable` with `dispatch-task`: it
jumps to the first open task whose dependencies are satisfied and prepares the
agent handoff. If all open tasks are blocked, it reports that and does not
prepare a prompt.

## Verify

`valsi-plan-run-verification` extracts the first backtick command from the task's
`**Verify:**` meta and presents it in the minibuffer for review and editing.
Accepting the prompt runs the command asynchronously in `compilation-mode`,
from the project root (or the plan's directory outside a project). Cancelling
the prompt runs nothing. Verification metadata belongs to its own task; it is
not inherited from a parent or borrowed from a child.

`valsi-plan-complete-with-verification` runs that command and marks the task done
**only on success** (exit 0), provided the original task and its subtree are
still unchanged. Moving point or editing another task during the run cannot
redirect completion. Failure, cancellation, a closed source buffer, or edits
to the task leave it unchanged; output remains in the compilation buffer.
Each invocation has its own output buffer, so concurrent checks stay separate.

## Review — the node-diff

After an agent edits a plan, `valsi-plan-review-update` prompts for the proposed
plan file and shows a **task-level
structural diff** (`valsi-plan-diff`) rather than a raw text diff:

```
Valsi plan review  [t] toggle  [a] accept-all  [r] reject-all  [RET] apply  [q] quit

  [x] ~ - [ ] T014 …  =>  - [x] T014 …        ; state open -> done
  [x] + - [ ] T017 new task                    ; added
  [x] ~ - [ ] T009 …  =>  - [ ] T009 … edited  ; description changed
```

Changes are **keyed by task id**. Each id must be unique in both plans.
Examples in fenced code blocks do not count as tasks. Use `t` to toggle a
row and `RET` to apply the selected changes together.

- A modification updates the task line in place. Additions go at the end of
  the plan. Changes to steps or metadata alone do not generate review rows.
- A removal lists the task's own steps, requirement traces and metadata
  alongside the task line. Accepting it removes those lines together, so a
  verification command cannot pass to the preceding task. A nested task
  with its own id has a separate row if it also disappears.
- Headings, prose, fenced examples and tasks without ids stay intact.

Review covers the entire plan, including text outside a narrowed region.
Applying edits preserves the source buffer's restriction and Browse state.
If the source changed after review opened, start a fresh review. Rejecting
all rows leaves the source untouched, including any edits made meanwhile.

## Distill

`valsi-plan-distill` is retained for structured backends that explicitly return
a task result. It proposes a **done-marking node-diff**
(`valsi-plan-distill-done`) for review. It must not scrape terminal cells, scan
private session files, or create a parallel transcript. With a terminal-only
backend, the user opens node review explicitly.

## Trying it

Open a real Spec-Kit `specs/NNN/tasks.md`, put point on the next actionable
task, and run `M-x valsi-plan-dispatch-next`. Review the prepared prompt in the
agent terminal and submit it using the CLI's normal key. After the work and
verification, accept or reject any structured node proposal. The file on disk
remains ordinary Markdown a plain editor reads unchanged.

> Pi is the default tested terminal agent; OpenAI Codex via a ChatGPT
> subscription is the no-API-key acceptance path. Credentials and sessions stay
> with Pi. Bundle assembly, prompt rendering, verify extraction, node-diff, and
> apply remain pure and covered by ERT with no network.
