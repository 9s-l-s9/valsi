# Valsi architecture

For the *why*, see the ADRs in
`doc/adr/`.

## Artifact application and agent boundary

ADR 0006 makes Valsi a Magit-like application for agent artifacts rather than a
second agent frontend. A native project hub, grammar-specific dashboards,
inspectors, verification, graph, and node-review buffers are the application.
Ordinary Markdown files remain authoritative.

Agent interaction runs in real terminal-emulator buffers. Eat is the initial
implementation; Pi is the default Guix-pinned CLI, while Codex CLI, Claude Code,
and custom programs may occupy the same role with declared capabilities. The
CLI owns its prompt, transcript, provider authentication, models, tools,
confirmations, context accounting, and sessions. Valsi owns project association,
process/focus conveniences, and explicit artifact handoff. It never scrapes
terminal cells to reproduce structured state.

ADR 0008 adds a Projects overview above those hubs. `valsi-project` owns
canonical root identity and explicit working-set declarations;
`valsi-projects` renders the same shared snapshots as the hubs and restores
frame-local window layouts when switching projects. Artifact sources and
terminal processes remain alive throughout navigation. Persisted state holds
only explicitly remembered roots in the Emacs state directory. Terminal
lifecycle and explicit task-status reports update the client views outside AAP.
See `design/multi-project.md` for the interaction contract and verification.

ADR 0010 adds a native Agents side window over the same instance registry.
The terminal layer owns focus, paste readiness and structured lifecycle
messages. The UI shows shared working directories. Further collision checks
and explicit worktree creation are described in `design/multi-agent.md`.

ADR 0013 adds the pending agent list, seen state and frame-local navigation
history. Pi's interactive question tool uses Pi's own dialog. The only
additional Eat event is the fixed label `blocked`. See the
[Herdr comparison](../design/herdr-comparison.md) for the feature boundary.

[ADR 0016](adr/0016-terminal-status.md) adds per-process OSC 7501
reports for terminals without the Pi extension. The reader passes fixed
states and dialog labels to the same agent registry.

[ADR 0017](adr/0017-agent-drafts.md) keeps editable prompts in Emacs.
Each draft targets one live instance. The terminal layer checks the
target and paste mode immediately before handing text to Eat.

[ADR 0014](adr/0014-workspace-and-ssh.md) joins working roots and named
terminals in a compact workspace. It uses Emacs TRAMP and Eat for explicit
SSH launches and leaves disconnected project roots untouched on refresh.

ADR 0011 keeps local review threads independent of grammar detection.
`valsi-comment-store` owns text anchors and local JSON documents.
`valsi-comments` owns source overlays and the panel. The optional
`valsi-comment-audio` module runs local WAV tools on demand. Explicit text
handoff uses the existing terminal boundary.

ADR 0012 adds viewer-specific anchors via `valsi-comment-media`. PDF Tools
remains optional. DocView and Image mode use the same local store and panel.
The panel uses standard Emacs display rules. Automatic artifact chrome
respects an occupied side window.

[ADR 0015](adr/0015-panel-style-and-keys.md) puts presentation and key
discovery in `valsi-view`. Panel styles stay local to Valsi buffers.
Editing and terminal modes reserve printable keys for input.

The earlier `valsi-harness`/`valsi-pi` RPC implementation and native Elisp
agent loop remain historical/test source outside the product load graph. The
Pi extension separates the read-only AAP artifact tool from Eat status events.

Normal agent processes receive their normal project capabilities; task
manifests and selected artifacts provide semantic context rather than per-file
authorization. Backend sandbox/approval behavior is authoritative. Agent
execution remains outside AAP.

## Client/server & the Agent Artifact Protocol (AAP)

Valsi is the reference implementation of **AAP**, an LSP-style protocol for
agent artifacts (ADR 0004). The current v1.0 client/server boundary runs
in-process; a JSON-safe adapter is ready for a future JSON-RPC stdio envelope:

```
  Emacs client (valsi.el, valsi-view, transients, agent brain)
        │  native request boundary (v1.0)
        │  JSON-safe adapter available for future stdio
        ▼
  AAP server model (currently in the Emacs process)
    ├─ valsi-proto     native request handler + JSON wire adapter
    ├─ valsi-node      typed node model + regions  ← the transport-neutral contract
    ├─ valsi-parse     recognizer helpers + full content parse
    ├─ valsi-registry  grammar-plugin loader; grammar/register + hot-reload
    ├─ grammar plugins (valsi-plan, valsi-instruction, valsi-promptfile, …)
    └─ valsi-graph     cross-artifact link graph
```

- **Server model** = the editor-agnostic parse, node tree, grammar-plugin,
  capability, and graph layers. It currently runs inside Emacs. Moving it to a
  headless process requires only the JSON-RPC envelope and process lifecycle;
  `valsi-proto-json-request` already enforces JSON-safe method values.
- **Client** = Emacs, where the differentiated value lives: turning the server's
  node model into bespoke **views** (font-lock, tabulated-list agendas/coverage,
  node-diff review UI) and **keymaps/transients** from raw buffers — the thing
  Emacs is uniquely good at. The buffer stays plain, editable markdown at all
  times (liveness invariant, client-side).
- **Agent brain** (`valsi-agent*`) is client-side and rides **MCP** / the provider
  transport — *not* part of AAP. AAP is artifacts-only.

### The node model (the contract)

A typed node overlaid on the buffer: `type`, buffer `region`, `confidence`
(`exact | loose`), the producing recognizer (provenance), props, children. Every
node round-trips losslessly (`parse → serialize` is the identity). This structure
is JSON-serializable and is the center of every AAP message.

### AAP method groups

The implemented surface is exactly `valsi-proto-methods` (advertised from
`initialize`, normatively specified in `doc/aap-spec.md` §4):

1. **Lifecycle / sync** — `initialize` (method advertisement),
   `artifact/didOpen`, `artifact/didChange` (full-text v0 sync),
   `artifact/didClose`.
2. **Grammar capability (adaptable core)** — `grammar/register` (also the hot
   reload: re-registering an id replaces it, no restart), `grammar/describe`,
   `grammar/list`, `grammar/detect`.
3. **Queries** — `artifact/symbols` (the node tree) and `artifact/capabilities`.
   The **degradation ladder is expressed as per-document capability
   advertisement**: the server reports which requests a document supports given
   the structure its grammar actually resolved — a grammar advertising what it
   can answer, not server incompleteness.
4. **Reference extension** — `artifact/planContext` (provisional plan-task
   context bundle; not part of the required set).

Planned, not implemented or advertised (non-normative until specified):

- **Navigation queries** — `nav/definition`, `nav/references`, `hover`,
  `graph/resolve`.  Cross-artifact links are currently answered in-process by
  `valsi-graph`, not through an AAP request.
- **Diagnostics** — server→client push `artifact/publishDiagnostics`
  (severities + code-action fixes).
- **Edits** — `artifact/applyEdit`, a node-diff / WorkspaceEdit analog with
  per-node accept/reject review; structure ops return edits, never mutate
  blindly.  Today the node-diff review is client-side (`doc/aap-spec.md` §8).
- **`grammar/reload`** as a distinct method; `grammar/register` covers it.

The spec is *extracted* from this running server (`doc/aap-spec.md`),
once two grammar genres prove adaptability — not designed up front.

## Grammars are plugins

Every artifact family (plan/tasks, instruction, prompt-file, memory, and the
v1.x decision/journal/changelog/handoff families) is an AAP grammar plugin: a set
of recognizers → node types → the requests/commands it advertises. Adding a new
artifact type is writing and registering a grammar — the third-party on-ramp
(a future grammar SDK).
