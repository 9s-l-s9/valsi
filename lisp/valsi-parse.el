;;; valsi-parse.el --- Shared pure-elisp recognizers for Valsi -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Samuel Schmidt
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Pure-elisp line/block recognizer helpers shared by every grammar plugin.
;; No tree-sitter dependency (see doc/adr/0002).  Recognizers are tolerant:
;; they annotate structure and never signal on unrecognized input.
;;
;; Grammar plugins build their own node trees on top of these primitives via
;; `valsi-parse-lines', which walks the buffer once yielding line records.

;;; Code:

(require 'cl-lib)
(require 'valsi-node)

;;;; Content parsing (the pure boundary)

(defun valsi-parse-in-content (content parse-fn)
  "Parse CONTENT (a string) with PARSE-FN, returning an offset-based node tree.
CONTENT is inserted into a temp buffer and PARSE-FN is called with no
arguments on that buffer (so ordinary buffer recognizers work).  The result
tree's BEG/END are then normalized to 0-based offsets into CONTENT, making the
parse a pure function of text -- independent of any live buffer or point.
When PARSE-FN is a symbol with a non-nil `valsi-parse-from-string' property
and CONTENT is single-byte (so character indexing is O(1)), PARSE-FN is
called directly with CONTENT and returns a 0-based tree without allocating
a temp buffer.
This is the seam a wire transport (or a non-Emacs server) plugs into."
  (let ((valsi-node--child-tails (make-hash-table :test #'eq)))
    (if (and (symbolp parse-fn)
             (get parse-fn 'valsi-parse-from-string)
             (= (length content) (string-bytes content)))
        (funcall parse-fn content)
      (with-temp-buffer
        (insert content)
        (let ((tree (funcall parse-fn)))
          ;; temp-buffer positions are 1-based; shift to 0-based content offsets.
          (valsi-node-shift tree (- (point-min)))
          tree)))))

;;;; Line records

(cl-defstruct (valsi-line (:constructor valsi-line-create)
                          (:constructor valsi-line--make (n beg end text indent fenced)))
  "One physical line of a buffer, with byte region and text.
FENCED is non-nil for a fenced code block line, delimiters included."
  n beg end text indent fenced)

(defconst valsi-parse-fence-re "^[ \t]*\\(`\\{3,\\}\\|~\\{3,\\}\\)\\(.*\\)$"
  "Fenced code block delimiter: three or more backticks or tildes.")

(defun valsi-parse--fence-open (text)
  "Return the fence string if TEXT opens a fenced code block, else nil.
A backtick fence's info string may not contain a backtick (CommonMark)."
  (when (and (string-match valsi-parse-fence-re text)
             (not (and (eq ?` (aref (match-string 1 text) 0))
                       (string-search "`" (match-string 2 text)))))
    (match-string 1 text)))

(defun valsi-parse--fence-close-p (text fence)
  "Return non-nil when TEXT closes the code block opened by FENCE.
The closer uses FENCE's character, is at least as long, and has no info."
  (and (string-match valsi-parse-fence-re text)
       (eq (aref fence 0) (aref (match-string 1 text) 0))
       (>= (length (match-string 1 text)) (length fence))
       ;; Blank info, as `string-blank-p' without another regexp.
       (let ((info (match-string 2 text)) (i 0))
         (while (and (< i (length info))
                     (memq (aref info i) '(?\s ?\t ?\n ?\r)))
           (setq i (1+ i)))
         (= i (length info)))))

(defsubst valsi-parse--lead-char (text)
  "Return the first character of TEXT that is not a space or tab, or nil.
A cheap guard that lets the per-line recognizers skip their regexps on
lines that cannot match; see `valsi-test-perf-regexp-working-set'."
  (let ((i 0) (n (length text)))
    (while (and (< i n) (memq (aref text i) '(?\s ?\t)))
      (setq i (1+ i)))
    (and (< i n) (aref text i))))

(defun valsi-parse-lines (&optional buffer keep-fenced)
  "Return a list of `valsi-line' for every line of BUFFER (or current).
Lines of fenced code blocks (delimiters included) are omitted, so no
grammar reads a checkbox or heading inside a fence as structure; an
unclosed fence runs to the end of the buffer, as in CommonMark.  With
KEEP-FENCED, return them too, marked by a non-nil `valsi-line-fenced'."
  (with-current-buffer (or buffer (current-buffer))
    (save-excursion
      (goto-char (point-min))
      (let ((inhibit-field-text-motion t)
            (pmax (point-max)) (n 0) (fence nil) acc)
        (while (< (point) pmax)
          (let* ((beg (point))
                 (skip (skip-chars-forward " \t"))
                 (next-char (char-after))
                 (_ (forward-line 1))
                 (node-end (point))
                 (end (if (and (> node-end beg)
                               (eq (char-before node-end) ?\n))
                          (1- node-end)
                        node-end))
                 (text (buffer-substring-no-properties beg end))
                 ;; Column of the first non-blank char, nil on a blank line.
                 (indent (and next-char (/= next-char ?\n) skip))
                 (lead (and indent next-char))
                 ;; Only a line led by a fence char can open or close a
                 ;; fence; the guard keeps the fence regexp off other lines.
                 (fenced (cond (fence
                                (when (and (eq lead (aref fence 0))
                                           (valsi-parse--fence-close-p
                                            text fence))
                                  (setq fence nil))
                                t)
                               ((and (memq lead '(?` ?~))
                                     (setq fence
                                           (valsi-parse--fence-open text)))
                                t))))
            (when (or keep-fenced (not fenced))
              (push (valsi-line--make n beg node-end text indent fenced)
                    acc)))
          (setq n (1+ n)))
        (nreverse acc)))))

;;;; Generic markdown recognizers

(defconst valsi-parse-heading-re "^\\(#\\{1,6\\}\\)[ \t]+\\(.*\\)$"
  "ATX heading recognizer (CommonMark allows at most six hashes).")

(defconst valsi-parse-heading-close-re "\\(?:\\`\\|[ \t]+\\)#+[ \t]*\\'"
  "Optional closing hash sequence of an ATX heading title.")

(defun valsi-parse-heading (text)
  "If TEXT is an ATX heading return (LEVEL . TITLE), else nil.
A closing sequence of hashes (\"## Foo ##\") is not part of TITLE."
  (when (and (> (length text) 0) (eq (aref text 0) ?#)
             (string-match valsi-parse-heading-re text))
    (let ((level (length (match-string 1 text)))
          (title (match-string 2 text)))
      (cons level
            (string-trim
             (if (string-search "#" title)
                 (replace-regexp-in-string valsi-parse-heading-close-re ""
                                           title t t)
               title))))))

(defconst valsi-parse-checkbox-re
  "^\\([ \t]*\\)-[ \t]+\\[\\(.\\)\\][ \t]+\\(.*\\)$"
  "GFM task-list checkbox recognizer (R1).")

(defun valsi-parse-state-char (char)
  "Map a checkbox CHAR (string of length 1) to a state symbol.
Descriptive: unknown chars are surfaced, never rewritten."
  (pcase char
    (" " 'open)
    ((or "x" "X") 'done)
    ((or "-" "~") 'in-progress)
    ("/" 'in-progress)
    ((or "c" "C") 'cancelled)
    (_ 'unknown)))

(defun valsi-parse-checkbox (text &optional single-line)
  "If TEXT is a checkbox line return a plist, else nil.
Plist keys: :indent (columns) :state :char :rest :rest-offset.
When SINGLE-LINE is non-nil, callers guarantee TEXT contains no newlines."
  (let ((len (length text))
        (i 0) c)
    (while (and (< i len) (or (eq (setq c (aref text i)) ?\s) (eq c ?\t)))
      (setq i (1+ i)))
    (when (and (< i len) (eq (aref text i) ?-))
      (let ((indent i)
            (b (1+ i)))
        ;; Fast path for the canonical `"- [c] ..."' shape.
        (if (and (< (+ indent 6) len)
                 (eq (aref text b) ?\s)
                 (eq (aref text (+ indent 2)) ?\[)
                 (eq (aref text (+ indent 4)) ?\])
                 (eq (aref text (+ indent 5)) ?\s)
                 (not (eq (aref text (+ indent 3)) ?\n))
                 (let ((r (+ indent 6)))
                   (not (or (eq (aref text r) ?\s) (eq (aref text r) ?\t))))
                 (or single-line (not (string-search "\n" text (+ indent 6)))))
            (let* ((cc (aref text (+ indent 3)))
                   (ch (pcase cc
                         (?\s " ") (?x "x") (?X "X") (?- "-")
                         (?~ "~") (?/ "/") (?c "c") (?C "C")
                         (_ (char-to-string cc))))
                   (state (pcase cc
                            (?\s 'open)
                            ((or ?x ?X) 'done)
                            ((or ?- ?~ ?/) 'in-progress)
                            ((or ?c ?C) 'cancelled)
                            (_ 'unknown))))
              (list :indent indent
                    :char ch
                    :state state
                    :rest (substring text (+ indent 6))
                    :rest-offset (+ indent 6)))
          (while (and (< b len)
                      (or (eq (setq c (aref text b)) ?\s) (eq c ?\t)))
            (setq b (1+ b)))
          (when (and (> b (1+ indent))
                     (< (+ b 3) len)
                     (eq (aref text b) ?\[)
                     (eq (aref text (+ b 2)) ?\])
                     (not (eq (aref text (1+ b)) ?\n)))
            (let ((r (+ b 3)))
              (while (and (< r len)
                          (or (eq (setq c (aref text r)) ?\s) (eq c ?\t)))
                (setq r (1+ r)))
              (when (and (> r (+ b 3))
                         (or single-line (not (string-search "\n" text r))))
                (let* ((cc (aref text (1+ b)))
                       (ch (pcase cc
                             (?\s " ") (?x "x") (?X "X") (?- "-")
                             (?~ "~") (?/ "/") (?c "c") (?C "C")
                             (_ (char-to-string cc))))
                       (state (pcase cc
                                (?\s 'open)
                                ((or ?x ?X) 'done)
                                ((or ?- ?~ ?/) 'in-progress)
                                ((or ?c ?C) 'cancelled)
                                (_ 'unknown))))
                  (list :indent indent
                        :char ch
                        :state state
                        :rest (substring text r)
                        :rest-offset r))))))))))

(defconst valsi-parse-bullet-re "^\\([ \t]*\\)-[ \t]+\\(.*\\)$"
  "Plain list bullet (used for step recognition, R7).")

(defun valsi-parse-bullet (text)
  "If TEXT is a plain (non-checkbox) bullet return (INDENT . REST), else nil."
  (when (and (eq (valsi-parse--lead-char text) ?-)
             (string-match valsi-parse-bullet-re text)
             (not (valsi-parse-checkbox text)))
    (cons (- (match-end 1) (match-beginning 1)) (match-string 2 text))))

;;;; Inline recognizers (operate on a task's rest-text)

(defconst valsi-parse-tag-re "\\[\\([A-Za-z0-9][A-Za-z0-9._-]*\\)\\]"
  "Bracketed tag recognizer (R3): [P], [US1], [label].")

(defconst valsi-parse--lead-id-re
  "[ \t]*\\(?:T[0-9]+\\(?:\\.[0-9]+\\)*\\|[0-9]+\\(?:\\.[0-9]+\\)*\\)\\.?\\(?:[ \t)]\\|\\'\\)"
  "A task id that may sit among the leading tags (cf. `valsi-parse-id-re').")

(defconst valsi-parse--lead-tag-re (concat "[ \t]*" valsi-parse-tag-re)
  "A bracketed tag among the leading tokens.")

(defconst valsi-parse--lead-story-re "[ \t]*\\(US[0-9]+\\)\\b"
  "A bare story id among the leading tokens.")

(defun valsi-parse--match-at (regexp text pos)
  "Return non-nil when REGEXP matches TEXT exactly at POS (match data set)."
  (eq pos (string-match regexp text pos)))

(defun valsi-parse-tags (text &optional start-pos id-already-seen)
  "Return a list of (TAG-STRING . KIND) recognized in leading TEXT.
KIND is one of `parallel', `story', `label'.  Also matches bare US1.
Only the leading run of tokens counts: bracketed tags, bare story ids,
and at most one task id (speckit puts it first: \"T001 [P] [US1] do\").
Brackets after the first word of free description (citations, link text)
are not tags.  Optional START-POS and ID-ALREADY-SEEN resume after a
leading id that the caller already matched."
  (let ((tags nil)
        (pos (or start-pos 0))
        (id-seen id-already-seen)
        (done nil)
        (len (length text))
        lead)
    (while (not done)
      ;; Each token kind starts with a distinct character, so dispatch on
      ;; the next non-blank one: a regexp that cannot match at POS would
      ;; otherwise scan the rest of the line before failing.
      (setq lead (let ((i pos))
                   (while (and (< i len) (memq (aref text i) '(?\s ?\t)))
                     (setq i (1+ i)))
                   (and (< i len) (aref text i))))
      (cond
       ;; [TAG], but not the text of a markdown link [text](url)
       ((and (eq lead ?\[)
             (valsi-parse--match-at valsi-parse--lead-tag-re text pos)
             (not (and (< (match-end 0) len)
                       (eq ?\( (aref text (match-end 0))))))
        (let ((tok (match-string 1 text)))
          (push (cons tok (valsi-parse--tag-kind tok)) tags)
          (setq pos (match-end 0))))
       ;; bare story id: US1
       ((and (eq lead ?U)
             (valsi-parse--match-at valsi-parse--lead-story-re text pos))
        (let ((tok (match-string 1 text)))
          (unless (assoc tok tags)
            (push (cons tok 'story) tags))
          (setq pos (match-end 0))))
       ((and (not id-seen)
             lead (or (eq lead ?T) (<= ?0 lead ?9))
             (valsi-parse--match-at valsi-parse--lead-id-re text pos))
        (setq id-seen t
              pos (match-end 0)))
       (t (setq done t))))
    (nreverse tags)))

(defun valsi-parse--tag-kind (tok)
  "Classify tag TOK into a kind symbol."
  (cond ((string= tok "P") 'parallel)
        ((and (>= (length tok) 3)
              (eq (aref tok 0) ?U) (eq (aref tok 1) ?S)
              (string-match-p "\\`US[0-9]+\\'" tok))
         'story)
        (t 'label)))

(defconst valsi-parse-id-re
  "\\`\\(?:\\[[^]]*\\][ \t]*\\)*\\(T[0-9]+\\(?:\\.[0-9]+\\)*\\|[0-9]+\\(?:\\.[0-9]+\\)*\\)\\.?[ \t)]"
  "Leading task-id recognizer (R2): Tnnn, T001.1, or kiro 1 / 1.2.")

(defun valsi-parse--id-span (text)
  "Return (ID . MATCH-END) for a leading task id in TEXT (R2), or nil.
MATCH-END matches `valsi-parse-id-re' (including its trailing delimiter)."
  (let ((len (length text))
        (i 0) c)
    (when (> len 0)
      (setq c (aref text 0))
      (when (or (eq c ?\[) (eq c ?T) (and case-fold-search (eq c ?t))
                (<= ?0 c ?9))
        (let ((ok t))
          (while (and ok (< i len) (eq (aref text i) ?\[))
            (let ((close (string-search "]" text (1+ i))))
              (if close
                  (progn
                    (setq i (1+ close))
                    (while (and (< i len)
                                (or (eq (setq c (aref text i)) ?\s)
                                    (eq c ?\t)))
                      (setq i (1+ i))))
                (setq ok nil))))
          (when (and ok (< i len))
            (let ((id-start i))
              (setq c (aref text i))
              (when (or (eq c ?T) (and case-fold-search (eq c ?t)))
                (setq i (1+ i)))
              (let ((d0 i))
                (while (and (< i len) (<= ?0 (aref text i) ?9))
                  (setq i (1+ i)))
                (when (> i d0)
                  (while (and (< (1+ i) len)
                              (eq (aref text i) ?.)
                              (<= ?0 (aref text (1+ i)) ?9))
                    (setq i (+ i 2))
                    (while (and (< i len) (<= ?0 (aref text i) ?9))
                      (setq i (1+ i))))
                  (let ((id-end i))
                    (when (and (< i len) (eq (aref text i) ?.))
                      (setq i (1+ i)))
                    (when (and (< i len)
                               (let ((term (aref text i)))
                                 (or (eq term ?\s) (eq term ?\t)
                                     (eq term ?\)))))
                      (cons (substring text id-start id-end) (1+ i)))))))))))))

(defun valsi-parse-id (text)
  "Return the leading task id string in TEXT (R2), or nil."
  (car (valsi-parse--id-span text)))

(defun valsi-parse-sort-key (id)
  "Parse an id string ID into a numeric sort key list.
\"T101\" -> (101), \"1.2\" -> (1 2), nil/garbage -> nil."
  (when id
    (let ((len (length id)) (i 0) c)
      (while (and (< i len)
                  (setq c (aref id i))
                  (not (or (<= ?0 c ?9) (eq c ?.))))
        (setq i (1+ i)))
      (let (parts)
        (while (and (< i len)
                    (setq c (aref id i))
                    (or (<= ?0 c ?9) (eq c ?.)))
          (if (eq c ?.)
              (setq i (1+ i))
            (let ((val (- c ?0)))
              (setq i (1+ i))
              (while (and (< i len)
                          (setq c (aref id i))
                          (<= ?0 c ?9))
                (setq val (+ (* val 10) (- c ?0))
                      i (1+ i)))
              (if (and (null parts) (= i len))
                  (setq parts (list val))
                (push val parts)))))
        (if (cdr parts) (nreverse parts) parts)))))

(defun valsi-parse-sort-key< (a b)
  "Return non-nil when sort key A precedes B."
  (cond ((and (null a) (null b)) nil)
        ((null a) t)
        ((null b) nil)
        ((= (car a) (car b)) (valsi-parse-sort-key< (cdr a) (cdr b)))
        (t (< (car a) (car b)))))

(defconst valsi-parse-dep-re "(depends on \\([^)]*\\))"
  "Inline dependency recognizer (R5).")

(defun valsi-parse-deps (text)
  "Return a list of dependency-ref strings from TEXT (R5)."
  (when (string-search "(" text)
    (let* ((hit (string-search "(depends on " text))
           (body (cond
                  (hit
                   (let* ((start (+ hit 12))
                          (end (string-search ")" text start)))
                     (when end (substring text start end))))
                  ((and case-fold-search (string-match valsi-parse-dep-re text))
                   (match-string 1 text)))))
      (when body
        (if (and (not (string-empty-p body))
                 (not (string-search " " body))
                 (not (string-search "," body))
                 (not (string-search "\t" body)))
            (list body)
          (mapcar #'string-trim
                  (split-string body "[ ,]+" t)))))))

(defconst valsi-parse-pathref-re "`\\([^`\n]*?/[^`\n]*?\\(?::[0-9]+\\)?\\)`"
  "Backticked path-ref recognizer (R6b).")

(defun valsi-parse-pathrefs (text)
  "Return a list of backticked path-refs from TEXT (R6b)."
  (when (and (string-search "`" text) (string-search "/" text))
    (let (refs (start 0))
      (while (string-match valsi-parse-pathref-re text start)
        (push (match-string 1 text) refs)
        (setq start (match-end 0)))
      (nreverse refs))))

(defconst valsi-parse-req-re
  "_Requirements:[ \t]*\\(.*?\\)_\\(?:[^[:alnum:]_]\\|$\\)"
  "Kiro requirements trace recognizer (R6a).
The closing underscore is the first one not followed by a word character,
so ids that contain underscores (FR_2, REQ_1_2) are kept whole.")

(defun valsi-parse-requirements (text)
  "Return a list of requirement ids if TEXT is an R6a trace line."
  (when (and (string-search "_Requirements:" text)
             (string-match valsi-parse-req-re text))
    (mapcar #'string-trim
            (split-string (match-string 1 text) "[ ,]+" t))))

(defconst valsi-parse-meta-re
  "^[ \t]*\\*\\*\\(Purpose\\|Goal\\|Independent Test\\|Checkpoint\\|Files\\|Spec\\|Verify\\):?\\*\\*:?"
  "Group/task meta-field recognizer (R4/R9/R10 labels).
Tolerates the colon inside (`**Verify:**') or outside (`**Verify**:') the bold.")

(defun valsi-parse-meta-label (text)
  "Return the meta label keyword in TEXT (downcased symbol) or nil."
  (when (and (eq (valsi-parse--lead-char text) ?*)
             (string-match valsi-parse-meta-re text))
    (intern (downcase (string-replace " " "-" (match-string 1 text))))))

(provide 'valsi-parse)
;;; valsi-parse.el ends here
