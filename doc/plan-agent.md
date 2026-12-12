# Sending a plan task to an agent

Run `M-x valsi-plan-dispatch-task` on a task line, or use
`M-x valsi-plan-dispatch-next` to find the next actionable task.
Valsi skips tasks with unmet dependencies or active subtasks.
If no open task qualifies, Valsi leaves the agent prompt untouched.

## Dispatch

If several agents are running in the project, choose a recipient.
With one agent Valsi uses that session. With none it starts `primary`.
The [workspace](guide.md#working-across-repositories) shows the task
reference beside the agent's name when the task has an id.

Review the prompt in the terminal before submitting it. It includes the
task and its source, enclosing group or phase, file references, dependencies,
requirements, steps and `**Verify:**` block when present. File references
provide context. The agent may inspect other files. The agent CLI loads
its own [instruction files](instruction.md).

If the terminal times out during startup, check that it is ready for
input and retry.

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

## Review a proposed plan

In the original plan, run `M-x valsi-plan-review-update` or
`M-x valsi-plan-distill` and choose the proposed plan file. Valsi
shows one row per added, changed or removed task.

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
