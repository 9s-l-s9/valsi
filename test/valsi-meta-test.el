;;; valsi-meta-test.el --- Check the release metadata gate -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Exercise make verify-meta against a temporary changelog.

;;; Code:

(require 'ert)
(require 'lisp-mnt)
(require 'valsi-test-emacs)

(ert-deftest valsi-meta-test-requires-literal-release-heading ()
  "An indented example or lookalike version cannot stand in for a release."
  (skip-unless (and (executable-find "make") (valsi-test-emacs-program)))
  (let* ((root (expand-file-name "../" (file-name-directory (locate-library "valsi.el" t))))
         (dir (make-temp-file "valsi-meta-" t))
         (default-directory (file-name-as-directory dir))
         (version (lm-version (expand-file-name "lisp/valsi.el" root)))
         (heading (format "## [%s] - 2026-07-04\n" version)))
    (unwind-protect
        (progn
          (dolist (name '("Makefile" "lisp" "valsi.scm" "recipes" "extensions"))
            (make-symbolic-link (expand-file-name name root) name))
          (dolist (sample (list heading (concat "    " heading)
                                (string-replace "." "X" heading)))
            (with-temp-file "CHANGELOG.md" (insert sample))
            (with-temp-buffer
              (let ((status (call-process "make" nil t nil "verify-meta"
                                          (concat "EMACS=" (valsi-test-emacs-program)))))
                (if (equal sample heading)
                    (should (zerop status))
                  (should-not (zerop status))
                  (should (search-backward "CHANGELOG.md has no" nil t)))))))
      (delete-directory dir t))))

(provide 'valsi-meta-test)
;;; valsi-meta-test.el ends here
