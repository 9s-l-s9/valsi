;;; valsi-changelog.el --- Changelog grammar plugin -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Samuel Schmidt
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; AAP grammar plugin for CHANGELOG.md following Keep a Changelog.
;;
;; Evidence tier: standardized (keepachangelog.com + SemVer).  Recognizes the
;; `## [version] - date' release headings (and `## [Unreleased]'), the six
;; fixed category headings, and entry bullets.  Provides release navigation, a
;; releases dashboard, and a lint (descending SemVer order, duplicate versions,
;; ISO dates, empty or unknown categories).

;;; Code:

(require 'cl-lib)
(require 'valsi-node)
(require 'valsi-parse)
(require 'valsi-registry)
(require 'valsi-view)

(declare-function valsi-tree "valsi")

(defconst valsi-changelog-categories
  '("Added" "Changed" "Deprecated" "Removed" "Fixed" "Security")
  "The six Keep a Changelog category headings.")

(defconst valsi-changelog-release-re
  (let ((ver (concat "\\(?:\\(?1:Unreleased\\)\\|v?\\(?1:[0-9]+\\(?:\\.[0-9]+\\)*"
                     "\\(?:[-+][0-9A-Za-z.-]+\\)?\\)\\)"))
        ;; group 2: ` - date' (any text, so lint can flag non-ISO dates)
        ;; or `(date)'
        (date (lambda (sep)
                (concat "\\(?:" sep "[-–—][ \t]*\\(?2:[0-9]\\{4\\}-[0-9]\\{2\\}"
                        "-[0-9]\\{2\\}\\|[^\n]*\\)"
                        "\\|[ \t]+(\\(?2:[^)\n]*\\))\\)"))))
    ;; `[version]' (optionally linked) may be followed by anything; a bare
    ;; version must end the line or precede a date, so `## 2 reasons' is
    ;; not a release.
    (concat "^##[ \t]+\\(?:\\[" ver "\\]\\(?:([^)\n]*)\\)?"
            (funcall date "[ \t]*") "?"
            "\\|" ver "\\(?:" (funcall date "[ \t]+") "\\|[ \t]*$\\)\\)"))
  "Release heading recognizer: ## [version](link) - date.
Also accepts a bare `## version - date' and `## version (date)'.")

(defconst valsi-changelog-category-re
  "^###[ \t]+\\(Added\\|Changed\\|Deprecated\\|Removed\\|Fixed\\|Security\\)[ \t]*$"
  "Category heading recognizer.")

(defconst valsi-changelog-heading-re
  "^###[ \t]+\\(.*[^ \t\n]\\)[ \t]*$"
  "Any level-3 heading; under a release it is a (possibly unknown) category.")

;;;; Parse

(defun valsi-changelog-parse (content)
  "Parse CONTENT (a string) into an offset-based changelog node tree."
  (valsi-parse-in-content content #'valsi-changelog--parse-current))

(defun valsi-changelog--parse-current ()
  "Parse the current buffer into a changelog node tree (buffer positions)."
  (let ((root (valsi-node-create :type 'changelog
                                :beg (point-min) :end (point-max)
                                :recognizer 'valsi-changelog))
        (release nil) (category nil))
    (dolist (line (valsi-parse-lines (current-buffer)))
      (let ((text (valsi-line-text line)))
        (cond
         ((string-match valsi-changelog-release-re text)
          (let ((ver (match-string 1 text))
                (date (match-string 2 text)))
            (setq release (valsi-node-create
                           :type 'release
                           :beg (valsi-line-beg line) :end (valsi-line-end line)
                           :recognizer 'valsi-changelog-release
                           :props (list :version ver :date date
                                        :unreleased (and ver (string-match-p
                                                             "Unreleased" ver)))))
            (setq category nil)
            (valsi-node-add-child root release)))
         ((if release
              (string-match valsi-changelog-heading-re text)
            (string-match valsi-changelog-category-re text))
          (setq category (valsi-node-create
                          :type 'category
                          :beg (valsi-line-beg line) :end (valsi-line-end line)
                          :recognizer 'valsi-changelog-category
                          :props (list :name (match-string 1 text))))
          (valsi-node-add-child (or release root) category))
         ((valsi-parse-bullet text)
          (valsi-node-add-child
           (or category release root)
           (valsi-node-create :type 'entry
                             :beg (valsi-line-beg line) :end (valsi-line-end line)
                             :recognizer 'valsi-changelog-entry
                             :props (list :text (cdr (valsi-parse-bullet text)))))))))
    root))

;;;; Capabilities

(defun valsi-changelog-capabilities (root)
  "Advertise supported actions for ROOT."
  (let ((caps '(outline narrow)))
    (when (valsi-node-of-type root 'release)
      (setq caps (append caps '(next prev info dashboard lint))))
    caps))

;;;; Font-lock

(defvar valsi-changelog-font-lock-keywords
  `((,valsi-changelog-release-re (1 'valsi-id-face) (2 'valsi-meta-face nil t))
    ("^##[ \t]+\\[?Unreleased\\]?" . 'valsi-in-progress-face)
    (,valsi-changelog-category-re 1 'valsi-story-face))
  "Font-lock keywords for changelog buffers.")

;;;; SemVer precedence

(defun valsi-changelog--prerelease-compare (a b)
  "Compare dot-separated pre-release identifier lists A and B.
Return -1, 0 or 1 per SemVer 2.0: numeric identifiers compare
numerically and sort below alphanumeric ones; a shorter list that is a
prefix of the longer one sorts lower."
  (cond ((and (null a) (null b)) 0)
        ((null a) -1)
        ((null b) 1)
        (t (let* ((x (car a)) (y (car b))
                  (xn (string-match-p "\\`[0-9]+\\'" x))
                  (yn (string-match-p "\\`[0-9]+\\'" y)))
             (cond ((and xn yn (/= (string-to-number x) (string-to-number y)))
                    (if (< (string-to-number x) (string-to-number y)) -1 1))
                   ((and xn (not yn)) -1)
                   ((and yn (not xn)) 1)
                   ((and (not xn) (string< x y)) -1)
                   ((and (not xn) (string< y x)) 1)
                   (t (valsi-changelog--prerelease-compare (cdr a) (cdr b))))))))

(defun valsi-changelog-version-compare (a b)
  "Compare version strings A and B by SemVer precedence; return -1, 0 or 1.
A version with a pre-release sorts below the same version without one;
build metadata is ignored."
  (let* ((split (lambda (v)
                  (let* ((v (car (split-string v "\\+")))
                         (i (string-search "-" v)))
                    (cons (valsi-parse-sort-key (if i (substring v 0 i) v))
                          (and i (split-string (substring v (1+ i)) "\\." t))))))
         (pa (funcall split a)) (pb (funcall split b)))
    (cond ((valsi-parse-sort-key< (car pa) (car pb)) -1)
          ((valsi-parse-sort-key< (car pb) (car pa)) 1)
          ((and (cdr pa) (null (cdr pb))) -1)
          ((and (cdr pb) (null (cdr pa))) 1)
          (t (valsi-changelog--prerelease-compare (cdr pa) (cdr pb))))))

;;;; Commands

(defun valsi-changelog-next-release ()
  "Move to the next release heading."
  (interactive)
  (end-of-line)
  (if (re-search-forward valsi-changelog-release-re nil t)
      (beginning-of-line)
    (message "No further releases") (beginning-of-line)))

(defun valsi-changelog-previous-release ()
  "Move to the previous release heading."
  (interactive)
  (beginning-of-line)
  (unless (re-search-backward valsi-changelog-release-re nil t)
    (message "No previous releases")))

(defun valsi-changelog-info ()
  "Echo a summary of the release at point."
  (interactive)
  (let ((rel (valsi-node-at-line (valsi-tree) (point) 'release)))
    (if (not rel)
        (message "No release at point")
      (message "%s%s — %d categories, %d entries"
               (valsi-node-prop rel :version)
               (if (valsi-node-prop rel :date)
                   (format " (%s)" (valsi-node-prop rel :date)) "")
               (length (valsi-node-of-type rel 'category))
               (length (valsi-node-of-type rel 'entry))))))

(defun valsi-changelog--dashboard-entries (dates)
  "Return one tabulated row per release, including DATES on request."
  (mapcar
   (lambda (rel)
     (let ((version (or (valsi-node-prop rel :version) "?"))
           (count (number-to-string (length (valsi-node-of-type rel 'entry)))))
       (list (valsi-node-beg rel)
             (if dates
                 (vector version (or (valsi-node-prop rel :date) "–") count)
               (vector version count)))))
   (valsi-node-of-type (valsi-tree) 'release)))

(defun valsi-changelog-dashboard ()
  "Show the releases in this changelog as a table."
  (interactive)
  ;; Refresh must use the same columns until the table is reopened.
  (let* ((dates valsi-show-metadata)
         (entries (lambda () (valsi-changelog--dashboard-entries dates))))
    (valsi-view-tabulated
     "*Valsi changelog*"
     (if dates [("Version" 24 t) ("Date" 16 t) ("Entries" 8 t)]
       [("Version" 24 t) ("Entries" 8 t)])
     (funcall entries) entries)))

(defun valsi-changelog-lint ()
  "Lint the changelog: SemVer order, duplicates, ISO dates, categories."
  (interactive)
  (let* ((root (valsi-tree))
         (releases (valsi-node-of-type root 'release))
         (issues nil)
         (prev-ver nil))
    (dolist (rel releases)
      (let* ((ver (valsi-node-prop rel :version))
             (date (valsi-node-prop rel :date))
             (unreleased (valsi-node-prop rel :unreleased))
             (key (valsi-parse-sort-key ver))
             (cmp (and prev-ver key (valsi-changelog-version-compare
                                     prev-ver ver))))
        (unless unreleased
          (when (and date (not (string-match-p "\\`[0-9]\\{4\\}-[0-9]\\{2\\}-[0-9]\\{2\\}\\'" date)))
            (push (format "%s: non-ISO date %S" ver date) issues))
          (pcase cmp
            (-1 (push (format "%s out of order (should be newest-first)" ver)
                      issues))
            (0 (push (format "%s: duplicate version (same as %s)" ver prev-ver)
                     issues)))
          (when key (setq prev-ver ver)))
        (dolist (cat (valsi-node-of-type rel 'category))
          (let ((name (valsi-node-prop cat :name)))
            (unless (member name valsi-changelog-categories)
              (push (format "%s: unknown category %S" ver name) issues))
            (unless (valsi-node-of-type cat 'entry)
              (push (format "%s: empty category %s" ver name) issues))))))
    (if (null issues)
        (message "Valsi changelog: clean (%d releases)" (length releases))
      (valsi-view-with-result-buffer "*valsi-changelog-lint*"
        (erase-buffer)
        (insert (format "Changelog lint: %d issue(s)\n\n" (length issues)))
        (dolist (i (nreverse issues)) (insert "  - " i "\n"))
        (special-mode)
        (switch-to-buffer (current-buffer)))
      (message "Valsi changelog: %d issue(s)" (length issues)))))

;;;; Registration

(defun valsi-changelog-match (uri text)
  "Return a match score for a document URI + TEXT as a changelog."
  (let ((name (or uri "")) (score 0))
    (when (or (string-suffix-p "CHANGELOG" name case-fold-search)
              (string-suffix-p "CHANGELOG.md" name case-fold-search)
              (string-suffix-p "HISTORY.md" name case-fold-search)
              (string-suffix-p "NEWS.md" name case-fold-search))
      (cl-incf score 4))
    (when (and text (not (string-empty-p text)))
      (when (and (string-search "##" text)
                 (string-search "[" text)
                 (string-match-p "^##[ \t]+\\[Unreleased\\]" text))
        (cl-incf score 3))
      (when (and (string-search "###" text)
                 (string-match-p valsi-changelog-category-re text))
        (cl-incf score 2))
      (when (and (or (string-search "hangelog" text)
                     (and case-fold-search (string-search "HANGELOG" text)))
                 (string-match-p "[Kk]eep a [Cc]hangelog" text))
        (cl-incf score 2)))
    score))

(defun valsi-changelog-register ()
  "Register the changelog grammar plugin."
  (valsi-registry-register
   (list :id 'changelog
         :name "Changelog (Keep a Changelog)"
         :evidence 'standardized
         :match #'valsi-changelog-match
         :parse #'valsi-changelog-parse
         :font-lock valsi-changelog-font-lock-keywords
         :capabilities #'valsi-changelog-capabilities
         :commands '((next . valsi-changelog-next-release)
                     (prev . valsi-changelog-previous-release)
                     (info . valsi-changelog-info)
                     (dashboard . valsi-changelog-dashboard)
                     (lint . valsi-changelog-lint)))))

(provide 'valsi-changelog)
;;; valsi-changelog.el ends here
