# Agent Artifact Protocol (AAP) — specification v0

**Draft v0.** Breaking changes are possible. See
[ADR 0004](adr/0004-artifact-protocol.md) for the protocol's scope
and [§9](#9-conformance) for conformance testing.

## 1. Scope and non-goals

AAP defines how clients query project documents such as Markdown plans,
instructions, prompts and decision records. It specifies the request
and response format, the node tree returned for a document and the
registration of grammars at runtime.

Implementations choose their own grammars. Agent execution, tools,
editor views and key bindings are outside the protocol.

## 2. Model overview

Grammars operate on document text independently of editor state.
They annotate the structures they recognize and leave the text intact.
Every document is valid. Partial matches can yield fewer capabilities.

The server holds the parsed tree, manages grammars and advertises
capabilities for each document. The client manages buffers and views.

## 3. Transport

A request is `METHOD` (a name) + `PARAMS` (an object) → a response object.
`lisp/valsi-server.el` is the reference JSON-RPC 2.0 stdio transport around the
JSON-safe `valsi-proto-json-request(method, params)` adapter.

Each request and response is one UTF-8 JSON object terminated by exactly one
ASCII LF (`0x0a`). CRLF is not accepted. Unicode U+2028 and U+2029 are JSON
content, not frame boundaries. A partial final record at EOF is a parse error;
the server then exits. Notifications omit `id` and receive no response.
Request ids are strings, numbers, or null and are echoed unchanged.

The server uses the standard JSON-RPC error codes:

- `-32700` parse error, including malformed JSON and unterminated records;
- `-32600` invalid request envelope;
- `-32601` unknown method;
- `-32602` invalid params; and
- `-32603` internal protocol/grammar failure.

The native `valsi-proto-request(method, params)` entry point remains available
to the Emacs client and returns Elisp node objects. The wire adapter returns
only JSON objects, arrays, strings, numbers, booleans, and null.

Method names group by prefix: `initialize`, `grammar/*`, `artifact/*`.

## 4. Methods (v0)

A conformant server MUST advertise all of the following from `initialize`.

### `initialize`
- **params**: none required.
- **result**: `{ capabilities: string[] }` — the method names this server
  supports (a superset of the required set below is allowed).

Required method set:
`initialize`, `grammar/register`, `grammar/describe`, `grammar/list`,
`grammar/detect`, `artifact/didOpen`, `artifact/didChange`,
`artifact/didClose`, `artifact/symbols`, `artifact/capabilities`.

The reference server additionally advertises `artifact/planContext`, a
provisional v0 method used by the [Pi extension](../extensions/valsi-pi/README.md).

### `grammar/register`
- **params**: `{ spec: GrammarDeclaration }` (see §6).
- **result**: `{ id: GrammarId, failed: { uri, message }[] }`.
- **effect (hot-reload)**: the server MUST re-resolve every currently-open
  document against the updated registry, with no reopen. This updates the
  capabilities of documents opened before the registration.
  Each document is re-resolved independently. A document that fails to parse
  under the updated registry does not fail the request or stop the others: the
  server closes it and lists it in `failed`, so it cannot block later
  registrations. `failed` is `[]` when every document was re-resolved.

### `grammar/describe`
- **params**: `{ id: GrammarId }`.
- **result**: `{ id, name: string, evidence: "standardized"|"converging"|"emergent", … }`.

### `grammar/list`
- **result**: `{ grammars: GrammarId[] }` — MUST include the always-present
  `generic` fallback.

### `grammar/detect`
- **params**: `{ uri: string, text: string }`.
- **result**: `{ id: GrammarId }` — the highest-scoring grammar for the document
  (falls back to `generic`). Detection is a pure function of `(uri, text)`.

### `artifact/didOpen` and `artifact/didChange`
- **params**: `{ uri: string, text: string }`.
- **result**: `{ uri, grammar: GrammarId, capabilities: Capability[], version: int }`.
- **semantics**: the server detects the grammar, parses `text` into the node
  model, caches it, and advertises capabilities. `version` starts at 1 on the
  first open and increments monotonically on every open/change of that `uri`.

### `artifact/didClose`
- **params**: `{ uri: string }`.
- **result**: `{ uri }`. The server forgets the document; a later
  `artifact/symbols` for it MUST return null.

### `artifact/symbols`
- **params**: `{ uri: string }`.
- **result**: the document's root `Node` (§5) in 0-based offset coordinates, or
  null if the document is not open.

### `artifact/capabilities`
- **params**: `{ uri: string }`.
- **result**: `{ capabilities: Capability[] }` — MUST equal the capabilities
reported by the most recent `didOpen`/`didChange` for that `uri`.

### `artifact/planContext` (reference extension)
- **params**: `{ uri: string, taskId: string }`.
- **result**: a read-only plan task context bundle (`id`, description, state,
  group, files, dependencies, traces, steps, and verification), or null when
  the open document is not a plan or the task does not exist.
- **semantics**: the context is derived from the same cached tree returned by
  `artifact/symbols`; it does not reread or mutate the artifact.

### Unknown methods
A server MUST respond with an object carrying an `error` field (it MUST NOT crash
the transport).

## 5. Node model

The semantic tree a server returns. Coordinates are **0-based offsets into the
document text** (a pure function of text — no buffer, no point). JSON shape (as
emitted by `valsi-node-to-plist`):

```json
{
  "type":       "task",            // string: the node kind (grammar-defined)
  "beg":        42,                // int: inclusive start offset
  "end":        87,                // int: exclusive end offset
  "confidence": "exact",           // "exact" | "loose"  (provenance)
  "recognizer": "valsi-plan-task",  // string|null: which recognizer produced it
  "props":      { "id": "T001" },  // object: typed, grammar-defined fields
  "children":   [ /* Node[] */ ]   // array of child nodes
}
```

Invariants a conformant tree MUST satisfy (checked by the suite):

1. **Typed.** Every node has a `type`.
2. **Confidence.** `confidence ∈ {exact, loose}` — descriptive provenance;
   `loose` marks a tolerant/heuristic recognition, never an error.
3. **Bounded, ordered offsets.** `0 ≤ beg ≤ end ≤ len(text)` for every node.
4. **Document order.** The tree is a *logical outline*, not a byte-containment
   tree: a heading/group node's own region is typically just its header line, and
   its children follow it in the document. The guarantee is therefore
   `parent.beg ≤ child.beg` (each child begins at or after its parent), and
   siblings appear in document order — **not** `child.end ≤ parent.end`.
5. **Round-trippable.** to-JSON → from-JSON preserves type/offsets/children —
   the wire form and the in-memory form agree. (`props` values are JSON scalars,
   arrays, or objects.)

`props` is an open, grammar-defined map (e.g. a plan `task` carries
`{id, state, deps, pathrefs, traces}`; an instruction `frontmatter` carries
`{description, globs, applyTo, alwaysApply}`). AAP does not standardize the keys —
only that `props` is a JSON object.

## 6. Grammar declaration

The wire-level `GrammarDeclaration` is JSON data, never executable code:

| Field | Type | Meaning |
|---|---|---|
| `id` | string, unique | grammar identity |
| `name` | string | human label |
| `evidence` | `standardized`\|`converging`\|`emergent` | evidence tier |
| `rootType` | string, optional | root node type; defaults to `document` |
| `match.uriSuffix` | string, optional | claim URIs ending in this suffix |
| `match.uriRegexp` | string, optional | claim URIs matching this Emacs regexp |
| `match.textRegexp` | string, optional | claim text matching this Emacs regexp |
| `match.score` | number | score returned when any match predicate succeeds |
| `recognizers` | `LineRecognizer[]` | declarative line-to-node recognizers |
| `capabilities` | `string[]` | statically advertised capabilities |

A `LineRecognizer` contains `type` and `regexp`, plus optional `confidence`
(`exact` or `loose`) and `properties`, an object mapping property names to
regexp capture indices. Example:

```json
{
  "id": "demo",
  "name": "Demo records",
  "evidence": "emergent",
  "rootType": "demo-document",
  "match": { "uriSuffix": ".demo", "score": 10 },
  "recognizers": [
    {
      "type": "record",
      "regexp": "^ITEM: +\\(.*\\)$",
      "properties": { "title": 1 }
    }
  ],
  "capabilities": ["outline", "demo-items"]
}
```

The reference server compiles this declaration into its internal matcher and
parser functions. Rich bundled grammars use the server-local Elisp plugin API
directly; executable functions never cross the protocol boundary. `evidence`
records the honesty of the mapping so clients can calibrate trust. The
`generic` grammar remains the universal fallback.

Declared regexps run inside the single-threaded server, and Emacs cannot
interrupt a running regexp match, so the reference server bounds their cost
instead of timing them out:

- **Exponential patterns are rejected.** Registration answers `-32602` for a
  back reference or a repeated group (`*`, `+`, or an interval) that itself
  contains a quantifier or an alternative, such as `\(a*\)*b` or
  `\(a\|aa\)*b`. Every remaining unbounded repetition (`*`, `+`, `\{m,\}`)
  applies to one fixed-width atom and can stop in at most N+1 places on N
  characters of input.
- **Polynomial cost is computed.** By induction over the pattern, one match
  attempt of a regexp R costs at most (|R|+1) · F · (N+1)^Q backtracking
  steps, where Q counts the unbounded repetitions (an interval wider than 16
  counts as one) and F is the product of the choice counts of `?`,
  alternatives and narrower intervals. An unanchored search adds up to N+1
  attempts, so the degree is D = Q+1; it is D = Q for a regexp starting with
  `` \` ``, or with `^` for a recognizer, whose subject is a single line.
- **Each regexp gets its own input limit** N, the largest value up to 2000
  characters (`valsi-registry-declarative-match-limit`) with
  (|R|+1) · F · (N+1)^D ≤ 10^8 (`valsi-registry-declarative-step-budget`,
  well under a second). Registration answers `-32602` when that limit would
  be below 256 characters. In practice this admits at most two unbounded
  repetitions counting the search loop, a worst case of O(N²): `.*x`,
  `` \`a*a*b `` and `^\(#+\) \(.*\)$` are accepted with the full limit,
  while `a*a*b`, `a*a*a*a*a*b`, `.*.*.*.*x` and
  `[a-z]*[a-z]*[a-z]*[a-z]*[a-z]*!x` are rejected. Longer input is not
  matched: `textRegexp` sees only that prefix of the text, a longer URI never
  matches `uriRegexp`, and a recognizer skips longer lines, which then
  resolve less detail.
- **Each request has a total budget.** A request may run many bounded matches
  (every line times every recognizer, one `textRegexp` per declared grammar,
  every document a registration re-parses), so declarative matching stops
  after one second of the request (`valsi-registry-declarative-time-budget`):
  declared grammars then score 0 in detection and resolve no further lines.
  A match only starts before that deadline, so a request spends at most the
  budget plus one bounded match in declared regexps.

Clients should still treat a request timeout as a wedged server and kill it;
the Pi `AAPClient` does so, and `close()` kills a server that has not exited
shortly after stdin closes.

## 7. Capabilities

`capabilities` is a set of opaque tokens advertised per document and
queryable via `artifact/capabilities`. The set is a pure function of the
resolved tree. Each grammar defines its own vocabulary in v0. Examples
include `outline`, `narrow`, `dashboard`, `effective`, `lint` and `dispatch`.

## 8. Edit envelope (informative, v0)

The reference client compares plans by task id with `valsi-plan-diff`.
Users can accept or reject individual additions, removals and changes.
`valsi-plan-apply-changes` applies the selection. Rejecting all changes
leaves the document untouched. Review runs in the client. AAP v0 has
no `artifact/applyEdit` method.

## 9. Conformance

`test/conformance/aap-conformance.el` (`make conformance`) asserts §4–§6 against
a server through the request boundary of §3. To certify a **foreign**
implementation, rebind `valsi-aap-request-function` to a client of that server and
run the suite; passing it is the v0 conformance bar. The suite covers: method
advertisement, unknown-method handling, grammar list/detect/describe, the
artifact lifecycle + monotonic versioning, capability agreement, the node-model
invariants (§5.1–§5.5), and grammar-registration hot-reload (§4).
