;;; valsi.scm --- Guix package + reproducible dev shell for Valsi
;;;
;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Usage:
;;;   guix build -f valsi.scm                 ; build + byte-compile the package
;;;   guix shell -D -f valsi.scm -- make check ; dev shell (build deps) + tests
;;;   guix shell -f valsi.scm                 ; a profile with Valsi installed
;;;
;;; The dev shell mirrors the Makefile's pinned tool set
;;; (nss-certs + emacs + emacs-markdown-mode + emacs-eat); see `guix-check'
;;; target.  See .github/workflows/ci.yml for the tested Emacs versions.

(use-modules (guix packages)
             (guix gexp)
             (guix git-download)
             (guix build-system emacs)
             ((guix licenses) #:prefix license:)
             (gnu packages emacs)
             (gnu packages emacs-xyz)
             (gnu packages nss))

(define %source-dir (dirname (current-filename)))

(package
  (name "emacs-valsi")
  (version "1.0.0")
  (source (local-file %source-dir "valsi-checkout"
                      #:recursive? #t
                      ;; In a checkout, only tracked files are package sources.
                      ;; A release archive has no Git metadata: keep its files.
                      #:select? (or (git-predicate %source-dir)
                                    (const #t))))
  (build-system emacs-build-system)
  (arguments
   (list
    ;; The library lives in lisp/; compile + install from there so the flat
    ;; valsi-*.el land on the site load-path and their inter-`require's resolve.
    #:phases
    #~(modify-phases %standard-phases
        (add-after 'unpack 'enter-lisp
          (lambda _ (chdir "lisp")))
        ;; emacs-build-system's generic check phase cannot discover this
        ;; project's ERT entry point. Run the same authoritative target used
        ;; by developers.
        (replace 'check
          (lambda* (#:key tests? #:allow-other-keys)
            (when tests?
              (with-directory-excursion ".."
                (invoke "make" "check")))))
        (add-after 'check 'exclude-experimental-harness
          (lambda _
            ;; emacs-build-system installs every .el in this directory, not
            ;; only Makefile's product graph. Keep the gated Pi-harness
            ;; experiments in the repository, but do not expose them as
            ;; installed features.
            (for-each delete-file '("valsi-harness.el" "valsi-pi.el"))))
        (add-after 'install 'install-pi-extension
          (lambda* (#:key outputs #:allow-other-keys)
            (let* ((out (assoc-ref outputs "out"))
                   (library
                    (car (find-files out "^valsi-terminal-agent\\.el$")))
                   (target (string-append
                            (dirname library) "/valsi-pi-extension")))
              (mkdir-p target)
              (copy-recursively "../extensions/valsi-pi" target)))))))
  ;; markdown-mode and Eat are runtime dependencies.  Agent CLIs such as Pi
  ;; come from the user's PATH so they can follow upstream releases; see
  ;; doc/adr/0018-agent-cli-from-path.md.
  (propagated-inputs (list emacs-markdown-mode emacs-eat))
  ;; Make an installed profile discover Valsi in both ordinary and -Q Emacs
  ;; launches.  emacs-build-system installs the files below this directory,
  ;; but package profiles do not inherit Emacs's own native search paths.
  (native-search-paths
   (list (search-path-specification
          (variable "EMACSLOADPATH")
          (files '("share/emacs/site-lisp")))))
  ;; TLS roots for network tools in the development shell.
  (native-inputs (list nss-certs))
  (home-page "https://github.com/9s-l-s9/valsi")
  (synopsis "Emacs application for agent artifacts and terminal agents")
  (description
   "Valsi is an Emacs client/server harness for the structured markdown
artifacts agents read and write --- plan/tasks, instruction (AGENTS.md/
CLAUDE.md), prompt-file (SKILL.md/subagents/commands), memory, changelog,
decision, and overview --- unified
by a cross-artifact link graph.  Grammars are @emph{descriptive}: tolerant
recognizers over plain markdown that annotate but never reject, so files stay
ordinary and portable.  It is the reference implementation of the Agent
Artifact Protocol (AAP), an LSP-style wire protocol whose grammars are
hot-registrable plugins.")
  (license license:gpl3+))
