# 16. Observe program status in each agent terminal

Date: 2026-12-12

## Status

Accepted. Extends ADRs 0010 and 0013.

## Context

A live process may be waiting for approval. Pi has a dedicated extension,
while other programs can report this distinction using the
[Program Status Protocol](https://www.superlogical.com/rex/docs/build/program-status).
A startup dialog may have its own id alongside the root task.

## Decision

Observe OSC 7501 on Valsi's own processes before Eat handles each chunk.
Forward the original output unchanged. Only a capability query receives
a reply, a constant sequence containing no process data. Prefer the
existing Pi extension when present to avoid conflicting event streams.

Keep at most 64 records per terminal, including nested dialogs. Keep
only ids, states and fixed labels. Ignore free text after validation.
A question takes precedence, followed by failure, work, completion and
idle. Clearing a dialog reveals the underlying state. A shell prompt
ends transient states and a terminal reset clears all records.

## Consequences

The existing queue and paste guard can react to questions without
inspecting screen contents. Reports are advisory. They never authorize
a submission, approval or process launch. A stopped terminal still
appears stopped. Programs and transports that omit the protocol retain
manual status. No global terminal advice, CLI configuration or AAP
changes are required.
