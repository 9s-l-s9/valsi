# 18. Start the agent CLI from PATH

Date: 2026-12-18

## Status

Accepted. Supersedes the packaged Pi release in ADRs 0005 and 0006.

## Context

The Guix package propagated a checksummed Pi 0.80.6. Profiles put that
binary on `PATH`, so Valsi kept starting it after newer releases
shipped. Pi releases often, and model metadata is built into the
binary. Five months later, the bundled Pi lagged 42 releases behind and
offered outdated models. Codex CLI and Claude Code already came from the
user's installation.

The Valsi Pi extension uses only Pi's public extension API. A live smoke
test started Pi 1.10.0 in RPC mode with the extension loaded.

## Decision

Valsi does not bundle an agent CLI. It starts the program named in
`valsi-agent-terminal-backends`, resolved through `PATH`. The user's
installation decides the Pi version. The package still ships the Valsi
Pi extension.

The live extension test runs against whichever Pi is installed and
skips only when none can run in its isolated home. The RPC fixtures
remain a record of the Pi 0.80.6 wire format. `valsi-pi` checks the
fields it uses at run time and fails closed if a release drops them.

## Consequences

New Pi releases and models reach Valsi without a package update. Pi must
be installed separately. A Pi release can break the extension before
Valsi notices; run the live test after updating Pi. Byte-for-byte
reproducibility of the agent runtime is gone from the Valsi package.
