# Herdr and Valsi for parallel agent work

Reviewed 2026-12-12. The reference is the public
[Herdr TUI release v0.9.5](https://github.com/herdrdev/herdr/releases/tag/v0.9.5)
at [2ecf19a](https://github.com/herdrdev/herdr/tree/2ecf19a92fc3a7fff75b6ce3655ef04f4625ec01).
The [version manifest](https://github.com/herdrdev/herdr/blob/fc0f99a5c54e40e60270c4f91c20ebaef03bb924/docs/versions/manifest.json)
identifies that release as the stable documentation snapshot. This
comparison uses the released code, documentation and tests. The separate
desktop and mobile app previews are outside its scope.

## What happens when two agents need you

Suppose a reviewer needs a decision while a second agent has finished a
test run. The useful ordering is the question first, then the unseen
result. Herdr implements this in the
[priority function](https://github.com/herdrdev/herdr/blob/v0.9.5/src/client/shell.rs#L203-L212)
and [agent list](https://github.com/herdrdev/herdr/blob/v0.9.5/src/client/shell/agent_sidebar.rs#L20-L49).
Its [client tests](https://github.com/herdrdev/herdr/blob/v0.9.5/src/client/shell/tests/agents_worktrees_notifications.rs#L563-L794)
check that navigation and mouse actions target the intended pane.

In Valsi, press `C-c n !` from your file to reach the waiting terminal.
Answer in the CLI and press `C-c n b` to return to the same buffer, cursor
and window arrangement. The next visit can take you to the test result.
For a persistent overview, use `C-c n A` and press `f`. Pending rows
update without moving keyboard focus out of the editor.

## Feature comparison

| Workflow | Herdr TUI | Valsi in this checkout |
| --- | --- | --- |
| Watch agents | [Workspace, tab and pane states](https://herdr.dev/tui/docs/concepts/) plus grouped or priority views | One Agents panel grouped by project. `f` shows pending questions and unseen results across projects. |
| See real terminals together | [Panes, tabs, zoom and resize](https://herdr.dev/tui/docs/keyboard/) | `o` splits for one agent. `v` tiles live project terminals and `C-u v` includes other projects. Emacs manages the windows. |
| Find and focus | [Goto picker](https://herdr.dev/tui/docs/keyboard/) with text and state filters | Click an agent name or press `RET`. `C-c n j` searches live agents by project path, name, backend, state and task. |
| Detect questions | [Agent reports and terminal detection](https://herdr.dev/tui/docs/agents/) vary by backend | Pi's `valsi_ask` reports a pending question. Valsi also reads [OSC 7501](https://www.superlogical.com/rex/docs/build/program-status) from compatible versions of Codex, Claude Code and other programs. Use `s` for unreported prompts. |
| Review results | [Completion visibility per client](https://herdr.dev/tui/docs/concepts/) | Preview with `SPC` and browse with `n` or `p`. Only a visit marks a result seen in this Emacs. Questions stay pending until the status changes. |
| Get notified | [Configurable notifications and sounds](https://herdr.dev/tui/docs/configuration/) | A clickable count appears in mode lines displaying `global-mode-string`. With a blank or disabled mode line it appears in Valsi artifact and terminal headers. |
| Isolate edits | [Git worktree creation, grouping and removal](https://herdr.dev/tui/docs/configuration/) | Same-directory warning in the grouped view. Open existing worktrees as distinct projects. No automatic isolation or overlap analysis. |
| Resume work | [Live server, saved layout and supported CLI sessions](https://herdr.dev/tui/docs/session-state/) | In-memory layouts and terminal processes live with Emacs. Explicitly remembered project roots persist. Pi can resume its own named session. |
| Control from another agent | [CLI and socket operations to launch, submit and wait](https://herdr.dev/tui/docs/agent-automation/) | The user selects a recipient, edits a draft with `E` and reviews pasted text before submitting. Handoffs refuse a reported question. No agent-to-agent control API. |
| Work across machines | [Combined local and SSH machine list](https://herdr.dev/tui/docs/connecting-machines/) | Local and TRAMP SSH projects share the workspace. Press `R` to add a host directory. OSC status can travel over SSH. No automatic reconnection. |
| Review a plan or document | The [automation interface](https://herdr.dev/tui/docs/agent-automation/) addresses agents, panes and layouts. | Native Emacs plan review, document comments, voice notes and explicit text handoff to a named terminal. |

## Remaining gaps by impact on this workflow

1. **Backend coverage.** A question that produces no event can still be
   missed. Add backend-specific events where available and test interrupted
   turns and repeated prompts. Keep ordinary process status honest.
2. **Worktree handling.** Showing several terminals makes concurrent writes
   easier. A named terminal alone gives no file isolation. Git checkout
   choice and changed-file overlap belong alongside agent launch.
3. **Runtime persistence.** A disconnected client and a terminated server
   have different consequences. Valsi uses Emacs processes and TRAMP.
   Detached remote processes and reconnection would need their own
   lifecycle design. Herdr is a reference for this comparison only.

See [ADR 0013](../doc/adr/0013-agent-attention.md) for the status and
navigation contract, [the agent tests](../test/valsi-agents-test.el) for
the Emacs behavior and [the extension tests](../extensions/valsi-pi/test/status.test.mjs)
for dialog and cancellation behavior.
