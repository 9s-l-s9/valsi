# 10. Control named agents from a native Emacs side window

Date: 2026-12-12

## Status

Accepted

## Context

Projects and the hub show named terminals. Switching between active agents
while keeping a prompt visible required leaving the terminal. Handoffs
implicitly targeted `primary` even with several agents running. In modal
editing setups, focusing a terminal could leave keys bound to navigation.
Large prompts sent before a CLI configured its terminal could be truncated.

## Decision

Use the existing project and instance registry as the sole source of
identity. `valsi-agents` groups terminals by project in a side window.
Switching selects an existing terminal window when possible. Opening a
second agent alongside the first is explicit. Warn when live agents share
a directory. Ask for the recipient of a handoff whenever several agents
are live in the source project. Keep the task reference in memory.

Centralize interactive terminal focus in `valsi-terminal-agent-show`.
On explicit focus, enter Eat input mode and, if active, Meow Insert.
Ordinary Emacs window changes retain the user's chosen scrollback mode.
For the built-in interactive CLIs, wait for the first bracketed paste
negotiation before sending an initial paste. A timeout cancels that paste.
No text is submitted automatically or retained for future delivery.

Use Pi's extension events and Eat's buffer-local message handler to publish
three fixed state labels. Only the current live instance can receive them.
They are advisory, since terminal output can also contain control sequences.
They confer no permissions and cannot trigger submission, verification or
plan changes. No prompt or transcript is parsed. The artifact protocol is
unchanged.

## Consequences

The Agents view needs no additional service or persistent data. A settled
Pi run may have failed or been interrupted. Its outcome is for the user to
review. Other backends retain process liveness and manual status.
Shared directory warnings provide no write isolation.

Eat 0.9.4 has no public bracketed paste predicate. The startup check uses
its guarded accessor and falls back to Eat's ordinary behavior when the
accessor is absent. Real PTY tests cover long pastes, key forwarding and
status delivery. Custom programs can have entirely different startup
protocols and use ordinary Eat input.
