# Multiple projects in Valsi

The workspace groups agents by project. The Projects view leads to
each project's hub, documents and terminals. Switching projects
restores the Emacs windows you left in that frame. See
[ADR 0014](../doc/adr/0014-workspace-and-ssh.md) for SSH projects and the
[Herdr comparison](herdr-comparison.md) for differences in session handling.

## Interaction contract

- `M-x valsi-projects` opens the detailed working-project overview from
  anywhere. `M-x valsi` opens the workspace with several working projects
  or sessions. `M-x valsi-hub` goes directly to the current project hub.
  A prefix argument to `M-x valsi` explicitly opens Projects.
- `P` opens Projects and `w` switches projects in Valsi Browse views. Editable
  artifacts and terminals use `C-c n P` and `C-c n w`; `M-n` lists these actions.
- The overview uses the same faces, sections, stable rows and refresh behavior
  as the hub. `n`/`p` move, `RET` resumes a project or opens a child row, `TAB`
  folds a project, `c` opens its hub, `a` opens its agent, `g` refreshes, `/`
  filters, `+` adds a project and `-` removes it from the working set.
- Project headings always show a path as well as a name. Each project contains
  artifact attention and named agent rows. Counts distinguish a pending scan,
  an empty completed scan, a scan error and an unavailable directory.
- Opening another project saves and restores frame-local window layouts,
  selected buffers, point, hub filters and folds. It never stops a terminal,
  saves an artifact, or starts an agent implicitly. Missing saved buffers fall
  back to the hub. Going to Projects does not replace the saved layout.
- Adding a project uses project.el's known-project completion and supports a
  new directory recognized by a project backend. Only explicitly added roots
  are persisted in Emacs's user state directory. Projects opened in this
  session also appear. Removal forgets this UI membership, never files or
  processes; live agents prevent removal until explicitly stopped.

## Identity and boundaries

Canonical execution roots identify projects, including distinct Git worktrees.
Basenames are labels, never keys. Hub, sidebar, command rail, source views and
terminal names must not collide when two roots or artifacts share a name.
The later logical-repository/worktree model in `multi-agent.md` remains separate.

Agent process liveness is known; working, blocked and completed task states
cannot be inferred from it. Valsi displays running/stopped and optional
explicit task/status reports. Backend reporting remains outside AAP and does
not read terminal cells. A server daemon, remote reconnection, automatic worktree
creation and automatic agent restart are separate features, not prerequisites
for working across projects in this Emacs session.

## Project tests

[Project tests](../test/valsi-projects-test.el) run with `make check`.

| Behavior | Cases |
| --- | --- |
| Stable identity and membership | Duplicate basenames, symlink aliases, persistence round-trip, corrupt-state preservation, add/remove commands and unavailable roots |
| Shared asynchronous snapshots | No discovery on initial display, one scan shared with the hub, isolated backend failure, selection/filter/fold continuity and subscription cleanup |
| Project resume | Split-window restoration, saved point, live process survival, unsaved source preservation and fallback after a selected source closes |
| Consistent navigation | Browse and terminal-safe bindings, keyboard activation, symmetric row navigation, width changes and visible paths while folded |
| Source isolation | Separate outlines, tables, diagnostics and concurrent plan reviews for identically named artifacts |
| Agent state | Independent named instances, live status propagation to both views, original sentinel execution and rejection of stale reports |
| Background scope | Edits update their own project; remembered remote roots do not trigger path resolution or scans |
