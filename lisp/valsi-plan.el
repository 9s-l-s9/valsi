;;; valsi-plan.el --- Plan/tasks grammar plugin for Valsi -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Samuel Schmidt
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The flagship AAP grammar plugin: plan/tasks files (Spec-Kit, Kiro,
;; Superpowers, GSD, and plain dialects).  Descriptive recognizers R1-R12
;; per design/plan-grammar.md.  Provides the parse, dialect detection,
;; font-lock, and the navigation/state/query/dashboard/lint commands.
;;
;; Registered as a grammar plugin; the client dispatches its :commands.

;;; Code:

(require 'cl-lib)
(require 'flymake)
(require 'valsi-node)
(require 'valsi-parse)
(require 'valsi-project)
(require 'valsi-registry)
(require 'valsi-view)

(declare-function project-current "project")
(declare-function project-root "project")
;; Provided by the client (valsi.el): the current buffer's tree in buffer
;; coordinates, fetched through the proto layer and cached.  Commands are the
;; interactive client surface of the grammar, so they read the client's tree
;; rather than reparsing the live buffer.
(declare-function valsi-tree "valsi")
;; Rung-6 agent bridge (valsi-plan-agent.el requires this file, so we only
;; declare its commands here to avoid a require cycle; they resolve at runtime.)
(declare-function valsi-plan-dispatch-task "valsi-plan-agent")
(declare-function valsi-plan-dispatch-next "valsi-plan-agent")
(declare-function valsi-plan-run-verification "valsi-plan-agent")
(declare-function valsi-plan-complete-with-verification "valsi-plan-agent")
(declare-function valsi-plan-distill "valsi-plan-agent")
(declare-function valsi-plan-review-update "valsi-plan-review")

;;;; Parse

(defun valsi-plan-parse (content)
  "Parse CONTENT (a string) into an offset-based plan/tasks node tree."
  (valsi-parse-in-content content #'valsi-plan--parse-current))

(put 'valsi-plan--parse-current 'valsi-parse-from-string t)

(defun valsi-plan--finish-dialect (root speckit kiro superpowers gsd)
  "Set ROOT's `:dialect' property from SPECKIT, KIRO, SUPERPOWERS, and GSD."
  (valsi-node-put root :dialect
                  (if (and (zerop speckit) (zerop kiro)
                           (zerop superpowers) (zerop gsd))
                      'plain
                    (let ((best 'speckit) (best-score speckit))
                      (when (> kiro best-score) (setq best 'kiro best-score kiro))
                      (when (> superpowers best-score)
                        (setq best 'superpowers best-score superpowers))
                      (when (> gsd best-score) (setq best 'gsd))
                      best)))
  root)

(defun valsi-plan--parse-string (content)
  "Parse string CONTENT directly into a 0-based plan/tasks node tree.
Streams lines over CONTENT without creating a temporary buffer or
allocating line records and substrings for prose or fenced lines."
  (let* ((len (length content))
         (root (valsi-node--make 'plan 0 len 'exact 'valsi-plan nil nil))
         (heading-stack nil)          ; (level . group-node), innermost first
         (task-stack nil)             ; task nodes, deepest first
         (current-group root)
         (current-task nil)
         (speckit 0) (kiro 0) (superpowers 0) (gsd 0)
         (pos 0) (n 0) (fence nil)
         (next-req (string-search "_Requirements:" content 0)))
    (while (< pos len)
      (let* ((nl (string-search "\n" content pos))
             (eol (or nl len))
             (node-end (if nl (1+ nl) len))
             (i pos))
        (while (and (< i eol)
                    (let ((c (aref content i))) (or (eq c ?\s) (eq c ?\t))))
          (setq i (1+ i)))
        (when (< i eol)
          (let* ((indent (- i pos))
                 (lead (aref content i))
                 (fenced
                  (cond
                   (fence
                    (when (and (eq lead (aref fence 0))
                               (valsi-parse--fence-close-p
                                (substring content pos eol) fence))
                      (setq fence nil))
                    t)
                   ((and (or (eq lead ?`) (eq lead ?~))
                         (setq fence
                               (valsi-parse--fence-open
                                (substring content pos eol))))
                    t))))
            (unless fenced
              (when (and next-req (< next-req pos))
                (setq next-req (string-search "_Requirements:" content pos)))
              (let ((has-req (and next-req (< next-req eol))))
                (cond
                 ;; Heading -> group; reset the task context.
                 ((and (= indent 0) (eq lead ?#))
                  (let* ((text (substring content pos eol))
                         (heading (valsi-parse-heading text)))
                    (if heading
                        (let ((g (valsi-node--make
                                  'group pos node-end 'exact 'valsi-plan-r4
                                  (list :level (car heading) :title (cdr heading))
                                  nil)))
                          (when (and (cdr heading)
                                     (string-match-p "\\`Task [0-9]" (cdr heading)))
                            (setq superpowers (1+ superpowers)))
                          (setq heading-stack (valsi-plan--push-group
                                               root heading-stack g)
                                current-group g
                                task-stack nil
                                current-task nil))
                      (when has-req
                        (let ((attached (valsi-plan--attach-line-bounds
                                         pos node-end text lead
                                         current-task current-group t)))
                          (when (and attached (eq (valsi-node-type attached) 'trace)
                                     (= (length (valsi-node-prop current-task :traces))
                                        (length (valsi-node-prop attached :reqs))))
                            (setq kiro (1+ kiro))))))))
                 ;; Checkbox or bullet line.
                 ((eq lead ?-)
                  (let* ((text (substring content pos eol))
                         (checkbox (valsi-parse-checkbox text t)))
                    (if checkbox
                        (let* ((task (valsi-plan--task-node-bounds
                                      n pos node-end checkbox))
                               (id (valsi-node-prop task :id)))
                          (when id
                            (let ((c (aref id 0)))
                              (cond ((eq c ?T) (setq speckit (1+ speckit)))
                                    ((<= ?0 c ?9) (setq kiro (1+ kiro))))))
                          (setq task-stack (valsi-plan--push-task
                                            task task-stack current-group)
                                current-task task))
                      (let ((attached (valsi-plan--attach-line-bounds
                                       pos node-end text lead
                                       current-task current-group has-req)))
                        (when (and attached (eq (valsi-node-type attached) 'trace)
                                   (= (length (valsi-node-prop current-task :traces))
                                      (length (valsi-node-prop attached :reqs))))
                          (setq kiro (1+ kiro)))))))
                 ;; GSD <tasks> marker, meta label, or _Requirements: trace.
                 ((or has-req (eq lead ?*) (and (= indent 0) (eq lead ?<)))
                  (let ((text (substring content pos eol)))
                    (when (and (= indent 0) (eq lead ?<)
                               (string-prefix-p "<tasks>" text))
                      (setq gsd 10))
                    (let ((attached (valsi-plan--attach-line-bounds
                                     pos node-end text lead
                                     current-task current-group has-req)))
                      (when (and attached (eq (valsi-node-type attached) 'trace)
                                 (= (length (valsi-node-prop current-task :traces))
                                    (length (valsi-node-prop attached :reqs))))
                        (setq kiro (1+ kiro)))))))))))
        (setq pos node-end
              n (1+ n))))
    (valsi-plan--finish-dialect root speckit kiro superpowers gsd)))

(defun valsi-plan--parse-current (&optional content)
  "Parse the current buffer (or string CONTENT) into a plan/tasks node tree.
When CONTENT is non-nil and single-byte, returns 0-based content offsets
directly; otherwise streams lines from the current buffer in 1-based
buffer positions."
  (if content
      (valsi-plan--parse-string content)
    (save-excursion
      (goto-char (point-min))
      (let* ((inhibit-field-text-motion t)
             (pmin (point-min))
             (pmax (point-max))
             (root (valsi-node--make 'plan pmin pmax 'exact 'valsi-plan nil nil))
             (heading-stack nil)          ; (level . group-node), innermost first
             (task-stack nil)             ; task nodes, deepest first
             (current-group root)
             (current-task nil)
             (speckit 0) (kiro 0) (superpowers 0) (gsd 0)
             (n 0) (fence nil)
             (next-req (save-excursion
                         (when (search-forward "_Requirements:" nil t)
                           (match-beginning 0)))))
        (while (< (point) pmax)
          (let* ((beg (point))
                 (indent (skip-chars-forward " \t"))
                 (lead (char-after))
                 (_ (forward-line 1))
                 (node-end (point))
                 (eol (if (and (> node-end beg)
                               (eq (char-before node-end) ?\n))
                          (1- node-end)
                        node-end)))
            (when (and lead (/= lead ?\n))
              (let ((fenced
                     (cond
                      (fence
                       (when (and (eq lead (aref fence 0))
                                  (valsi-parse--fence-close-p
                                   (buffer-substring-no-properties beg eol) fence))
                         (setq fence nil))
                       t)
                      ((and (or (eq lead ?`) (eq lead ?~))
                            (setq fence
                                  (valsi-parse--fence-open
                                   (buffer-substring-no-properties beg eol))))
                       t))))
                (unless fenced
                  (when (and next-req (< next-req beg))
                    (setq next-req
                          (save-excursion
                            (goto-char beg)
                            (when (search-forward "_Requirements:" nil t)
                              (match-beginning 0)))))
                  (let ((has-req (and next-req (< next-req eol))))
                    (cond
                     ;; Heading -> group; reset the task context.
                     ((and (= indent 0) (eq lead ?#))
                      (let* ((text (buffer-substring-no-properties beg eol))
                             (heading (valsi-parse-heading text)))
                        (if heading
                            (let ((g (valsi-node--make
                                      'group beg node-end 'exact 'valsi-plan-r4
                                      (list :level (car heading)
                                            :title (cdr heading))
                                      nil)))
                              (when (and (cdr heading)
                                         (string-match-p
                                          "\\`Task [0-9]" (cdr heading)))
                                (setq superpowers (1+ superpowers)))
                              (setq heading-stack (valsi-plan--push-group
                                                   root heading-stack g)
                                    current-group g
                                    task-stack nil
                                    current-task nil))
                          (when has-req
                            (let ((attached (valsi-plan--attach-line-bounds
                                             beg node-end text lead
                                             current-task current-group t)))
                              (when (and attached
                                         (eq (valsi-node-type attached) 'trace)
                                         (= (length (valsi-node-prop current-task :traces))
                                            (length (valsi-node-prop attached :reqs))))
                                (setq kiro (1+ kiro))))))))
                     ;; Checkbox or bullet line.
                     ((eq lead ?-)
                      (let* ((text (buffer-substring-no-properties beg eol))
                             (checkbox (valsi-parse-checkbox text t)))
                        (if checkbox
                            (let* ((task (valsi-plan--task-node-bounds
                                          n beg node-end checkbox))
                                   (id (valsi-node-prop task :id)))
                              (when id
                                (let ((c (aref id 0)))
                                  (cond ((eq c ?T) (setq speckit (1+ speckit)))
                                        ((<= ?0 c ?9) (setq kiro (1+ kiro))))))
                              (setq task-stack (valsi-plan--push-task
                                                task task-stack current-group)
                                    current-task task))
                          (let ((attached (valsi-plan--attach-line-bounds
                                           beg node-end text lead
                                           current-task current-group has-req)))
                            (when (and attached
                                       (eq (valsi-node-type attached) 'trace)
                                       (= (length (valsi-node-prop current-task :traces))
                                          (length (valsi-node-prop attached :reqs))))
                              (setq kiro (1+ kiro)))))))
                     ;; GSD <tasks> marker, meta label, or _Requirements: trace.
                     ((or has-req (eq lead ?*) (and (= indent 0) (eq lead ?<)))
                      (let ((text (buffer-substring-no-properties beg eol)))
                        (when (and (= indent 0) (eq lead ?<)
                                   (string-prefix-p "<tasks>" text))
                          (setq gsd 10))
                        (let ((attached (valsi-plan--attach-line-bounds
                                         beg node-end text lead
                                         current-task current-group has-req)))
                          (when (and attached
                                     (eq (valsi-node-type attached) 'trace)
                                     (= (length (valsi-node-prop current-task :traces))
                                        (length (valsi-node-prop attached :reqs))))
                            (setq kiro (1+ kiro))))))))))))
          (setq n (1+ n)))
        (valsi-plan--finish-dialect root speckit kiro superpowers gsd)))))

(defun valsi-plan--group-node (line heading)
  "Build the group node (R4) for LINE, whose parsed HEADING is (LEVEL . TITLE)."
  (valsi-node--make
   'group (valsi-line-beg line) (valsi-line-end line) 'exact 'valsi-plan-r4
   (list :level (car heading) :title (cdr heading)) nil))

(defun valsi-plan--push-group (root heading-stack group)
  "Attach GROUP under the enclosing heading in HEADING-STACK, or under ROOT.
HEADING-STACK is a list of (LEVEL . GROUP-NODE), innermost first; headings
at the same or a deeper level than GROUP are closed.  Return the new stack
with GROUP on top."
  (let ((level (valsi-node-prop group :level)))
    (while (and heading-stack (>= (caar heading-stack) level))
      (pop heading-stack))
    (valsi-node-add-child (if heading-stack (cdar heading-stack) root) group)
    (cons (cons level group) heading-stack)))

(defun valsi-plan--task-node-bounds (line-n beg end checkbox)
  "Build the task node (R1) for LINE-N spanning BEG..END from CHECKBOX plist."
  (let* ((rest (plist-get checkbox :rest))
         (id-span (valsi-parse--id-span rest))
         (id (car id-span))
         (tags (if (and id (> (length rest) 0) (not (eq (aref rest 0) ?\[)))
                   (valsi-parse-tags rest (cdr id-span) t)
                 (valsi-parse-tags rest))))
    (valsi-node--make
     'task beg end 'exact 'valsi-plan-r1
     (list :state (plist-get checkbox :state)
           :char (plist-get checkbox :char)
           :id id
           :sort-key (valsi-parse-sort-key id)
           :indent (plist-get checkbox :indent)
           :tags tags
           :deps (valsi-parse-deps rest)
           :pathrefs (valsi-parse-pathrefs rest)
           :desc rest
           :line line-n)
     nil)))

(defun valsi-plan--task-node (line checkbox)
  "Build the task node (R1) for LINE from its parsed CHECKBOX plist."
  (valsi-plan--task-node-bounds
   (valsi-line-n line) (valsi-line-beg line) (valsi-line-end line) checkbox))

(defun valsi-plan--push-task (task task-stack current-group)
  "Attach TASK to its parent in TASK-STACK (else CURRENT-GROUP).
The parent is found by id-prefix, else by indent.  Return the new stack:
TASK on top of the ancestors that remain open (siblings and deeper tasks
are dropped)."
  (let ((parent nil)
        (kept nil)
        (tk (valsi-node-prop task :sort-key))
        (ti (or (valsi-node-prop task :indent) 0)))
    (dolist (cand task-stack)
      (let* ((ck (valsi-node-prop cand :sort-key))
             (anc (if (and ck tk)
                      (valsi-plan--prefix-p ck tk)
                    (< (or (valsi-node-prop cand :indent) 0) ti))))
        (when anc
          (unless parent (setq parent cand))
          (push cand kept))))
    (valsi-node-add-child (or parent current-group) task)
    (cons task (nreverse kept))))

(defun valsi-plan--attach-line-bounds
    (beg end text lead current-task current-group has-req)
  "Attach the trace, meta, or step node spanning BEG..END (TEXT, LEAD), if any.
HAS-REQ is non-nil when TEXT contains `_Requirements:'.  Requirements traces
\(R6a) and plain bullets (R7) go under CURRENT-TASK; meta labels (R9) go under
CURRENT-TASK, or CURRENT-GROUP when no task is open.  Return the node added, or
nil when TEXT is none of these."
  (cond
   ((and has-req
         (let ((reqs (valsi-parse-requirements text)))
           (when reqs
             (when current-task
               (let ((node (valsi-node--make
                            'trace beg end 'exact 'valsi-plan-r6a
                            (list :reqs reqs) nil)))
                 (valsi-node-put current-task :traces
                                 (append (valsi-node-prop current-task :traces) reqs))
                 (valsi-node-add-child current-task node)
                 node))))))
   ((and (eq lead ?*)
         (let ((label (valsi-parse-meta-label text)))
           (when label
             (let ((node (valsi-node--make
                          'meta beg end 'exact 'valsi-plan-r9
                          (list :label label :text text) nil)))
               (valsi-node-add-child (or current-task current-group) node)
               node)))))
   ((and current-task (eq lead ?-)
         (string-match valsi-parse-bullet-re text))
    (let ((node (valsi-node--make
                 'step beg end 'exact 'valsi-plan-r7
                 (list :text (match-string 2 text)) nil)))
      (valsi-node-add-child current-task node)
      node))))

(defun valsi-plan--attach-line-node (line text lead current-task current-group)
  "Attach the trace, meta, or step node for LINE (with TEXT and LEAD), if any.
Requirements traces (R6a) and plain bullets (R7) go under CURRENT-TASK;
meta labels (R9) go under CURRENT-TASK, or CURRENT-GROUP when no task is
open.  Return the node added, or nil when LINE is none of these."
  (valsi-plan--attach-line-bounds
   (valsi-line-beg line) (valsi-line-end line) text lead
   current-task current-group (and (string-search "_Requirements:" text) t)))

(defun valsi-plan--ancestor-p (candidate task)
  "Return non-nil if CANDIDATE could be an ancestor of TASK.
By id sort-key prefix when both have keys, else by indent."
  (let ((ck (valsi-node-prop candidate :sort-key))
        (tk (valsi-node-prop task :sort-key))
        (ci (valsi-node-prop candidate :indent))
        (ti (valsi-node-prop task :indent)))
    (if (and ck tk)
        (valsi-plan--prefix-p ck tk)
      (< (or ci 0) (or ti 0)))))

(defun valsi-plan--find-parent (task stack)
  "Return the parent node for TASK given the current task STACK."
  (catch 'found
    (dolist (cand stack)
      (when (valsi-plan--ancestor-p cand task)
        (throw 'found cand)))
    nil))

(defun valsi-plan--prefix-p (short long)
  "Return non-nil if list SHORT is a strict prefix of list LONG."
  (while (and short long (= (car short) (car long)))
    (setq short (cdr short) long (cdr long)))
  (and (null short) (consp long)))

;;;; Effective state (interior tasks derive from children)

(defun valsi-plan--state-index (root)
  "Return effective states and leaf counts for every node below ROOT.
Each value has :state, :done, :total and :active fields.  Cancelled leaves
are excluded from the counts.  Visit children before
parents so each subtree contributes once, without recursive recomputation."
  (let ((index (make-hash-table :test #'eq))
        (pending (list root))
        order)
    (while pending
      (let ((node (pop pending)))
        (push node order)
        (dolist (child (valsi-node-children node)) (push child pending))))
    (dolist (node order)
      (let ((done 0) (total 0) (active 0) state)
        (dolist (child (valsi-node-children node))
          (let ((stats (gethash child index)))
            (cl-incf done (plist-get stats :done))
            (cl-incf total (plist-get stats :total))
            (cl-incf active (plist-get stats :active))))
        (if (and (eq (valsi-node-type node) 'task) (zerop total))
            ;; A cancelled leaf leaves the denominator rather than
            ;; counting as unfinished work.
            (setq state (valsi-node-prop node :state)
                  total (if (eq state 'cancelled) 0 1)
                  done (if (eq state 'done) 1 0)
                  active (if (eq state 'in-progress) 1 0))
          (setq state (cond ((zerop total) nil)
                            ((= done total) 'done)
                            ((> (+ done active) 0) 'in-progress)
                            (t 'open))))
        (puthash node (list :state state :done done :total total :active active)
                 index)))
    index))

(defun valsi-plan-effective-state (task)
  "Return the effective state of TASK (done iff all child tasks done)."
  (plist-get (gethash task (valsi-plan--state-index task)) :state))

;;;; Dialect detection

(defun valsi-plan--detect-dialect (root)
  "Score dialect profiles for ROOT; return the winning profile symbol.
A plan with no dialect evidence at all is `plain' (no ids are minted)."
  (let ((speckit 0) (kiro 0) (superpowers 0) (gsd 0))
    (dolist (task (valsi-node-of-type root 'task))
      (let ((id (valsi-node-prop task :id)))
        (cond ((and id (string-prefix-p "T" id)) (cl-incf speckit))
              ((and id (string-match-p "\\`[0-9]" id)) (cl-incf kiro)))
        (when (valsi-node-prop task :traces) (cl-incf kiro))))
    (dolist (g (valsi-node-of-type root 'group))
      (let ((title (valsi-node-prop g :title)))
        (when (and title (string-match-p "\\`Task [0-9]" title))
          (cl-incf superpowers))))
    (when (save-excursion (goto-char (point-min))
                          (re-search-forward "^<tasks>" nil t))
      (setq gsd 10))
    (let ((scores (list (cons 'speckit speckit) (cons 'kiro kiro)
                        (cons 'superpowers superpowers) (cons 'gsd gsd))))
      (if (cl-every (lambda (s) (zerop (cdr s))) scores)
          'plain
        (car (cl-reduce (lambda (a b) (if (>= (cdr a) (cdr b)) a b)) scores))))))

(defun valsi-plan-detect-dialect ()
  "Report the detected dialect profile for this plan buffer."
  (interactive)
  (let ((dialect (valsi-node-prop (valsi-tree) :dialect)))
    (message "Valsi plan dialect: %s" dialect)
    dialect))

;;;; Capability advertisement (degradation ladder)

(defun valsi-plan-capabilities (root)
  "Advertise supported actions for ROOT per the degradation ladder."
  (let ((tasks (valsi-node-of-type root 'task))
        (caps '(outline narrow)))
    (when tasks
      (let (has-id has-ref has-trace has-pathref has-verify)
        (dolist (tk tasks)
          (when (and (not has-id) (valsi-node-prop tk :id))
            (setq has-id t))
          (when (and (not has-trace) (valsi-node-prop tk :traces))
            (setq has-trace t has-ref t))
          (when (and (not has-pathref) (valsi-node-prop tk :pathrefs))
            (setq has-pathref t has-ref t))
          (when (and (not has-ref) (valsi-node-prop tk :deps))
            (setq has-ref t))
          (unless has-verify
            (dolist (child (valsi-node-children tk))
              (when (and (eq (valsi-node-type child) 'meta)
                         (eq (valsi-node-prop child :label) 'verify))
                (setq has-verify t)))))
        (setq caps (append caps '(toggle progress next prev occur-state
                                  insert split complete-children
                                  move-up move-down promote-step demote)))
        (when has-id
          (setq caps (append caps '(goto info add-dep)))
          (when (eq (valsi-node-prop root :dialect) 'speckit)
            (setq caps (append caps '(renumber)))))
        (when has-ref
          (setq caps (append caps '(follow follow-trace next-actionable))))
        (when has-trace
          (setq caps (append caps '(coverage))))
        (when has-pathref
          (setq caps (append caps '(stale-check))))
        ;; rung 6: agent bridge
        (setq caps (append caps '(dispatch dispatch-next review)))
        (when has-verify
          (setq caps (append caps '(verify))))
        (setq caps (append caps '(lint flymake dashboard)))))
    (delete-dups caps)))

;;;; Font-lock

(defun valsi-plan--match-requirements (limit)
  "Font-lock matcher for a `_Requirements: ..._' trace before LIMIT.
Uses `valsi-parse-req-re', so the highlight ends at the same closing
underscore the parser uses and ids containing underscores (FR_2) are
covered whole.  The character the regexp consumes after that underscore
is excluded from the match."
  (when (re-search-forward valsi-parse-req-re limit t)
    (let ((end (1+ (match-end 1))))
      (set-match-data (list (match-beginning 0) end))
      (goto-char end)
      t)))

(defvar valsi-plan-font-lock-keywords
  `((,(concat "^[ \t]*-[ \t]+\\(\\[[xX]\\]\\)[ \t]*\\(.*\\)$")
     (1 'valsi-done-box-face) (2 'valsi-done-face))
    (,(concat "^[ \t]*-[ \t]+\\(\\[[-~/]\\]\\)")
     (1 'valsi-in-progress-face))
    (,(concat "^[ \t]*-[ \t]+\\(\\[ \\]\\)")
     (1 'valsi-open-face))
    (,(concat "^[ \t]*-[ \t]+\\(\\[[^]xX ~/-]\\]\\)")
     (1 'valsi-unknown-face))
    ("^[ \t]*-[ \t]+\\[.\\][ \t]+\\(?:\\[[^]]*\\][ \t]*\\)*\\(T[0-9.]+\\|[0-9]+\\(?:\\.[0-9]+\\)*\\)\\.?\\_>"
     (1 'valsi-id-face))
    ("\\[\\(US[0-9]+\\)\\]" (1 'valsi-story-face))
    ("\\(\\[P\\]\\)" (1 'valsi-tag-face))
    ("(depends on[^)]*)" . 'valsi-dep-face)
    (valsi-plan--match-requirements . 'valsi-trace-face)
    ("`[^`\n]*/[^`\n]*`" . 'valsi-trace-face)
    ("^[ \t]*\\*\\*\\(?:Files\\|Verify\\|Goal\\|Purpose\\|Checkpoint\\|Spec\\|Independent Test\\):?\\*\\*:?"
     . 'valsi-meta-face))
  "Font-lock keywords for plan/tasks buffers.")

;;;; Navigation & query (rung 2+)

(defconst valsi-plan--task-line-re "^[ \t]*-[ \t]+\\[.\\][ \t]")

(defun valsi-plan-next-task (&optional open-only)
  "Move to the next task line.  With prefix OPEN-ONLY, only open tasks."
  (interactive "P")
  (let ((re (if open-only "^[ \t]*-[ \t]+\\[ \\][ \t]" valsi-plan--task-line-re)))
    (end-of-line)
    (if (re-search-forward re nil t)
        (beginning-of-line)
      (message "No further tasks")
      (forward-line 0))))

(defun valsi-plan-previous-task (&optional open-only)
  "Move to the previous task line.  With prefix OPEN-ONLY, only open tasks."
  (interactive "P")
  (let ((re (if open-only "^[ \t]*-[ \t]+\\[ \\][ \t]" valsi-plan--task-line-re)))
    (beginning-of-line)
    (unless (re-search-backward re nil t)
      (message "No previous tasks"))))

(defun valsi-plan--task-alist (root)
  "Return an alist of (LABEL . POS) for every task in ROOT."
  (mapcar (lambda (tk)
            (cons (format "%s %s"
                          (or (valsi-node-prop tk :id) "-")
                          (truncate-string-to-width
                           (valsi-node-prop tk :desc "") 60))
                  (valsi-node-beg tk)))
          (valsi-node-of-type root 'task)))

(defun valsi-plan-goto-id ()
  "Jump to a task chosen by id/description (completing-read)."
  (interactive)
  (let* ((alist (valsi-plan--task-alist (valsi-tree)))
         (choice (completing-read "Task: " alist nil t)))
    (when-let* ((pos (cdr (assoc choice alist))))
      (goto-char pos)
      (beginning-of-line))))

(defun valsi-plan-info-at-point ()
  "Echo a summary of the task at point: state, deps, traces, files."
  (interactive)
  (let* ((root (valsi-tree))
         (task (valsi-node-at-line root (point) 'task)))
    (if (not task)
        (message "No task at point")
      (message
       "%s [%s] deps:%s traces:%s files:%s steps:%d"
       (or (valsi-node-prop task :id) "?")
       (valsi-plan-effective-state task)
       (or (valsi-node-prop task :deps) "-")
       (or (valsi-node-prop task :traces) "-")
       (length (valsi-node-prop task :pathrefs))
       (length (valsi-node-of-type task 'step))))))

(defun valsi-plan--leaf-stats (root)
  "Return (DONE TOTAL INPROG) over ROOT's leaf tasks."
  (let ((stats (gethash root (valsi-plan--state-index root))))
    (list (plist-get stats :done) (plist-get stats :total)
          (plist-get stats :active))))

(defun valsi-plan-progress ()
  "Report done/total task counts for the buffer."
  (interactive)
  (pcase-let ((`(,done ,total ,prog) (valsi-plan--leaf-stats (valsi-tree))))
    (message "Valsi plan: %d/%d done, %d in-progress (%d%%)"
             done total prog
             (if (zerop total) 0
               (round (* 100.0 (/ (float done) total)))))))

(defun valsi-plan-occur-state ()
  "Occur over tasks filtered by a chosen state."
  (interactive)
  (let* ((state (completing-read "State: "
                                 '("open" "in-progress" "done" "unknown")
                                 nil t))
         (char (pcase state
                 ("open" " ") ("done" "[xX]")
                 ("in-progress" "[-~/]")
                 ;; Every char `valsi-parse-state-char' does not recognize.
                 (_ "[^xX ~/cC-]"))))
    (occur (format "^[ \t]*-[ \t]+\\[%s\\][ \t]" char))))

(defun valsi-plan-next-actionable ()
  "Jump to the first open leaf task whose dependencies are all satisfied."
  (interactive)
  (let* ((root (valsi-tree))
         (tasks (valsi-node-of-type root 'task))
         (states (valsi-plan--state-index root))
         (done-ids (make-hash-table :test #'equal))
         (target
          (progn
            (dolist (task tasks)
              (when (eq (plist-get (gethash task states) :state) 'done)
                (when-let* ((id (valsi-node-prop task :id)))
                  (puthash id t done-ids))))
            ;; Only leaf work is actionable: an interior task is done
            ;; through its children.  Cancelled children do not count.
            (cl-find-if
             (lambda (tk)
               (and (eq (plist-get (gethash tk states) :state) 'open)
                    (not (cl-some
                          (lambda (c) (and (eq (valsi-node-type c) 'task)
                                           (not (eq (valsi-node-prop c :state)
                                                    'cancelled))))
                          (valsi-node-children tk)))
                    (cl-every (lambda (d) (gethash d done-ids))
                              (valsi-node-prop tk :deps))))
             tasks))))
    (if target
        (progn
          (goto-char (valsi-node-beg target))
          (beginning-of-line)
          (message "Next actionable: %s" (or (valsi-node-prop target :id)
                                             (valsi-node-prop target :desc)))
          target)
      (message "No actionable open task")
      nil)))

;;;; State editing (rung 2+)

(defun valsi-plan-toggle (&optional _arg)
  "Cycle the task at point: open -> in-progress -> done -> open.
Only this line's checkbox changes, even on an interior task; use
`valsi-plan-complete-with-children' to mark a whole subtree done."
  (interactive "P")
  (save-excursion
    (beginning-of-line)
    (if (not (looking-at valsi-parse-checkbox-re))
        (message "No task on this line")
      (let* ((char (match-string 2))
             (state (valsi-parse-state-char char))
             (next (pcase state
                     ('open "-") ('in-progress "x") ('done " ") (_ "x"))))
        (replace-match next t t nil 2)
        (message "Task -> %s" (valsi-parse-state-char next))))))

(defun valsi-plan-block ()
  "Mark the task at point blocked, recording a reason as a child bullet."
  (interactive)
  (let ((task (valsi-plan--task-at-line
               (valsi-node-of-type (valsi-plan--buffer-tree) 'task)))
        reason)
    (unless task
      (user-error "No task on this line"))
    (setq reason (read-string "Blocked reason: "))
    (save-excursion
      (end-of-line)
      (let ((indent (save-excursion (beginning-of-line)
                                    (skip-chars-forward " \t")
                                    (current-column))))
        (insert (format "\n%s  - Blocked: %s (%s)"
                        (make-string indent ?\s) reason
                        (format-time-string "%Y-%m-%d")))))))

;;;; Structure editing (rung 3-4): insert / renumber / add-dep

(defun valsi-plan--buffer-tree ()
  "Parse the current buffer fresh (mutation commands re-derive, never cache)."
  (valsi-plan-parse (buffer-string)))

(defun valsi-plan--max-tnum (root)
  "Return the highest N among speckit-style Tnnn ids in ROOT (0 if none)."
  (let ((max 0))
    (dolist (tk (valsi-node-of-type root 'task))
      (let ((id (valsi-node-prop tk :id)))
        (when (and id (string-match "\\`T\\([0-9]+\\)\\'" id))
          (setq max (max max (string-to-number (match-string 1 id)))))))
    max))

(defun valsi-plan--max-int-id (root)
  "Return the highest top-level integer among kiro-style ids in ROOT (0 if none)."
  (let ((max 0))
    (dolist (tk (valsi-node-of-type root 'task))
      (let ((id (valsi-node-prop tk :id)))
        (when (and id (string-match "\\`\\([0-9]+\\)\\'" id))
          (setq max (max max (string-to-number (match-string 1 id)))))))
    max))

(defun valsi-plan--subtree-line-end (root)
  "Return the end of the last line of the ROOT task subtree at point.
Off a task line, return the end of the current line."
  (let ((task (valsi-plan--task-at-line (valsi-node-of-type root 'task))))
    (if (not task)
        (line-end-position)
      (save-excursion
        (goto-char (cdr (valsi-plan--task-region task)))
        (when (and (bolp) (> (point) (point-min)))
          (backward-char))
        (point)))))

(defun valsi-plan-insert-task (desc)
  "Insert a new open task after point, numbered in the buffer's dialect.
On a task line the new task follows that task's whole subtree.
DESC is the task description.  Speckit buffers get the next Tnnn id, kiro
buffers the next integer id; other dialects get no id."
  (interactive "sTask description: ")
  (let* ((root (valsi-plan--buffer-tree))
         (indent (save-excursion
                   (beginning-of-line)
                   (buffer-substring-no-properties
                    (point) (progn (skip-chars-forward " \t") (point)))))
         (id (valsi-plan--dialect-next-id root)))
    (goto-char (valsi-plan--subtree-line-end root))
    (insert (format "\n%s- [ ] %s%s" indent (if id (concat id " ") "") desc))
    (message "Inserted %s" (or id "task"))))

(defun valsi-plan--reaches-p (from target tasks &optional seen)
  "Return non-nil if task id FROM transitively depends on id TARGET.
TASKS is the task-node list; SEEN guards against existing cycles."
  (let ((nodes (make-hash-table :test #'equal))
        (visited (make-hash-table :test #'equal))
        (pending (list from))
        found)
    (dolist (task tasks)
      (let ((id (valsi-node-prop task :id)))
        (unless (gethash id nodes) (puthash id task nodes))))
    (dolist (id seen) (puthash id t visited))
    (while (and pending (not found))
      (let ((id (pop pending)))
        (unless (gethash id visited)
          (puthash id t visited)
          (when-let* ((node (gethash id nodes)))
            (dolist (dep (valsi-node-prop node :deps))
              (if (equal dep target)
                  (setq found t)
                (push dep pending)))))))
    found))

(defun valsi-plan--cyclic-ids (tasks)
  "Return a hash table of task ids belonging to dependency cycles in TASKS.
Two iterative graph walks find strongly connected components in linear time.
Like dependency lookup, duplicate ids use their first task's dependencies."
  (let ((nodes (make-hash-table :test #'equal))
        (reverse-edges (make-hash-table :test #'equal))
        (visited (make-hash-table :test #'equal))
        (cycles (make-hash-table :test #'equal))
        order)
    (dolist (task tasks)
      (when-let* ((id (valsi-node-prop task :id)))
        (unless (gethash id nodes) (puthash id task nodes))))
    (maphash
     (lambda (id task)
       (dolist (dep (valsi-node-prop task :deps))
         (when (gethash dep nodes)
           (push id (gethash dep reverse-edges)))))
     nodes)
    (maphash
     (lambda (id _task)
       (let ((stack (list (cons id nil))))
         (while stack
           (pcase-let ((`(,current . ,finished) (pop stack)))
             (cond
              (finished (push current order))
              ((not (gethash current visited))
               (puthash current t visited)
               (push (cons current t) stack)
               (dolist (dep (valsi-node-prop (gethash current nodes) :deps))
                 (when (and (gethash dep nodes) (not (gethash dep visited)))
                   (push (cons dep nil) stack)))))))))
     nodes)
    (clrhash visited)
    (dolist (id order)
      (unless (gethash id visited)
        (let ((stack (list id)) component)
          (puthash id t visited)
          (while stack
            (let ((current (pop stack)))
              (push current component)
              (dolist (dep (gethash current reverse-edges))
                (unless (gethash dep visited)
                  (puthash dep t visited)
                  (push dep stack)))))
          (when (or (cdr component)
                    (member id (valsi-node-prop (gethash id nodes) :deps)))
            (dolist (member component) (puthash member t cycles))))))
    cycles))

(defun valsi-plan--task-at-line (tasks)
  "Return the task node in TASKS on the current buffer line, or nil."
  (let ((ln (line-number-at-pos)))          ; 1-based
    (cl-find-if (lambda (tk) (= (1+ (or (valsi-node-prop tk :line) -1)) ln))
                tasks)))

(defun valsi-plan-add-dep ()
  "Add a dependency to the task at point, refusing to create a cycle."
  (interactive)
  (let* ((root (valsi-plan--buffer-tree))
         (tasks (valsi-node-of-type root 'task))
         (ids (delq nil (mapcar (lambda (tk) (valsi-node-prop tk :id)) tasks)))
         (cur (valsi-plan--task-at-line tasks)))
    (unless cur (user-error "No task on this line"))
    (let* ((cur-id (valsi-node-prop cur :id))
           (dep (completing-read "Depends on: " (remove cur-id ids) nil t)))
      (when (equal dep cur-id) (user-error "A task cannot depend on itself"))
      (when (and cur-id (valsi-plan--reaches-p dep cur-id tasks))
        (user-error "Refusing: %s already depends on %s (cycle)" dep cur-id))
      (if (member dep (valsi-node-prop cur :deps))
          (message "%s already depends on %s" (or cur-id "task") dep)
        (valsi-plan--insert-dep-on-line dep)
        (message "%s now depends on %s" (or cur-id "task") dep)))))

(defun valsi-plan--insert-dep-on-line (dep)
  "Add DEP to the task line at point, merging into an existing deps group."
  (save-excursion
    (beginning-of-line)
    (let ((eol (line-end-position)))
      (if (re-search-forward valsi-parse-dep-re eol t)
          (if (string-match-p "\\`[ \t]*\\'" (match-string 1))
              (replace-match dep t t nil 1)       ; fill an empty group
            (goto-char (1- (match-end 0)))        ; just before the closing paren
            (skip-chars-backward " \t")
            (insert ", " dep))
        (goto-char eol)
        (insert (format " (depends on %s)" dep))))))

(defun valsi-plan-renumber ()
  "Normalize speckit Tnnn ids to sequential document order.
Rewrite each task's leading id and its `depends on' references in one
undo group.  Preserve prose and code fences.  A dotted sub-task id
like T002.1 follows its parent and keeps its suffix.
Refuse narrowed buffers, non-speckit dialects, duplicate ids and
sub-task ids without a parent task."
  (interactive)
  (when (buffer-narrowed-p)
    (user-error "Widen the buffer before renumbering the whole plan"))
  (let* ((root (valsi-plan--buffer-tree))
         (dialect (valsi-node-prop root :dialect)))
    (unless (eq dialect 'speckit)
      (user-error "Valsi plan renumber supports the speckit Tnnn dialect only (this is %s)"
                  dialect))
    (let* ((ids (delq nil (mapcar (lambda (tk)
                                    (let ((id (valsi-node-prop tk :id)))
                                      (and id (string-match-p
                                               "\\`T[0-9]+\\(?:\\.[0-9]+\\)*\\'" id)
                                           (cons (valsi-node-prop tk :line) id))))
                                  (valsi-node-of-type root 'task))))
           (ordered (mapcar #'cdr (sort ids (lambda (a b) (< (or (car a) 0)
                                                               (or (car b) 0))))))
           (map (make-hash-table :test 'equal))
           (n 0) (changed 0) (seen nil))
      (dolist (id ordered)
        (when (member id seen)
          (user-error "Duplicate task id %s; make ids unique before renumbering" id))
        (push id seen)
        (unless (string-search "." id)
          (puthash id (format "T%03d" (cl-incf n)) map)))
      (dolist (id ordered)
        (let ((parent (car (split-string id "\\."))))
          (unless (gethash parent map)
            (user-error "Sub-task %s has no parent task %s" id parent))))
      (atomic-change-group
        (save-excursion
          ;; Only task lines are touched (the parse already skips code
          ;; fences), bottom-up so earlier positions stay valid.
          (dolist (tk (sort (valsi-node-of-type root 'task)
                            (lambda (a b) (> (valsi-node-beg a)
                                             (valsi-node-beg b)))))
            (goto-char (+ (point-min) (valsi-node-beg tk)))
            (cl-incf changed (valsi-plan--renumber-line map)))))
      (message "valsi-plan-renumber: %d task(s), %d reference(s) rewritten"
               (length ordered) changed))))

(defun valsi-plan--renumber-line (map)
  "Rewrite the ids of the task line at point through MAP; return the count.
Only the leading id and the `depends on' references change.  MAP holds
top-level ids; a dotted sub-id (T009.1) is rewritten through its Tnnn
prefix, so it follows its parent.  Full dotted tokens are matched, so a
sub-id is never confused with a top-level id of the same prefix."
  (let ((spans nil) (changed 0))
    (when (looking-at valsi-parse-checkbox-re)
      (let ((rest-beg (match-beginning 3))
            (rest (match-string-no-properties 3))
            (eol (line-end-position)))
        (when (string-match valsi-parse-id-re rest)
          (push (cons (+ rest-beg (match-beginning 1))
                      (+ rest-beg (match-end 1)))
                spans))
        (goto-char rest-beg)
        (when (re-search-forward valsi-parse-dep-re eol t)
          (let ((deps-end (match-end 1)))
            (goto-char (match-beginning 1))
            (while (re-search-forward "\\bT[0-9]+\\(?:\\.[0-9]+\\)*" deps-end t)
              (push (cons (match-beginning 0) (match-end 0)) spans))))))
    ;; SPANS is in descending order, so each rewrite leaves the rest valid.
    (dolist (span spans)
      (let* ((old (buffer-substring-no-properties (car span) (cdr span)))
             (dot (string-search "." old))
             (head (gethash (substring old 0 dot) map))
             (new (and head (concat head (if dot (substring old dot) "")))))
        (when (and new (not (string= old new)))
          (goto-char (car span))
          (delete-region (car span) (cdr span))
          (insert new)
          (cl-incf changed))))
    changed))

(defun valsi-plan--dialect-next-id (root)
  "Return the next task id string for ROOT's dialect, or nil if unnumbered."
  (pcase (valsi-node-prop root :dialect)
    ('speckit (format "T%03d" (1+ (valsi-plan--max-tnum root))))
    ('kiro (number-to-string (1+ (valsi-plan--max-int-id root))))
    (_ nil)))

(defun valsi-plan--subtree-end (task)
  "Return the maximum END offset spanned by TASK and all its descendants."
  (let ((mx (or (valsi-node-end task) 0)))
    (valsi-node-walk task (lambda (n _d)
                           (when (valsi-node-end n)
                             (setq mx (max mx (valsi-node-end n))))))
    mx))

(defun valsi-plan--task-region (task)
  "Return (BEG . END) buffer positions covering TASK and its whole subtree."
  (cons (+ (valsi-node-beg task) (point-min))
        (+ (valsi-plan--subtree-end task) (point-min))))

(defun valsi-plan--parent-of (root task)
  "Return the node in ROOT whose direct children include TASK, or nil."
  (let (parent)
    (valsi-node-walk root (lambda (n _d)
                           (when (memq task (valsi-node-children n))
                             (setq parent n))))
    parent))

(defun valsi-plan-complete-with-children ()
  "Complete the task at point and its open or active descendants.
Preserve cancelled tasks, unknown checkboxes, and examples in fenced code."
  (interactive)
  (let* ((root (valsi-plan--buffer-tree))
         (task (valsi-plan--task-at-line (valsi-node-of-type root 'task))))
    (unless task (user-error "No task on this line"))
    (let ((n 0))
      (atomic-change-group
        (save-excursion
          (dolist (child (valsi-node-of-type task 'task))
            (when (memq (valsi-node-prop child :state) '(open in-progress))
              (goto-char (+ (point-min) (valsi-node-beg child)))
              (when (looking-at valsi-parse-checkbox-re)
                (replace-match "x" t t nil 2)
                (cl-incf n))))))
      (message "Completed %d task(s) with children" n))))

(defun valsi-plan-split-task ()
  "Split the task at point in two: text after point becomes a new task below.
The new task follows the original's subtree, so its children stay put."
  (interactive)
  (let* ((root (valsi-plan--buffer-tree))
         (id (valsi-plan--dialect-next-id root))
         (end (copy-marker (valsi-plan--subtree-line-end root))))
    (save-excursion (beginning-of-line)
                    (unless (looking-at valsi-parse-checkbox-re)
                      (user-error "No task on this line")))
    (let ((indent (save-excursion
                    (beginning-of-line)
                    (buffer-substring-no-properties
                     (point) (progn (skip-chars-forward " \t") (point)))))
          (rest (string-trim-left
                 (buffer-substring-no-properties (point) (line-end-position)))))
      (atomic-change-group
        (delete-region (point) (line-end-position))
        (goto-char end)
        (insert (format "\n%s- [ ] %s%s" indent (if id (concat id " ") "") rest)))
      (set-marker end nil)
      (message "Split into %s" (or id "a new task")))))

(defun valsi-plan-promote-step ()
  "Turn the plain step bullet at point into a full task with a new dialect id."
  (interactive)
  (save-excursion
    (beginning-of-line)
    (unless (and (looking-at valsi-parse-bullet-re)
                 (not (looking-at valsi-parse-checkbox-re)))
      (user-error "Not on a plain step bullet")))
  (let ((id (valsi-plan--dialect-next-id (valsi-plan--buffer-tree))))
    (save-excursion
      (beginning-of-line)
      (re-search-forward valsi-parse-bullet-re (line-end-position))
      (let ((indent (match-string-no-properties 1))
            (body (match-string-no-properties 2)))
        (replace-match (format "%s- [ ] %s%s" indent (if id (concat id " ") "") body)
                       t t)))
    (message "Promoted step -> %s" (or id "task"))))

(defconst valsi-plan--leading-id-re
  "\\`\\(\\(?:\\[[^]]*\\][ \t]*\\)*\\)\\(?:T[0-9]+\\(?:\\.[0-9]+\\)*\\|[0-9]+\\(?:\\.[0-9]+\\)*\\)[.)]?[ \t]+"
  "A leading task-id token, for stripping.
Group 1 holds the tags preceding the id, which are kept.")

(defun valsi-plan-demote-task ()
  "Turn the task at point into a plain step bullet (drop the checkbox and id)."
  (interactive)
  (save-excursion
    (beginning-of-line)
    (unless (looking-at valsi-parse-checkbox-re)
      (user-error "No task on this line"))
    (let* ((indent (match-string-no-properties 1))
           (rest (match-string-no-properties 3))
           (lbeg (line-beginning-position))
           (lend (line-end-position))
           ;; string-match below clobbers the buffer match data, so we edit by
           ;; region rather than `replace-match'.
           (rest (if (string-match valsi-plan--leading-id-re rest)
                     (concat (match-string 1 rest)
                             (substring rest (match-end 0)))
                   rest)))
      (delete-region lbeg lend)
      (goto-char lbeg)
      (insert (format "%s- %s" indent rest))))
  (message "Demoted task -> step"))

(defun valsi-plan--check-swap (earlier later)
  "Refuse a swap if a task in LATER depends on one in EARLIER.
Both arguments are roots of task subtrees in document order."
  (let ((ids (make-hash-table :test #'equal)))
    (dolist (task (valsi-node-of-type earlier 'task))
      (when-let* ((id (valsi-node-prop task :id)))
        (puthash id t ids)))
    (dolist (task (valsi-node-of-type later 'task))
      (dolist (dep (valsi-node-prop task :deps))
        (when (gethash dep ids)
          (user-error "Refusing: %s depends on %s (must stay below it)"
                      (or (valsi-node-prop task :id) (valsi-node-prop task :desc))
                      dep))))))

(defun valsi-plan--move-regions (dir)
  "Return (TASK TASK-REGION SIBLING-REGION) for a move in direction DIR.
Check the dependency order of both subtrees before any edits."
  (let* ((root (valsi-plan--buffer-tree))
         (tasks (valsi-node-of-type root 'task))
         (task (valsi-plan--task-at-line tasks)))
    (unless task (user-error "No task on this line"))
    (let* ((parent (or (valsi-plan--parent-of root task) root))
           (siblings (cl-remove-if-not
                      (lambda (c) (eq (valsi-node-type c) 'task))
                      (valsi-node-children parent)))
           (idx (cl-position task siblings))
           (sib (and idx (if (eq dir 'up)
                             (and (> idx 0) (nth (1- idx) siblings))
                           (nth (1+ idx) siblings)))))
      (unless sib (user-error "No sibling task to move %s" dir))
      (if (eq dir 'up)
          (valsi-plan--check-swap sib task)
        (valsi-plan--check-swap task sib))
      (list task (valsi-plan--task-region task) (valsi-plan--task-region sib)))))

(defun valsi-plan--move (dir)
  "Move the task subtree at point past its DIR sibling (`up' or `down').
Both subtrees must fit within the current restriction."
  (pcase-let ((`(,task ,tr ,sr)
               (save-restriction
                 (widen)
                 (valsi-plan--move-regions dir))))
    (unless (and (<= (point-min) (car tr) (cdr tr) (point-max))
                 (<= (point-min) (car sr) (cdr sr) (point-max)))
      (user-error "Widen the buffer to include both task subtrees"))
    (let ((task-text (buffer-substring (car tr) (cdr tr))))
      (atomic-change-group
        (if (eq dir 'up)
            (progn
              ;; Carry the preceding newline when moving a last line
              ;; without its own terminator.
              (if (string-suffix-p "\n" task-text)
                  (delete-region (car tr) (cdr tr))
                (delete-region (1- (car tr)) (cdr tr))
                (setq task-text (concat task-text "\n")))
              (goto-char (car sr))
              (save-excursion (insert task-text)))
          ;; Keep point at the new start as deletion shifts it backwards.
          (goto-char (cdr sr))
          (unless (eq (char-before) ?\n)
            (insert "\n")
            (setq task-text (string-remove-suffix "\n" task-text)))
          (save-excursion (insert task-text))
          (delete-region (car tr) (cdr tr)))))
    (message "Moved %s %s" (or (valsi-node-prop task :id) "task") dir)))

(defun valsi-plan-move-task-up ()
  "Move the task at point above its previous sibling (dep-order guarded)."
  (interactive)
  (valsi-plan--move 'up))

(defun valsi-plan-move-task-down ()
  "Move the task at point below its next sibling (dep-order guarded)."
  (interactive)
  (valsi-plan--move 'down))

;;;; Lint (rung 3+)

(defun valsi-plan--lint-collect (root)
  "Return structural lint findings for parse tree ROOT.
Each finding is (NODE . MESSAGE); NODE is the offending task node (or nil for a
document-global finding).  Pure over the tree (no buffer, no filesystem):
duplicate ids, dangling deps, unknown state chars, dependency cycles, and
interior-state contradictions.  `valsi-plan-lint' and the flymake backend both
build on this; the buffer/filesystem checks are layered on top there."
  (let* ((tasks (valsi-node-of-type root 'task))
         (ids (delq nil (mapcar (lambda (tk) (valsi-node-prop tk :id)) tasks)))
         (seen (make-hash-table :test #'equal))
         (cyclic (valsi-plan--cyclic-ids tasks))
         (states (valsi-plan--state-index root))
         (found nil))
    ;; duplicate ids (document-global)
    (dolist (id ids)
      (puthash id (1+ (gethash id seen 0)) seen))
    (maphash (lambda (id n)
               (when (> n 1)
                 (push (cons nil (format "duplicate id %s (%d)" id n)) found)))
             seen)
    (dolist (tk tasks)
      (let ((id (or (valsi-node-prop tk :id) "?")))
        ;; dangling deps
        (dolist (d (valsi-node-prop tk :deps))
          (unless (gethash d seen)
            (push (cons tk (format "%s: dangling dep %s" id d)) found)))
        ;; unknown state char
        (when (eq (valsi-node-prop tk :state) 'unknown)
          (push (cons tk (format "%s: unknown state char %S" id
                                 (valsi-node-prop tk :char)))
                found))
        ;; dependency cycle: a task that transitively depends on itself
        (let ((self (valsi-node-prop tk :id)))
          (when (and self (gethash self cyclic))
            (push (cons tk (format "%s: dependency cycle" self)) found)))
        ;; interior-state contradiction: marked done but a child is not done
        (when (and (eq (valsi-node-prop tk :state) 'done)
                   (not (eq (plist-get (gethash tk states) :state) 'done)))
          (push (cons tk (format "%s: marked done but has an unfinished child" id))
                found))))
    (nreverse found)))

(defun valsi-plan--lint-issues (root)
  "Return the structural lint messages for ROOT as a list of strings."
  (mapcar #'cdr (valsi-plan--lint-collect root)))

(defun valsi-plan--pathref-file (ref)
  "Return the file named by path-ref REF without its :LINE suffix.
Return nil when REF is a URL or a glob rather than a single file."
  (unless (or (string-match-p "\\`[a-zA-Z][a-zA-Z0-9+.-]*://" ref)
              (string-match-p "[*?[]" ref))
    (car (split-string ref ":"))))

(defun valsi-plan--reference-directories (&optional dir)
  "Return search directories for path-refs: project root, then plan directory.
DIR overrides the plan directory, normally derived from the variable
`buffer-file-name'."
  (let* ((dir (file-name-as-directory
               (expand-file-name
                (or dir (and buffer-file-name (file-name-directory buffer-file-name))
                    default-directory))))
         (default-directory dir)
         ;; A supplied directory may belong to a different project from the
         ;; caller's buffer, for example when scanning several project hubs.
         (valsi-project-root (and valsi-project-root
                                  (string-prefix-p valsi-project-root dir)
                                  valsi-project-root)))
    (delete-dups (delq nil (list (valsi-project-current-root) dir)))))

(defun valsi-plan--resolve-pathref (ref directories)
  "Return the first existing file for REF in DIRECTORIES, or nil.
Skip URLs and globs, and strip any line suffix before resolving."
  (when-let* ((file (valsi-plan--pathref-file ref)))
    (cl-some (lambda (dir)
               (let ((path (expand-file-name file dir)))
                 (and (file-exists-p path) path)))
             directories)))

(defun valsi-plan--missing-file-findings (root &optional dir)
  "Return (NODE . MESSAGE) findings for done tasks whose manifest files are gone.
ROOT is the plan tree.  Search the project root before the plan directory;
DIR overrides the latter.  Check each distinct file only once per run."
  (let ((directories (valsi-plan--reference-directories dir))
        (resolved (make-hash-table :test #'equal))
        (states (valsi-plan--state-index root))
        (found nil))
    (dolist (tk (valsi-node-of-type root 'task))
      (when (eq (plist-get (gethash tk states) :state) 'done)
        (dolist (pr (valsi-node-prop tk :pathrefs))
          (let ((file (valsi-plan--pathref-file pr)))
            (unless (or (null file)
                        (let ((cached (gethash file resolved 'unknown)))
                          (if (eq cached 'unknown)
                              (puthash file (valsi-plan--resolve-pathref file directories)
                                       resolved)
                            cached)))
              (push (cons tk (format "%s: done but manifest file missing: %s"
                                     (or (valsi-node-prop tk :id) "?") file))
                    found))))))
    (nreverse found)))

(defun valsi-plan-lint ()
  "Report plan health issues.
Checks dangling deps, duplicate ids, cycles, interior-state contradictions,
missing manifest files, placeholders, and unknown state chars."
  (interactive)
  (let* ((root (valsi-tree))
         (tasks (valsi-node-of-type root 'task))
         (placeholders nil))
    (save-excursion
      (goto-char (point-min))
      (while (re-search-forward "TXXX\\|NEEDS CLARIFICATION\\|\\[FEATURE NAME\\]" nil t)
        (push (format "placeholder %S at line %d"
                      (match-string 0) (line-number-at-pos)) placeholders)))
    (let ((issues (append (valsi-plan--lint-issues root)
                          (mapcar #'cdr (valsi-plan--missing-file-findings root))
                          (nreverse placeholders))))
      (if (null issues)
          (message "Valsi lint: clean (%d tasks)" (length tasks))
        (valsi-view-with-result-buffer "*valsi-plan-lint*"
          (erase-buffer)
          (insert (format "Valsi plan lint: %d issue(s)\n\n" (length issues)))
          (dolist (i issues) (insert "  - " i "\n"))
          (goto-char (point-min))
          (special-mode)
          (switch-to-buffer (current-buffer)))
        (message "Valsi lint: %d issue(s)" (length issues))))))

;;;; Flymake backend (rung 3-4): live diagnostics from the lint collector

(defun valsi-plan-flymake (report-fn &rest _)
  "Report plan lint diagnostics through Flymake REPORT-FN.
Registered by `valsi-plan-flymake-setup'; parses the current buffer fresh.
Remote buffers get structural checks only; use explicit lint for file checks."
  (let* ((root (valsi-plan--buffer-tree))
         (diags nil))
    (dolist (pair (append (valsi-plan--lint-collect root)
                          (unless (file-remote-p (or buffer-file-name default-directory))
                            (valsi-plan--missing-file-findings root))))
      (let* ((node (car pair)) (msg (cdr pair))
             (beg (if node (+ (valsi-node-beg node) (point-min)) (point-min)))
             (beg (min beg (point-max)))
             (end (save-excursion (goto-char beg)
                                  (min (point-max) (line-end-position)))))
        (push (flymake-make-diagnostic (current-buffer) beg (max end (1+ beg))
                                       :warning msg)
              diags)))
    (funcall report-fn diags)))

(defun valsi-plan-flymake-setup ()
  "Enable the Valsi plan lint flymake backend in the current buffer."
  (interactive)
  (add-hook 'flymake-diagnostic-functions #'valsi-plan-flymake nil t)
  (flymake-mode 1))

;;;; Cross-artifact: trace resolution (rung 5)

(defun valsi-plan--sibling-file (names)
  "Return the first existing sibling among NAMES beside the current file, or nil."
  (when buffer-file-name
    (let ((dir (file-name-directory buffer-file-name)))
      (cl-some (lambda (n) (let ((f (expand-file-name n dir)))
                             (and (file-exists-p f) f)))
               names))))

(defun valsi-plan--requirements-file ()
  "Return the sibling requirements/spec file for the current plan, or nil."
  (valsi-plan--sibling-file '("requirements.md" "spec.md" "requirements.markdown")))

(defun valsi-plan--requirement-anchor-re (id)
  "Return a regexp locating requirement/story ID as a whole token."
  (concat "\\_<" (regexp-quote id) "\\_>"))

(defun valsi-plan--follow-pathref-at-point ()
  "If a backtick path-ref is on this line, visit it.  Return non-nil if handled."
  (let* ((refs (valsi-parse-pathrefs
                (buffer-substring-no-properties (line-beginning-position)
                                                (line-end-position))))
         (ref (cl-find-if #'valsi-plan--pathref-file refs)))
    (when ref
      (let* ((file (valsi-plan--resolve-pathref
                    ref (valsi-plan--reference-directories)))
             (line (and (string-match ":\\([0-9]+\\)\\'" ref)
                        (string-to-number (match-string 1 ref)))))
        (if file
            (progn (find-file-other-window file)
                   (when line (goto-char (point-min))
                         (forward-line (max 0 (1- line)))))
          (message "No such file: %s" (valsi-plan--pathref-file ref)))
        t))))

(defun valsi-plan--follow-anchor (file id kind)
  "Visit FILE and jump to token ID (KIND is a label for messages).  Non-nil."
  (if (not file)
      (message "%s %s (no requirements/spec sibling found)" kind id)
    (find-file-other-window file)
    (goto-char (point-min))
    (if (re-search-forward (valsi-plan--requirement-anchor-re id) nil t)
        (beginning-of-line)
      (message "%s %s not found in %s" kind id (file-name-nondirectory file))))
  t)

(defun valsi-plan--follow-requirement-at-point ()
  "If a `_Requirements: n.m_` trace is on this line, jump to it.  Non-nil if so."
  (let ((reqs (save-excursion
                (beginning-of-line)
                (valsi-parse-requirements
                 (buffer-substring-no-properties (point) (line-end-position))))))
    (when reqs
      (valsi-plan--follow-anchor (valsi-plan--requirements-file)
                                (car reqs) "Requirement"))))

(defun valsi-plan--follow-story-at-point ()
  "If a `[USn]` story tag is on this line, jump to the story.  Non-nil if so."
  (let ((story (save-excursion
                 (beginning-of-line)
                 (when (re-search-forward "\\[\\(US[0-9]+\\)\\]" (line-end-position) t)
                   (match-string-no-properties 1)))))
    (when story
      (valsi-plan--follow-anchor
       (valsi-plan--sibling-file '("spec.md" "requirements.md")) story "Story"))))

(defun valsi-plan-follow-trace ()
  "Resolve the trace reference on the task line at point.
Tries, in order: a backtick path-ref (→ file:line), a `_Requirements: n.m_`
trace (→ the matching item in the sibling requirements.md), and a `[USn]` story
tag (→ the user story in spec.md)."
  (interactive)
  (or (valsi-plan--follow-pathref-at-point)
      (valsi-plan--follow-requirement-at-point)
      (valsi-plan--follow-story-at-point)
      (message "No resolvable trace on this line")))

;; `follow' keeps its original name as the generic entry point.
(defalias 'valsi-plan-follow #'valsi-plan-follow-trace
  "Follow the reference at point (path-ref, requirement, or story).")

;;;; Cross-artifact: coverage (rung 5)

(defun valsi-plan--coverage (root)
  "Return an alist (REQ-ID . (TASK-ID ...)) of requirements ROOT's tasks trace to.
Sorted by requirement sort key."
  (let ((table (make-hash-table :test 'equal)))
    (dolist (tk (valsi-node-of-type root 'task))
      (dolist (req (valsi-node-prop tk :traces))
        (push (or (valsi-node-prop tk :id) "?") (gethash req table nil))))
    (let (out)
      (maphash (lambda (req ids) (push (cons req (nreverse ids)) out)) table)
      (sort out (lambda (a b)
                  (valsi-parse-sort-key< (valsi-parse-sort-key (car a))
                                        (valsi-parse-sort-key (car b))))))))

(defun valsi-plan--defined-requirements (file)
  "Return the requirement ids (n.m) declared in requirements FILE, in order."
  (let (ids)
    (with-temp-buffer
      (insert-file-contents file)
      (goto-char (point-min))
      (while (re-search-forward "^[ \t]*\\([0-9]+\\.[0-9]+\\)[ \t.:)]" nil t)
        (push (match-string-no-properties 1) ids)))
    (delete-dups (nreverse ids))))

(defun valsi-plan-coverage ()
  "Show a requirements↔tasks coverage table; zero-task requirements are flagged."
  (interactive)
  (let* ((root (valsi-tree))
         (covered (valsi-plan--coverage root))
         (req-file (valsi-plan--requirements-file))
         (defined (and req-file (valsi-plan--defined-requirements req-file)))
         ;; union of defined + referenced requirement ids
         (all (cl-remove-duplicates
               (append defined (mapcar #'car covered)) :test #'equal :from-end t))
         (all (sort all (lambda (a b)
                          (valsi-parse-sort-key< (valsi-parse-sort-key a)
                                                (valsi-parse-sort-key b)))))
         (entries
          (mapcar
           (lambda (req)
             (let* ((tasks (cdr (assoc req covered)))
                    (label (if tasks (string-join tasks ", ") "— none —")))
               (list req (vector req
                                 (number-to-string (length tasks))
                                 (if tasks label
                                   (propertize label 'face 'valsi-open-face))))))
           all)))
    (valsi-view-tabulated
     "*Valsi plan coverage*"
     [("Requirement" 16 t) ("#Tasks" 8 t) ("Tasks" 60 nil)]
     entries)))

;;;; Cross-artifact: staleness (rung 5)

(defun valsi-plan--stale-tasks (root plan-file)
  "Return stale (TASK-ID . FILE) pairs from ROOT relative to PLAN-FILE.
A pair is stale when its task's path-ref target is newer than the plan."
  (let ((plan-mtime 'unloaded)
        (directories nil)
        (mtime-cache nil)
        out)
    (dolist (tk (valsi-node-of-type root 'task))
      (when-let* ((pathrefs (valsi-node-prop tk :pathrefs)))
        (when (eq plan-mtime 'unloaded)
          (let ((attrs (file-attributes plan-file)))
            (setq plan-mtime (and attrs (file-attribute-modification-time attrs)))
            (when plan-mtime
              (setq directories
                    (valsi-plan--reference-directories
                     (file-name-directory plan-file))
                    mtime-cache (make-hash-table :test #'equal)))))
        (when plan-mtime
          (dolist (pr pathrefs)
            (let* ((file (valsi-plan--pathref-file pr))
                   (abs (and file (valsi-plan--resolve-pathref file directories))))
              (when abs
                (let ((target-mtime (gethash abs mtime-cache 'missing)))
                  (when (eq target-mtime 'missing)
                    (let ((attrs (file-attributes abs)))
                      (setq target-mtime
                            (and attrs (file-attribute-modification-time attrs))))
                    (puthash abs target-mtime mtime-cache))
                  (when (and target-mtime (time-less-p plan-mtime target-mtime))
                    (push (cons (or (valsi-node-prop tk :id) "?") file) out)))))))))
    (nreverse out)))

(defun valsi-plan-stale-check ()
  "Flag targets newer than this plan using filesystem modification times.
Saving the plan or checking out files changes this signal;
it is not Git history."
  (interactive)
  (unless buffer-file-name
    (user-error "Buffer is not visiting a file"))
  (let ((stale (valsi-plan--stale-tasks (valsi-tree) buffer-file-name)))
    (if (null stale)
        (message "Valsi stale-check: no tasks trailing their targets")
      (valsi-view-with-result-buffer "*valsi-plan-stale*"
        (erase-buffer)
        (insert (format "Valsi stale-check: %d task(s) with newer targets\n\n"
                        (length stale)))
        (dolist (s stale)
          (insert (format "  - %s: %s changed since the plan\n" (car s) (cdr s))))
        (goto-char (point-min))
        (special-mode)
        (switch-to-buffer (current-buffer)))
      (message "Valsi stale-check: %d task(s) trailing their targets"
               (length stale)))))

;;;; Dashboard (rung 2 per file)

(defun valsi-plan--project-files ()
  "Return a list of plan/tasks file paths under the current project."
  (let* ((root (or (and (fboundp 'project-current)
                        (project-current)
                        (project-root (project-current)))
                   default-directory))
         (files nil))
    (dolist (pat '("PLAN.md" "specs/*/tasks.md" ".kiro/specs/*/tasks.md"
                   ".planning/*.md" "tasks.md"))
      (setq files (append files (file-expand-wildcards
                                 (expand-file-name pat root) t))))
    (delete-dups files)))

(defun valsi-plan--file-stats (file)
  "Return (DIALECT DONE TOTAL INPROG) for plan FILE."
  (with-temp-buffer
    (insert-file-contents file)
    (let ((root (valsi-plan-parse (buffer-string))))
      (cons (valsi-node-prop root :dialect)
            (valsi-plan--leaf-stats root)))))

(defun valsi-plan--dashboard-entries ()
  "Compute tabulated-list entries for the plan dashboard."
  (mapcar
   (lambda (file)
     (let* ((s (valsi-plan--file-stats file))
            (dialect (nth 0 s)) (done (nth 1 s))
            (total (nth 2 s)) (prog (nth 3 s))
            (pct (if (zerop total) 0 (round (* 100.0 (/ (float done) total))))))
       (list file
             (vector (file-relative-name file default-directory)
                     (symbol-name dialect)
                     (format "%d/%d" done total)
                     (format "%d%%" pct)
                     (number-to-string prog)))))
   (valsi-plan--project-files)))

(defun valsi-plan-dashboard ()
  "Show a cross-file agenda of every plan/tasks artifact in the project."
  (interactive)
  (valsi-view-tabulated
   "*Valsi plan agenda*"
   [("File" 40 t) ("Dialect" 12 t) ("Done" 8 t) ("%" 6 t) ("WIP" 5 t)]
   (valsi-plan--dashboard-entries)
   #'valsi-plan--dashboard-entries)
  (local-set-key (kbd "RET") #'valsi-plan--dashboard-visit))

(defun valsi-plan--dashboard-visit ()
  "Open the plan file on the current dashboard row."
  (interactive)
  (let ((file (tabulated-list-get-id)))
    (when file (find-file-other-window file))))

;;;; Registration

(defun valsi-plan-match (uri text)
  "Return a match score for a document URI + TEXT as a plan/tasks file."
  (let ((name (or uri ""))
        (score 0))
    (when (or (string-suffix-p "tasks.md" name case-fold-search)
              (string-suffix-p "plan.md" name case-fold-search)
              (string-suffix-p "PLAN.md" name case-fold-search))
      (cl-incf score 3))
    (when (and text (not (string-empty-p text)))
      (when (and (string-search "[" text)
                 (string-search "]" text)
                 (string-search "-" text)
                 (string-match-p "^[ \t]*-[ \t]+\\[.\\][ \t]" text))
        (cl-incf score 2)
        (when (string-match-p "^[ \t]*-[ \t]+\\[.\\][ \t]+\\(T[0-9]\\|[0-9]+\\.\\)" text)
          (cl-incf score 3)))
      (when (and (string-search "_" text)
                 (string-search ":" text)
                 (or (string-search "_Requirements:" text)
                     (and case-fold-search (string-match-p "_Requirements:" text))))
        (cl-incf score 2)))
    score))

(defun valsi-plan-register ()
  "Register the plan/tasks grammar plugin."
  (valsi-registry-register
   (list :id 'plan
         :name "Plan / Tasks"
         :evidence 'emergent
         :match #'valsi-plan-match
         :parse #'valsi-plan-parse
         :font-lock valsi-plan-font-lock-keywords
         :capabilities #'valsi-plan-capabilities
         :commands '((next . valsi-plan-next-task)
                     (prev . valsi-plan-previous-task)
                     (goto . valsi-plan-goto-id)
                     (toggle . valsi-plan-toggle)
                     (info . valsi-plan-info-at-point)
                     (progress . valsi-plan-progress)
                     (occur-state . valsi-plan-occur-state)
                     (next-actionable . valsi-plan-next-actionable)
                     (block . valsi-plan-block)
                     (insert . valsi-plan-insert-task)
                     (split . valsi-plan-split-task)
                     (complete-children . valsi-plan-complete-with-children)
                     (promote-step . valsi-plan-promote-step)
                     (demote . valsi-plan-demote-task)
                     (move-up . valsi-plan-move-task-up)
                     (move-down . valsi-plan-move-task-down)
                     (add-dep . valsi-plan-add-dep)
                     (renumber . valsi-plan-renumber)
                     (lint . valsi-plan-lint)
                     (flymake . valsi-plan-flymake-setup)
                     (follow-trace . valsi-plan-follow-trace)
                     (coverage . valsi-plan-coverage)
                     (stale-check . valsi-plan-stale-check)
                     (dispatch . valsi-plan-dispatch-task)
                     (dispatch-next . valsi-plan-dispatch-next)
                     (verify . valsi-plan-run-verification)
                     (complete-verify . valsi-plan-complete-with-verification)
                     (distill . valsi-plan-distill)
                     (follow . valsi-plan-follow)
                     (dashboard . valsi-plan-dashboard)
                     (detect . valsi-plan-detect-dialect)))))

(provide 'valsi-plan)
;;; valsi-plan.el ends here
