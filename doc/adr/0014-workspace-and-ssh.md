# 14. Keep working projects and their sessions together

Date: 2026-12-12

## Status

Accepted. Extends ADRs 0008, 0010 and 0013.

## Context

Users need to start a second session in another repository while keeping
their file or terminal visible. Deriving project groups from processes
alone hides every project without a session. Opening the detailed artifact
overview to locate a terminal also schedules work across repositories.

## Decision

Use the existing agent side window as the workspace. Join working roots
with the terminal registry by canonical root. Include idle projects, keep
group order stable as status changes and retain pending counts when folded.
Labels are presentation only. Session identity remains the root and name.

Interactive Valsi opens the workspace for multiple projects or sessions.
Keep the single-project hub and the detailed Projects view independently
accessible. Project jumps save the editor's layout before switching.
Terminal jumps operate on existing buffers. Neither action implicitly
launches another agent. Adding a project saves only the root.

Use Emacs file handlers for SSH and SSHX. On an explicit connection,
resolve the project directory and executable on the destination. Eat
uses the process buffer's directory and dispatches through the file
handler. Forward the host-local executable name and separate arguments.
Never pass a local extension path to a remote Pi. Registry lookups for
remote sessions reuse the root obtained at launch without resolving it
again. The workspace only reads existing membership and process state.

## Consequences

Project switching and a live terminal visit have different costs. Only
opening the hub or the detailed view needs artifact discovery. A remote
CLI needs its own installation and credentials. Its status can be set
manually. Lifetime and reconnection depend on Emacs, SSH and the process.
No daemon, extra runtime or new artifact protocol operation is required.
