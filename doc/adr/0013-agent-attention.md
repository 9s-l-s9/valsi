# 13. Prioritize questions and return to the previous Emacs layout

Date: 2026-12-12

## Status

Accepted. Extends ADR 0010.

## Context

While editing, a user needs to find a waiting agent, answer inside its
real terminal and return without rebuilding the previous window layout.
Multiple projects can use the same agent names. A completion may be an
interrupted or failed turn.

## Decision

Derive pending work from the existing registry. List blocked agents before
unseen results. Keep the seen flag separate from the reported status.
Explicit Valsi focus acknowledges a result in this Emacs process. A
duplicate report leaves it acknowledged. A new status transition resets
the flag. Visiting a blocked agent never clears the request.

Use the same live terminal buffers for the list, completion, tiles and
attention jumps. Resolve completion to the original instance and check its
identity again after minibuffer input. Keep up to eight prior window
configurations with point markers per frame. Exclude them from frameset
serialization. A failed split restores the previous layout.

Pi's interactive extension can ask a question through its own input dialog.
The Eat message vocabulary now includes `blocked` alongside `idle`,
`working` and `done`. The user answers in Pi. Only fixed labels travel
through the status channel. The tool is separate from the read-only AAP
artifact bridge. A handoff checks for a pending question immediately before
pasting. No report can trigger automatic typing, submission or approval.

## Consequences

The pending count and filter share the same predicate as Projects and
the hub. Plain process liveness still provides no evidence of a question.
Other CLIs and ordinary dialog-free questions require a status report or
manual marking. The indicator depends on the Emacs mode line. Input,
approval handling and conversation history remain with the CLI.
