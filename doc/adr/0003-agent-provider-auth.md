# 3. Provider-agnostic agent core, subscription-OAuth-first

Date: 2026-07-13

## Status

Superseded by ADR-0005

[ADR 0005](0005-pi-backed-harness.md) moved authentication into Pi.
[ADR 0006](0006-artifact-application-terminal-agents.md) assigns
authentication and session storage to the chosen terminal agent.

## Context

The original Elisp agent core needed to support subscription OAuth as
well as API keys. An API-key-only client could not cover both cases.
A small provider interface let the core support multiple authentication
methods and run deterministic tests without network access.

The provider transport and tool loop belonged to the client. The
artifact protocol remained independent of the choice of provider.

## Decision

1. **Provider abstraction first (`valsi-agent-provider`).** A `cl-defgeneric`
   request/stream interface over provider structs. A deterministic **`mock`
   adapter is built first** so the tool-use loop is testable with no network or
   auth. Real adapters implement the same interface.
2. **Subscription OAuth is the default path (`valsi-agent-auth`).** Order of
   resolution, least-friction first:
   1. **Reuse Claude Code's credential** — `CLAUDE_CODE_OAUTH_TOKEN`, then
      `~/.claude/.credentials.json`, then (macOS only) the `Claude Code-credentials`
      Keychain entry. Prefer *reading* Claude Code's store over persisting our own
      copy, to avoid desync (the pi/Hermes model).
   2. **First-party PKCE login** only if no reusable credential exists — S256,
      loopback callback via `make-network-process`, JSON token exchange via
      `url-retrieve`, persisted to `~/.valsi/auth.json`
      (`{access, refresh, expires, account_id}`).
   3. **Auto-refresh** with a **5-minute skew**; write the possibly-rotated
      refresh token back to wherever it was sourced. Refreshing costs zero LLM
      tokens.
   All OAuth constants are centralized in one `defconst` block because
   they are undocumented and will drift — a constant drift must degrade to
   "re-login", not "broken".
3. **`anthropic-oauth` is the primary provider adapter.** Requests must
   **fingerprint as Claude Code** or Anthropic mis-routes / 500s them:
   `Authorization: Bearer` (not `x-api-key`), `anthropic-beta` including
   `claude-code-20250219,oauth-2025-04-20`, and the required Claude-Code system-
   prompt preamble.
4. **`gptel` is demoted to an optional API-key adapter, behind a soft `require`.**
   Never a dependency, never the primary path. An `http` api-key adapter is the
   plain fallback; `gptel`/openai-compatible are secondary/experimental in v1.
5. **Tools are typed and confirmable (`valsi-agent-tools`).** A tool is a JSON-
   Schema-typed schema + an executor returning `{ok, content, data, error}` (the
   tau model), with a `confirm` gate. Structurally convertible to `gptel-tool` but
   not dependent on it.
6. **Sessions are durable plain files (`valsi-agent-session`).** Append-only JSONL
   under `.valsi/sessions/`, resume + branch (tau's tree model) — files over
   formats; git-ignored by default.
7. **Control over delegation.** Every dispatch is scoped (per-dispatch file/tool
   allow-lists), mutating tools are confirmed, dry-run exists — the invariant, not
   a feature flag.

## Consequences

**Positive**

- An existing Claude Code login could be used without a separate API key.
- The agent core stays provider-neutral and dependency-light; the mock adapter
  makes the loop unit-testable before any network exists.
- Keeping `gptel` optional avoids importing an API-key-only auth model or a heavy
  dependency into the brain.

**Negative / costs / risks**

- **Subscription-OAuth fragility**: the endpoints, constants, and "route as
  Claude Code" behaviour are **undocumented and can change**. *Mitigations*:
  constants in one place; prefer reusing Claude Code's store over re-deriving the
  flow; keep the api-key adapter as a working fallback; track three reference
  implementations (tau/pi/hermes) to follow drift.
- **Billing caveat** (surfaced in docs, not enforced): third-party harness use of
  subscription OAuth may draw from *extra usage*, billed per token, not against
  plan limits.
- Owning an agent core is more surface than reusing gptel — accepted, because the
  auth model and the client-side/MCP scoping are exactly what a reused client
  would get wrong.

**Neutral**

- The provider interface leaves room for api-key, openai-compatible, and gptel
  adapters as secondary paths without disturbing the primary OAuth design.

See the [original core design](../../design/agent-core.md) and
[ADR 0004](0004-artifact-protocol.md) for the protocol boundary.
