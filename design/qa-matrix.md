# Testing Valsi

## Automated checks

| Command | Scope |
| --- | --- |
| `make check` | Byte compilation, Checkdoc, release metadata and ERT |
| `make conformance` | [AAP conformance](../doc/aap-spec.md#9-conformance) |
| `make test-extension` | Pi extension tests |
| `make check-all` | Emacs and Pi extension checks |
| `make guix-check-all` | Both suites in Guix environments |
| `make benchmark` | Initial display latency and refresh times |

`make coverage` runs ERT under Edebug. The report in `coverage.json`
lists evaluation counts and missed source lines. It excludes branch
coverage, subprocesses and external programs. Use `COVERAGE_FILES`
and `TESTS` to select space-separated lists of source and test files.
Use `COVERAGE_REPORT` to change the output path.

## Interactive checks

Run `emacs -Q -L lisp -l valsi-demo.el` to open the sample plan.
Use copies of files from [the fixtures](../test/fixtures) for editing
checks. For terminal checks, follow the [agent setup](../doc/guide.md#installation).
Press `C-c n m` for the commands available in a document.

### Plans and tasks

| Check | Steps | Expect |
|---|---|---|
| Dialect detect | Open the Kiro and Spec-Kit tasks in `test/fixtures/` and use `M-x valsi-detect` | Valsi identifies each plan |
| Highlighting | Open a plan with dependencies and completed tasks | Completed tasks are dimmed and dependencies stand out |
| Navigation | Use `C-c n n`, `C-c n p` and `C-c n g` | Point moves to the next, previous or selected task |
| State | Cycle a checkbox with `C-c n t`, then block the task | The checkbox cycles through three states and blocking adds a reason |
| Structure | Insert and split a task, then renumber a Spec-Kit plan | One undo reverses both the new numbering and the corresponding reference changes |
| Diagnostics | Add a missing dependency and a cycle with Flymake enabled | Both problems appear inline |
| Coverage | Open a plan beside a requirements file | The coverage table identifies requirements with no tasks |
| Staleness | Save a referenced file after the plan | The stale check lists the affected task |
| Dashboard | Run `M-x valsi-plan-dashboard` and press `RET` on a row | The selected plan opens |
| Dispatch (agent) | `M-x valsi-plan-dispatch-next` | The prompt contains the next actionable task and waits for submission |

### Instruction (AGENTS.md / CLAUDE.md)

| Check | Steps | Expect |
|---|---|---|
| Scope tree | Open an `AGENTS.md` file with nested headings | Valsi recognizes the heading path |
| Effective-at-point | Run `M-x valsi-instruction-effective-at-point` in a Cursor rule | The applicable glob appears |
| Imports | Include a missing import and a cycle | The graph marks the missing file and stops at the cycle |
| Lint | Check a broken import and a rule with no scope | Both problems appear in the report |
| Sync | Sync twice from the same source | Local text survives and the second sync makes no changes |

### Prompt-file (SKILL.md / subagents / commands)

| Check | Steps | Expect |
|---|---|---|
| Type | Open a skill, a subagent and a command | Each shows the fields for its own type |
| Dashboard | Inspect a file with an extra field | The field table distinguishes required, optional and unknown keys |
| Validation | Omit `description` from a skill and add an unknown key | The check reports both problems |
| Completion | Complete a key in existing frontmatter | Only missing keys are offered |
| Matching | Try an example request with `M-x valsi-promptfile-test-fire` | The result reflects keyword overlap |
| Scaffold | Create a skill directory | It contains `SKILL.md`, `scripts/`, `references/` and `assets/` |

### Memory

| Check | Steps | Expect |
|---|---|---|
| Detection | Open `MEMORY.md` and a record | Valsi distinguishes the index from the record and reads its type |
| Dashboard | Press `RET` on a row in the index dashboard | The record opens |
| Links | Follow a link and list backlinks | The source appears in the list |
| Duplicates | Add two pointers to the same file | Both are reported and neither is removed |
| Stale entries | Delete a target and leave a dangling link | Both problems appear in the report |

### Cross-artifact graph

| Check | Steps | Expect |
|---|---|---|
| References | Run `M-x valsi-graph` in a project with several document types | Imports, links, index entries, paths and traces share one table |
| Phases | Include consecutive sprints in a plan | The graph connects each sprint to its successor |
| Navigation | Press `RET` on a row | The source document opens |
| Extension | Register a function with `valsi-graph-register-edge-source` | The graph includes its connections |

### Projects and agents

| Check | Steps | Expect |
|---|---|---|
| Application hub | `M-x valsi-hub` | The hub lists documents, warnings and agents for the current project |
| Window size | Resize a frame showing the hub and a plan | The sidebar hides when space is too narrow for the source |
| Direct keys | Try navigation and folding in the hub | Single keys work there and remain available for typing in source and terminal buffers |
| Refresh | Fold a section, scroll and change a file externally | The affected row updates without losing point, folds or scroll position |
| Theme | Switch between light and dark themes | Warnings stand out and labels remain legible |
| Live updates | Edit a document, create another externally and press `g` | Both changes appear and a full refresh agrees with the live results |
| Unsaved changes | Change a modified buffer's file externally | The hub marks the conflict and preserves unsaved text |
| Project navigation | Open files, directories and the configured file tree from the hub | Each action invokes the corresponding Emacs command |
| Terminal | Run `M-x valsi-agent` | Eat starts the configured CLI in the project root and renders its control sequences |
| Input | Try typing, yanking, arrows, Return, Escape, `C-c`, `C-d`, slash commands and copying | Input reaches the CLI once and the Valsi prefix remains available |
| Layout | Open the hub, document index and agent separately, then use `M-x valsi-agent-with-artifacts` | Each view works independently and leaving the combined view restores the previous windows |
| Access | Ask for a project task without attaching a file | The CLI applies its own permissions |
| Handoff | Send a task reference | The reference appears in the prompt and waits for submission |
| Backends | Try Pi, Codex, Claude and a custom CLI | Each terminal accepts input and only supported status reports appear |
| Plan review | Run `M-x valsi-plan-review-update` with a proposed plan and reject all changes | The original buffer stays unchanged |
| Preview | In the workspace, press `SPC`, move with `n` or `p`, then press `q` | The preview follows the selection and unseen results remain pending |
| Draft | Use `E`, type two lines and press `C-c C-c` when the terminal is ready | The selected agent receives both lines once and waits for submission |
| Pi login | Start Pi in Eat and use its login command | Pi handles authentication in its own interface |
| Pi resume | Complete a turn, restart Emacs and reopen the same named session | Pi resumes the conversation |

## Partial matches and edits

- Disable `valsi-artifact-minor-mode` and check that the buffer and file
  contents remain byte-identical.
- Open a partially structured document from each family. Check that it
  stays editable and that commands requiring missing structure are absent.
- Register a grammar with `grammar/register` and query symbols in a file
  that is already open. The new symbols should appear immediately.
