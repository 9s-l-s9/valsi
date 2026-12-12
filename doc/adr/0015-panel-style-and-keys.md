# 15. Keep panel styling and key discovery local to Valsi

Date: 2026-12-12

## Status

Accepted. Extends ADRs 0006, 0007 and 0010.

## Context

Valsi shows project and review panels next to documents and real terminals.
These buffers can use different themes, header formats and modal keymaps.
Changing font metrics in a terminal can disrupt its layout. A printable
help key in a writable buffer would intercept normal input.

## Decision

`valsi-view` owns the shared faces, panel setup, short legends and key
reference. Use buffer-local face remapping and spacing in panels. Preserve
table column headings and limit styling in documents and terminals to
Valsi's own headers, annotations and grammar faces. Leave theme selection,
font families and window decoration to Emacs.

Give the accent to requests for input, failures, warnings and active
recording. Mark only the relevant status. A folded project can carry
the cue in its count until the session is visible again. Keep routine
edits, unread results and key legends neutral. Underline panel actions
on hover and keep links in running text underlined at rest.

Use display properties for panel and session icons so searching and
copying retain the original text. Load `nerd-icons` only on demand
on graphical frames. A Unicode marker or the original text covers
missing fonts and unsupported symbols.

Use `H` for direct help in read-only views and `C-c n h` for editing and
terminal input. Build the full reference on demand. Check each candidate
against the effective binding in the source buffer before showing it.
The hub resolves keys whose meaning changes in the compact sidebar.

## Consequences

Changing the short legends updates panel footers and headers without
rerunning project analysis. The separate command rail remains opt-in.
The key reference reflects the bindings at the time it opens. Reopen
it after changing modes or keymaps. No new theme, font or protocol
dependency is required.
