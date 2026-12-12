# 11. Keep Markdown discussions separate from source files

Date: 2026-12-12

## Status

Accepted

## Context

Users need to discuss a passage while reviewing Markdown, including
read-only files and documents with no recognized artifact grammar. Some
notes are private. Others should become feedback for a chosen agent.

## Decision

Ship a separately usable minor mode in Valsi. It also runs on ordinary
Markdown under global Valsi. Use overlays for numbered highlights and a
side window for discussions. Annotations never modify Markdown or its
undo history.

Keep a local JSON document per canonical file path. Each thread contains
the selected quote, its initial position, the source hash, up to 40
characters of surrounding text on each side, timestamped messages, a
resolution state and an optional recording name. Use the original position
only when the source hash and quote still match. Otherwise require a
unique match with context or a quote unique in both versions. If neither
works, show the thread as unplaced until the user selects its location.

Check the loaded snapshot against disk before replacing it with a
temporary file in the same directory. Reject malformed or stale data.
Recording and playback use local processes started by explicit commands.
Only a deliberate handoff pastes review text into the selected terminal.
No AAP method, transcript service or agent execution is needed.

## Consequences

Discussions survive buffer and Emacs restarts. They remain local to the
configured directory. Renaming or moving a file to a new canonical path
starts a separate discussion list. Text editing and review work without
the optional audio programs. Audio is neither transcribed nor attached to
agent prompts.
