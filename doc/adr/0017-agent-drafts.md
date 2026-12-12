# 17. Bind a prompt draft to one agent instance

Date: 2026-12-12

## Status

Accepted. Extends ADRs 0010 and 0013.

## Context

Two repositories can have identically named agents. A terminal can
also stop or restart while the user edits a prompt. Reusing the name
or the visible terminal risks delivering text to the wrong process.

## Decision

Keep a text buffer per agent instance. Hiding the buffer preserves
edits and undo history in Emacs. A preview never acknowledges a result.
Opening the editor from a preview releases the temporary window.

Check the selected instance, process, terminal and any pending question
after waiting for paste readiness. Pass the text to Eat once. Require
bracketed paste for newlines and tabs and reject other control characters.
Submission stays with the user in the terminal. Artifact handoffs keep
their existing single-line representation.

## Consequences

An unavailable target leaves the draft in Emacs. A fresh instance starts
with its own buffer. There is no background delivery, persistent prompt
store or new AAP operation.
