# Valsi user guide

Use this guide to set up [Valsi](../README.md), work with agents, and
review project documents. Run shell commands from the repository root.

## Quick start

From the checkout, open the sample plan in Emacs:

```sh
emacs -Q -L lisp -l valsi-demo.el
```

On task 1.2 in [the sample plan](../examples/PLAN.md), press `C-c n t`.
Its checkbox changes from `[ ]` to `[-]`. With Guix, `make run` opens the same demo.

## Demo walkthrough

The [video](demo/valsi.mp4?raw=true) follows a change to a sample Emacs Lisp
package, `checklist.el`. The parser and the Texinfo manual live in separate
repositories. The recording uses [Nano Emacs](https://github.com/rougier/nano-emacs),
Markdown mode and Eat. Local scripts supply the terminal replies and status
reports. The echo area shows each Valsi command and its keys.

| Time | Keys | What happens |
| --- | --- | --- |
| 0:00 | `C-c n A` | Open the workspace. The parser agent changes from working to needs input. |
| 0:05 | `SPC` | Preview the question. Should both `[x]` and `[X]` count as done? |
| 0:09 | `RET` | Open the terminal, type “Yes, accept both.” and press Return to send. |
| 0:17 | `C-c n b`, then `t` | After the checks pass, return to task T002 in Browse and mark it complete. |
| 0:22 | `C-c n A`, then `n` | Return to the workspace and select the writer in `checklist-doc`. |
| 0:25 | `E` | Draft a prompt asking the writer to document both forms in `checklist.texi`. |
| 0:33 | `C-c C-c` | Paste the draft into the terminal and review it. |
| 0:35 | `RET` | Send the prompt. The writer returns a Texinfo example. |

## What you can do

- **Work across project knowledge.** A Magit-like project hub, family dashboards
  and a cross-artifact graph bring plans, instructions, skills and decisions
  together. Navigate elements, follow references and find actionable tasks.
- **Give your conventions their own tools.** Define or redefine a grammar while
  Emacs runs. Recognizers attach structure, views, actions and keymaps to the
  document types your project actually uses.
- **Keep context close to the work.** Run an agent CLI in an Emacs terminal,
  hand it explicit artifact context and use structured review views for edits.
  The CLI owns its tools and sessions; Valsi owns the artifact workspace.
- **Review text, PDFs and images in place.** Comment on a passage or a
  diagram, edit a reply or leave a voice note. The source stays unchanged.

## How it fits together

```text
Markdown + grammar -> structured nodes -> views, actions, keymaps
```

Grammars describe the structure they recognize. A partially matching document
gets the functions its recognized structure supports, and unrecognized text
remains intact. You can adopt Valsi incrementally and extend it as your project
conventions develop.

The parser, grammar registry and node model sit behind the Agent Artifact
Protocol (AAP) boundary. The current implementation runs inside Emacs; the Emacs
client turns that model into editable buffers, dashboards and review views.
See the [architecture](architecture.md) for the boundaries and extension model.

Valsi is for developers who treat the plans and decisions around their code as
part of the engineering work, and enjoy building an editor environment around
that knowledge.

## Requirements

See the [package header](../lisp/valsi.el#L6) for the minimum Emacs
version. Install markdown-mode for Markdown highlighting. To run agents,
install [Eat](https://codeberg.org/akib/emacs-eat) and an agent CLI.
Pi is the default. Codex CLI and Claude Code also work.
The comment store and the headless AAP server need native JSON, which
Emacs 29 has only when built with libjansson (`json-available-p`).

## Installation

Add the checkout to your Emacs init file. Replace the example path with
the absolute path to the checkout's `lisp` directory.

    (add-to-list 'load-path "/path/to/valsi/lisp")
    (require 'valsi)
    (valsi-global-mode 1)

Evaluate these forms or restart Emacs. Inside a project, open
`M-x valsi-agents`, press `N`, name the session and choose a backend. See
[Working across repositories](#working-across-repositories) for the
workspace keys and [Draft a prompt](#draft-a-prompt) for the editor.

Guix users can build the package or enter a development environment
with the included [package definition](../valsi.scm).

    guix build -f valsi.scm
    guix shell -D -f valsi.scm -- make check

## Usage

Press `H` in a Valsi panel or in Browse to see the keys available here.
While editing, commenting in a source file or typing in an agent terminal,
use `C-c n h`. Select a row with `n` or `p` and press `RET`, or click it,
to read the command documentation. `H` or `q` closes the key list.

Press `L` in the key list or run `M-x valsi-toggle-key-hints` to hide or
restore the short legends and header hints across open views. To start
without them, set `(setq valsi-show-key-hints nil)`. The optional command
rail has its own setting, `valsi-app-auto-command-rail`.

Panel actions underline when you move the pointer over them. File
conflicts and warnings stand out by their status label. For extra details
such as comment timestamps, image coordinates, release dates and project
statistics, set `(setq valsi-show-metadata t)` and reopen the view.
This only affects display. Saved comments retain their timestamps.

`valsi-global-mode` activates the matching grammar when you visit a
recognized artifact:

| File                                        | Grammar                 |
|---------------------------------------------|-------------------------|
| `PLAN.md`, `specs/*/tasks.md`               | plan/tasks (5 dialects) |
| `AGENTS.md`, `CLAUDE.md`, `.cursor/rules/*` | instruction             |
| `SKILL.md`, subagents, commands             | prompt-file             |
| `MEMORY.md`, `memory/*.md`                  | memory                  |
| `CHANGELOG.md`                              | changelog               |
| `doc/adr/*.md`                              | decision (ADR/MADR)     |
| `README.md`, `ARCHITECTURE.md`              | overview                |

Commands live on the `C-c n` prefix and dispatch to the active
grammar; `C-c n m` opens the menu.  The most used ones:

    C-c n n / p     next / previous element
    C-c n t         toggle / cycle at point
    C-c n g         goto by id or name
    C-c n l         lint / validate
    C-c n a         next actionable task
    C-c n RET       follow reference
    C-c n d         family dashboard
    C-c n G         cross-artifact graph

`M-x valsi` opens the **Workspace** beside your editor when you have
several projects or live sessions. With a single project and at most
one session it opens the project hub. Use `C-c n A` for the workspace
at any time with global Valsi enabled.

`M-x valsi-hub` opens a Magit-like summary of the
project's plans, instructions, skills, memories, decisions, and agent
terminals, with single-key navigation (`n`/`p`, `TAB`, `RET`, `g`,
`?`).  `M-x valsi-agent` runs the configured agent CLI in an Eat
terminal; the CLI keeps its own prompt, tools, and credentials, and
Valsi hands it artifact context rather than wrapping it.

### Commenting on text, PDFs and images

Press `C-c n C` to open Comments beside the file. Select a passage and
click **+ Comment**, or press `C-c n ;` directly in the source. In graphical
Emacs you can also **Ctrl+Shift+click** or **Ctrl+Shift+drag** with the
left mouse button. Browse offers `;` and `C` as shortcuts.

| Source | What the comment refers to |
| --- | --- |
| Markdown, Org, source code and other text | Selection or current line. Click a numbered marker at line end to read the discussion. |
| PDF Tools | Selected PDF text, a point or rectangle, or the current page. Clicking the heading revisits the selection. |
| DocView | Current page or an area marked with the mouse. |
| Image mode | The whole image, a point or a rectangle. Positions scale with zoom. |

Use an uncropped, unrotated single page or image for mouse areas.
On PNG and JPEG displays with SVG support, visiting a marked area shows
a temporary outline. Other image formats support scrolling to the area.
PDF Tools is optional. Comments work in read-only buffers.

`valsi-global-mode` enables comments in these local files independently
of artifact grammars. For comments alone, use
`M-x valsi-global-comments-mode` or `M-x valsi-comments-mode` in one buffer.
The visible panel follows file changes in the window that opened it.
It shares the right side window at slot 0. Override placement with
`display-buffer-alist` or `valsi-comments-display-action`.

| Key in Comments | Action |
| --- | --- |
| `n` / `p`, `RET` | Select a discussion and visit its location |
| `TAB` / `Shift+TAB`, `RET` | Move between buttons and activate one |
| `+`, `R` | Add a comment or move the selected one to the current source selection |
| `r`, `e` | Reply or edit the message at point (defaults to the last message) |
| `d`, `a` | Resolve or reopen, switch between open and all threads |
| `@`, `C-u @` | Paste one discussion or all open ones into an agent prompt for review |
| `v` | Play or stop the selected voice note |
| `D` | Confirm deletion of the thread and its audio |
| `g`, `q` | Refresh or close the panel |

After text edits Valsi looks for the original quote and its context.
Ambiguous passages and changed document or image files appear as
**Unplaced**. Select a new location and click **Reattach**, or use
`C-u C-c n ;` in the source. For mouse areas use `C-u` before the gesture.

To leave a voice note, press `C-c n v` in the source to start recording,
then repeat to save. `C-u C-c n v` discards the recording. The defaults use
PipeWire's `pw-record` and `pw-play`. Customize `valsi-comment-record-command`
and `valsi-comment-play-command` to use other WAV tools.

Threads, quotes, short surrounding excerpts and WAV files live locally under
`valsi-comments-directory`, by default `valsi/comments/` inside the Emacs
configuration directory. The canonical file path identifies the discussion
list, so moving a file to a new path starts a separate list. Handoff includes
the path, location, any selected quote and discussion text. Files stay local
and Valsi never submits the agent prompt.

### Working across repositories

Open the workspace with `M-x valsi-agents` or `A` in the hub or Projects.
Click **+ Project** to remember a repository. Click **+** beside a project
to start a session there. Work on another repository while it runs.
Click a project name to resume its windows or a session name to jump
straight to its terminal. The same session name can be used in each project.

The list includes idle projects. Both the workspace and terminal headers
show just enough of each local path to distinguish identical names. Hover
over the project name for the full path. Folded groups retain their
pending count. Opening the list does not scan every repository.

The workspace, Projects and the hub use small line icons. A pulse marks
work in progress, a question mark means input is needed and a check mark
means the work is done. Requests for input and unseen failures get the accent color.
The pending filter and `C-c n !` still include unread results after
questions. Each panel also has a small icon beside its title. Graphical Emacs
can use the optional `nerd-icons` package and its font. Set
`valsi-icon-style` to `unicode` for standard symbols or `nil` for plain
text before opening the views.

**Answer a question while editing.** Press `C-c n !` or click the
`Valsi !` count. Answer in the agent's terminal and use `C-c n b` to
return to the previous buffer, point and window layout. The count appears
in mode lines that show `global-mode-string`. With a blank or disabled
mode line it appears in Valsi artifact and terminal headers instead.
`C-c n j` searches live agents across projects by name, backend, status,
task or directory. These keys work in agent terminals and ordinary
buffers with `valsi-global-mode`.

| Key in Workspace | Action |
| --- | --- |
| `+`, `R`, `-` | Add a project, add an SSH project, forget a project |
| `[`, `]`, `TAB` | Move between projects or fold the selected group |
| `N`, `n`, `p` | Start a session or select the next or previous session |
| `SPC` | Preview a live terminal. Browse with `n` / `p`, open with `RET`, dismiss with `q` or `SPC` |
| `E` | Edit a prompt for the selected agent |
| `RET` | Resume a project, focus a session or restart its stopped terminal |
| `c`, `P` | Open the selected hub or the detailed Projects view |
| `o` | Open alongside the current buffer, reusing a visible terminal |
| `v`, `C-u v` | Tile live terminals for the selected project or all projects |
| `b` | Return to the layout before a visit or split |
| `/` | Find a running agent across projects |
| `f` | Toggle pending questions and unseen results, with questions first |
| `!` | Visit the next agent needing input or review across projects |
| `s` | Set a task status manually |
| `k` | Confirm stopping or dismissing the selected agent |
| `?`, `q` | Show commands or close the list |

Pi can ask for clarification with `valsi_ask`. Valsi shows **needs input**
until the dialog closes. Visiting a completed turn marks it seen. Merely
previewing a terminal or displaying a background tile leaves its result
pending. A reported question blocks artifact handoffs until the agent
leaves that state.

Versions of Codex, Claude Code and other programs that emit
[OSC 7501](https://www.superlogical.com/rex/docs/build/program-status)
report their state directly to Valsi. Permission and sign-in requests
take priority while the dialog is open. Read the actual question in the
terminal. Failed turns stay pending until visited. Set
`valsi-terminal-agent-auto-status` to nil before starting a terminal to
disable OSC 7501. Local Pi with the bundled extension uses its own events.
Without a report, use `s` to mark status manually.

Multiple live agents in one directory share the same files. The grouped
list warns about this overlap. Use separate Git worktrees for independent
edits.

When several agents are running in the project, artifact and plan handoffs
ask which one should receive the text. Plan dispatch also labels the
recipient with the task reference. Review the prompt before submitting it.

Opening an agent through Valsi puts Eat in input mode and enters Meow Insert
when applicable. Set `valsi-terminal-agent-auto-input` to nil to keep your
current mode. `C-c n i` resumes typing and `C-c n e` sends Escape to the CLI.
On startup, Valsi waits up to eight seconds for Pi, Claude or Codex to enable
bracketed paste before a handoff, `C-y` or a terminal paste. A timeout sends
nothing. Check the terminal, then retry. Customize
`valsi-terminal-agent-paste-timeout` for slower startup or set it to nil to
disable the wait. Custom commands use Eat's ordinary paste behavior.

### Draft a prompt

Press `E` in the workspace or `C-c n E` in an agent terminal. From another
buffer, `M-x valsi-compose` or `C-c n E` with global Valsi lets you choose
a live agent across projects. Write in a regular Emacs text buffer.

- `C-c C-k` hides the draft. Reopen it for the same session to resume editing.
- `C-c C-c` pastes once and selects the terminal. Review the text and press
  Return there to submit.

Drafts live in Emacs. If the agent stops, a replacement with the same
name starts with an empty draft. The old buffer remains available through
`C-x b`. A reported question blocks pasting. Line breaks and tabs require
bracketed paste so they cannot act as ordinary input keys.

### SSH projects

Click **Remote** or press `R` and enter an Emacs TRAMP directory such as
`/ssh:devbox:/srv/project/`. Choose a repository recognized by Emacs.
This explicit action connects and remembers its root. Start a session
with `N` when you need one. The remote host needs the agent CLI on
TRAMP's executable search path, or a configured absolute path on that
host. Eat runs the terminal there using the SSH connection.

The workspace also lists disconnected projects. It never reconnects to
update status. SSH and SSHX support terminal input, switching, tiling and
status reports that reach Eat over SSH. Valsi does not copy the local
Pi extension to a remote machine.
There is no background daemon or automatic reconnection after disconnect.

### Agent sessions and projects

Pi chooses its provider and model from its own configuration. Valsi passes
`--session-id` with a stable identity for each canonical project path and agent
name, including `primary`. Different names get independent transcripts;
restarting the same name resumes its session. The first launch with this policy
creates a new session instead of continuing the project's most recent session.
Pi keeps its session files in its normal storage location.

To pin your own provider/model, customize the Pi entry, for example:

```elisp
(setf (plist-get (cdr (assq 'pi valsi-agent-terminal-backends)) :arguments)
      '("--provider" "YOUR-PROVIDER" "--model" "YOUR-MODEL"))
```

Explicit session options (`--session`, `--session-id`, `--continue`, `--resume`,
`--fork`, or `--no-session`, including short forms) override Valsi's session
selection. In particular, configuring `--continue` makes all names continue the
project's latest session again. `--session-dir` changes the storage location
while keeping separate identities. This uses the session CLI of Pi 0.80.6,
the version pinned by `valsi.scm`.

`M-x valsi-projects` opens the working-project overview. Use `+` to add a
project from Emacs's known projects (or choose another directory), `RET` to
resume it, `c` for its hub, `a` for its primary agent, and `N` for a new named
agent. Each project shows artifact attention and named terminals. `TAB` folds,
`/` filters, `g` refreshes, and `-` removes a project from the list without
closing its buffers or deleting files. Stop live agents explicitly before
removing their project.

`P` returns to Projects and `w` switches projects from Valsi Browse views.
In editable artifacts and terminals use `C-c n P` and `C-c n w`; these actions
also appear in `M-n`. Switching restores each project's windows and selection
in the current frame, leaving unsaved text and running terminals intact.
`q` in Projects restores the layout from which you opened it.
`C-u M-x valsi` opens Projects from anywhere. Outside a project,
`M-x valsi` opens the workspace if you already have working projects
and opens Projects otherwise.

Projects opened in this session appear automatically. Explicit `+` additions
are remembered in `valsi-project-file`; set it to nil for session-only use.
Only roots persist: window layouts and running processes last for this Emacs
session. Unavailable roots stay listed, and remote roots are opened explicitly
instead of connecting during background overview refresh.

Agent rows show `running` or `stopped` from the process. The bundled Pi
extension reports `idle` at session start, `working` during a run,
`needs input` during a `valsi_ask` dialog and `ready to review` after
follow-ups and retries settle. The last state can include failed runs.
Questions and unseen results count toward project attention. Opening
a result through Valsi changes its label to `seen`.

Use `M-x valsi-terminal-agent-set-status` to record a status manually.
Backend adapters can call `valsi-terminal-agent-report-status` with the
current instance. Valsi never infers status from terminal text.
See [ADR 0010](adr/0010-agent-control.md) and
[ADR 0013](adr/0013-agent-attention.md).

In an artifact's Browse state, use `n`/`p` to move, `t` to cycle its
state, `A` for the next actionable task, and `G` to jump by id/name.
`i` enters text editing; `ESC` returns to Browse. `c` returns to the
hub with its filter, folds, and selection preserved. `a` opens the
agent, and `@` inserts the current artifact reference into its prompt
for review. `SPC` shows the remaining commands.

The hub and sidebar appear immediately; project counts and diagnostics refresh
in small batches while Emacs remains available for input. Existing rows stay
visible with a refreshing indicator until the new snapshot is ready. `g`
requests a fresh scan. For repeatable latency measurements, including initial
display and the longest processing turn, run `make benchmark`.

Filesystem watches follow directories returned by the project backend and
their ancestors. Newly created folders are checked against project ignore
rules and explored in batches, including empty folders that may later receive
artifacts. Git's nested ignore rules and negations are respected; symlinks and
nested repositories are not traversed. The per-project watch limit defaults to
512 (`valsi-app-live-refresh-watch-limit`). A visible warning reports the cap
or a watch failure; `g` still scans the project and retries watch setup.

Unopened files whose names do not identify an artifact are classified from
their first 64 KiB (`valsi-app-detect-head-bytes`). Recognized artifacts are
then analyzed up to `valsi-app-max-file-bytes`; open buffers use their full
current text. Set the detection limit to nil for grammars with signals later
in a document.

`make check` byte-compiles, runs Checkdoc, verifies package metadata and runs ERT.

`make coverage` runs ERT with Emacs's built-in Edebug instrumentation and
writes `coverage.json`, including per-function counts and missed source lines.
It measures executed evaluation points, not branch coverage; subprocesses and
external programs are outside that measurement. Coverage has no pass threshold
and is separate from `make check`. To focus a run, set `COVERAGE_FILES` to a
space-separated list of Lisp source paths and `TESTS` to the relevant test
files. `COVERAGE_REPORT` changes the output path. Use `make benchmark` for
latency measurements; ERT scale checks count work instead of imposing timing
limits on a loaded machine.

## Documentation

The reference manual is `doc/valsi.texi` (`make info` builds
`doc/valsi.info`).  Per-family references: `doc/plan-editing.md`,
`doc/plan-cross-artifact.md`, `doc/plan-agent.md` (plan),
`doc/instruction.md` (instruction), and `doc/promptfile.md`
(prompt-file).  `doc/architecture.md` describes the client/server split
over the Agent Artifact Protocol; the protocol itself is specified in
`doc/aap-spec.md` with a conformance suite under `test/conformance/`.
Design decisions are recorded in `doc/adr/`; design notes and
historical working notes are under `design/`.  `CHANGELOG.md` records
releases (Keep a Changelog) and `AGENTS.md` holds the working rules for
contributors and agents.

## License

[GPL-3.0-or-later](../COPYING).
