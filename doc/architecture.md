# Valsi architecture

The Markdown file holds the project data. Emacs manages the views,
comments and terminal sessions. Each agent CLI manages its own tools,
credentials, permissions and conversation history.

## Documents and grammars

The [Agent Artifact Protocol](aap-spec.md) (AAP) separates document
analysis from the editor. The [Emacs client](../lisp/valsi.el) calls
`valsi-proto-request` in process. External clients use JSON-RPC over
standard input and output through [`valsi-server-stdio`](../lisp/valsi-server.el)
and `valsi-proto-json-request`. Both paths use the same request handler.

1. [`valsi-proto`](../lisp/valsi-proto.el) stores each open document's
   text, version, grammar, node tree and capabilities. Opening or changing
   a document supplies its full text.
2. [`valsi-registry`](../lisp/valsi-registry.el) selects the grammar.
   Registering a grammar under an existing id replaces it and rechecks
   open documents.
3. [`valsi-parse`](../lisp/valsi-parse.el) and the grammar recognize
   structures such as tasks and headings. Each [node](../lisp/valsi-node.el)
   records its type, region, recognizer, confidence, properties and children.
   Server regions use zero-based text offsets.
4. The client maps the tree to buffer positions and offers the actions
   supported by the recognized structure. Unrecognized text remains
   editable. Parsing and disabling Valsi leave the original bytes intact.

### AAP requests

`initialize` advertises the methods in `valsi-proto-methods`.

| Purpose | Methods |
| --- | --- |
| List, inspect and select grammars | `grammar/list`, `grammar/describe`, `grammar/detect` |
| Add or replace a grammar | `grammar/register` |
| Synchronize a document | `artifact/didOpen`, `artifact/didChange`, `artifact/didClose` |
| Read the node tree and available actions | `artifact/symbols`, `artifact/capabilities` |
| Get task context (optional) | `artifact/planContext` |

Agent execution stays outside AAP.

The [cross-artifact graph](../lisp/valsi-graph.el), diagnostics,
verification and [plan review](plan-agent.md) run in Emacs. See
[ADR 0009](adr/0009-shared-graph-source-context.md) for adding a graph
source and [ADR 0001](adr/0001-descriptive-grammar.md) for grammar design.

## Projects and views

`valsi-project` identifies projects by canonical root and persists only
explicitly remembered roots. `valsi-projects` shares project snapshots
with the hub and restores each project's windows within the current
frame. Switching projects preserves buffers and running processes.
See the [project model](../design/multi-project.md).

`valsi-agents` groups named terminals by project in the workspace.
For [SSH projects](adr/0014-workspace-and-ssh.md), TRAMP and Eat connect
on explicit launch. Refreshing the list leaves disconnected roots alone.

`valsi-view` supplies [panel styles and key help](adr/0015-panel-style-and-keys.md).
Single-key actions belong in read-only views. Editing and terminal modes
reserve printable keys for input.

## Agent terminals

[`valsi-terminal-agent`](../lisp/valsi-terminal-agent.el) associates each
Eat terminal with a project and session name. Pi is the default CLI.
Codex, Claude Code and custom programs run through the same terminal
interface. A task's file references supply context. The CLI controls
access to files and commands. See [ADR 0006](adr/0006-artifact-application-terminal-agents.md).

Process state tells Valsi whether an agent is running. Task state comes
from the [Pi extension](../extensions/valsi-pi/README.md),
[OSC 7501 reports](adr/0016-terminal-status.md) or manual input. Valsi
keeps questions and unseen results in a [pending list](adr/0013-agent-attention.md)
without reading terminal text. Pi's read-only AAP queries are independent
of these status events.

[`valsi-compose`](../lisp/valsi-compose.el) keeps a [draft](adr/0017-agent-drafts.md)
for one live process. The terminal layer checks the recipient and paste
mode just before inserting text. The user submits the prompt in the CLI.

## Comments

Comments work independently of grammar detection.
`valsi-comment-store` stores [threads and text anchors](adr/0011-local-review-threads.md)
in local JSON files. `valsi-comment-media` handles
[PDF, DocView and image locations](adr/0012-document-comments.md).
`valsi-comments` draws overlays and displays the panel using Emacs
window rules. `valsi-comment-audio` runs local WAV tools on demand.
Only an explicit handoff copies discussion text into an agent prompt.
