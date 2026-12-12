# Instruction files

Run `M-x valsi-instruction-effective-at-point` to see which instructions
apply at point. Valsi shows the path through the headings and any file
patterns in the YAML frontmatter.

## Scope

- **Location scope** (`AGENTS.md`/`CLAUDE.md`/`GEMINI.md`): the file's directory
  plus its `##` heading tree. Rules apply to work under that directory; deeper
  files refine shallower ones (nearest wins).
- **Predicate scope** (Cursor/Copilot): YAML frontmatter attaches the *whole
  file* to a set of globs — `globs:` (Cursor) or `applyTo:` (Copilot) — with
  `description:` as the trigger and `alwaysApply: true` making it global.

```yaml
---
description: Enforce API conventions
globs:
  - "src/api/**/*.ts"
alwaysApply: false
---
```

Globs may also be written inline as a flow array (`globs: ["a", "b"]`) or as
Cursor's comma-separated string (`globs: "*.ts,*.tsx"`); commas inside
`{ts,tsx}` brace patterns do not split. Trailing `# comments` are ignored and
a quoted `alwaysApply: "true"` counts as true.

## Imports and links

- **`@imports`** (`@./AGENTS.md`, `@~/.claude/x.md`, `@docs/architecture.md`)
  pull other files into context. An import may open a line or sit inline
  (`- Branching rules @docs/branching.md`); the `@` must follow whitespace or
  the line start, and the target must look like a path (starts with `~`, or
  contains a `/` or `.`), so a bare `@someone` mention is not an import.
  Imports inside inline code are ignored. They form a directed graph.
  `M-x valsi-instruction-import-graph` (`graph`) renders the transitive import
  tree rooted at the current file, marking `[missing]` targets and guarding
  cycles. `M-x valsi-instruction-follow` (`follow`) jumps to the `@import` or
  `[[link]]` at point.
- **`[[links]]`** let you visit another document without importing it.

## Lint

`M-x valsi-instruction-lint` reports two health issues over the resolved tree:

- **Dangling `@import`** — a target that does not resolve to a readable file.
- **Unscoped frontmatter** — a `.mdc`/`.instructions.md` file whose frontmatter
  declares no `globs`/`applyTo` and is not `alwaysApply: true`, so no tool can
  target it.

Valsi checks import targets when it knows the source directory.

## Sync instruction files

Run `M-x valsi-instruction-sync` in the file you want to share. Select the
other files that should receive its contents, such as `CLAUDE.md` and
`GEMINI.md`. Valsi marks the shared text in each target.

```
<!-- valsi:sync:begin (managed by valsi-instruction; do not edit inside) -->
…canonical content…
<!-- valsi:sync:end -->
```

Valsi asks before writing each file. Text outside the markers stays
intact, so you can keep tool-specific instructions there. Repeating
the sync with an unchanged source leaves the target unchanged.

Narrowing the source does not limit sync: it always uses the full buffer.
Managed regions already imported into the source are omitted, preventing
feedback when syncing a peer back to the original file. Nested or duplicate
managed regions in a target are consolidated. Unmatched markers stop the sync
before any file is written.

Open peers are updated through their visiting buffers. Save unsaved edits or
revert externally changed peers before syncing; Valsi checks all selected peers
before starting writes and checks each again after its confirmation prompt.
Peers that are symlinks to the source are skipped.

## Scaffold

`M-x valsi-instruction-scaffold` writes a starter instruction file (default
`AGENTS.md`) with the conventional `Setup` / `Build & test` / `Conventions`
scaffold and an emphasis marker, ready to fill in. Missing parent directories
(`.cursor/rules/`, `.github/instructions/`) are created, and the title drops the
`.instructions.md`/`.mdc`/`.md` suffix (`api.instructions.md` → `# api`).
