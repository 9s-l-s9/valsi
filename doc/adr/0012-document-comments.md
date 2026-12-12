# 12. Share discussions across text and document viewers

Date: 2026-12-12

## Status

Accepted

## Context

Reviewers move between Org notes, Markdown, code, slides and screenshots.
Text offsets have no useful relationship to the rendered pixels of a PDF.
Creating a discussion should also work from the mouse in read-only buffers.

## Decision

Keep the storage, discussion actions and audio lifecycle from ADR 0011.
The existing text anchor format remains valid. Visual anchors add a kind,
page number, selection style, relative areas, optional text quote and a
digest of the original bytes. Use the same PDF kind in PDF Tools and
DocView. The viewer owns rendering, page navigation and native selections.
Never search for quoted text in a binary buffer.

Use standard Emacs display actions and share the right side window in
slot 0. An explicitly opened panel takes precedence over the automatic
project sidebar. Follow file changes in the originating window while the
panel is visible. Preserve the source selection when the user clicks a
capture action. Each message has its own edit button.

## Consequences

Zoom and window resizing preserve visual locations. Changed document
bytes require explicit reattachment. A PNG or JPEG display can use SVG
for a temporary outline. PDF Tools supplies native text highlights when
installed. Other viewers can still navigate to the page or area.
Agent handoff includes text and location information only. No native PDF
annotations, source edits, external service or additional hard dependency
are required.
