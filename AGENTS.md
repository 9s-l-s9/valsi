# Agent instructions

Run `make check` before committing (`make guix-check` without Emacs). Add ERT
coverage for new behavior. Changes to the Pi extension also need
`make test-extension`. Keep compiled `.elc` files and `doc/valsi.info` out of commits.

Use lexical binding, the `valsi-` prefix and docstrings for public commands.
Grammars in pure Elisp describe partial matches. Disabling Valsi must leave
the original bytes intact. Keep agent execution outside AAP. See
[architecture](doc/architecture.md) for the application boundary and
[ADRs](doc/adr/) for design decisions. Record new architectural decisions there.

The package header in `lisp/valsi.el` owns the version, URL and hard
dependencies. `make verify-meta` checks the release metadata.
