# Valsi

**Keep your coding agents and Markdown plans side by side in Emacs.**

When one agent needs a decision and another finishes a task, Valsi shows
both in a single workspace across repositories. Preview the question,
reply in the terminal and jump back to the exact line in your plan.

Plans and decisions stay in ordinary Markdown. Valsi recognizes tasks,
links and headings so you can navigate, update and comment on them.

## Demo

![In Emacs, a developer answers a parser question, checks off the task and asks a second agent to update the Texinfo manual.](doc/demo/valsi.gif)

[Download the 40-second video](doc/demo/valsi.mp4?raw=true) ·
[Follow the keystrokes](doc/guide.md#demo-walkthrough)

Recorded in [Nano Emacs](https://github.com/rougier/nano-emacs) with scripted local agents.

## Getting started

Try the sample plan without an agent or API key. The
[package header](lisp/valsi.el#L6) lists the minimum Emacs version.

```sh
git clone https://github.com/9s-l-s9/valsi.git
cd valsi
emacs -Q -L lisp -l valsi-demo.el
```

On task **1.2** in [the sample plan](examples/PLAN.md), press `C-c n t`
to change `[ ]` to `[-]`.

For live sessions, [set up Valsi](doc/guide.md#installation) with
[Eat](https://codeberg.org/akib/emacs-eat) and an agent CLI such as Pi,
Codex or Claude Code. Open `M-x valsi-agents` and press `N` to start one.

## Contributing

See the [user guide](doc/guide.md), [architecture](doc/architecture.md)
and [contributor notes](AGENTS.md). Include ERT tests for new behavior
and run `make check` before committing. For Pi changes, also run
`make test-extension`.

## Inspiration

[Tree-sitter](https://tree-sitter.github.io/tree-sitter/) for grammars,
[LSP](https://microsoft.github.io/language-server-protocol/) for the editor
protocol and [Herdr](https://github.com/herdrdev/herdr) for managing agents.

*Valsi means [word](https://vlasisku.lojban.org/valsi) in Lojban.* · [GPL-3.0-or-later](COPYING)
