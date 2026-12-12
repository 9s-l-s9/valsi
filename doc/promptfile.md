# Editing skills, subagents and commands

Valsi uses the file location and YAML frontmatter to identify the prompt
type. Run `M-x valsi-info` to see the detected type and fields.

| Type | Location | Required | Known optional |
|---|---|---|---|
| **skill** | `SKILL.md` | `name`, `description` | `license`, `allowed-tools`, `version`, `metadata` |
| **subagent** | `.claude/agents/*.md`, `agents/**` | `name`, `description` | `tools`, `model`, `color` |
| **command** | `.claude/commands/*.md`, `commands/**` | *(none)* | `description`, `argument-hint`, `allowed-tools`, `model`, `disable-model-invocation` |

## Validate the frontmatter

Run `M-x valsi-lint` or `M-x valsi-promptfile-validate` to find missing
required keys, warnings about unknown keys and descriptions that are too
short, too long or simply repeat the name. A command can consist entirely
of prompt text.

## Complete a key

`M-x valsi-promptfile-complete-key` offers the keys still missing for this
type of file. Select one to insert it in the frontmatter.

## Try a description

Run `M-x valsi-promptfile-test-fire` and enter an example request. Valsi
compares its keywords with the description and reports a likely, partial
or unlikely match. The agent may make a different choice.

## Argument placeholders

Valsi highlights `$ARGUMENTS` and positional arguments such as `$1`
and `$2` in command bodies.

## Scaffold a skill directory

`M-x valsi-promptfile-scaffold` creates
`SKILL.md` (with a `name`/`description` frontmatter template) alongside the
conventional `scripts/`, `references/`, and `assets/` siblings, then opens the
`SKILL.md` for editing.
