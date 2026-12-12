;;; valsi-plan-review.el --- Node-diff review for agent plan edits -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Samuel Schmidt
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; "Write through the grammar" made concrete: after an agent
;; edits a plan, Valsi shows a *node-level structural diff* -- which tasks were
;; added / removed / modified -- and lets the user accept or reject each change,
;; then applies only the accepted ones.  Never a silent overwrite.
;;
;; The diff is keyed by task id, so it is stable under reordering and robust to
;; the agent rewriting whole regions.  Reject-all restores the file
;; byte-identically (the core invariant).  Accept-all applies every id-bearing
;; task line from the agent's version; it is not a full-file replacement.
;; Removals include the task's own steps, traces and metadata in the review.
;; Headings, prose and unnumbered tasks stay intact.  Additions go at EOF.

;;; Code:

(require 'cl-lib)
(require 'valsi-node)
(require 'valsi-parse)
(require 'valsi-plan)
(require 'valsi-view)

;;;; Line slicing

(defun valsi-plan-review--slice-line (content node)
  "Return NODE's line text sliced from CONTENT (0-based offsets), no trailing NL."
  (string-trim-right
   (substring content (valsi-node-beg node)
              (min (length content) (valsi-node-end node)))
   "\n"))

(defun valsi-plan-review--index (content)
  "Return (IDS . TABLE) for the tasks with ids in CONTENT.
IDS preserves document order.  TABLE maps each id to its parsed task.
Duplicate ids make a review ambiguous even when only one line changes."
  (let ((table (make-hash-table :test #'equal)) ids)
    (dolist (task (valsi-node-of-type (valsi-plan-parse content) 'task))
      (when-let* ((id (valsi-node-prop task :id)))
        (when (gethash id table)
          (user-error "Duplicate task id %s; make ids unique before review" id))
        (push id ids)
        (puthash id task table)))
    (cons (nreverse ids) table)))

(defun valsi-plan-review--details (task)
  "Return the step, trace and metadata nodes belonging directly to TASK.
Nested tasks keep their own details."
  (cl-remove-if-not (lambda (node) (memq (valsi-node-type node) '(step trace meta)))
                    (valsi-node-children task)))

(defun valsi-plan-review--detail-lines (content nodes)
  "Return the lines of NODES as shown in a removal from CONTENT."
  (mapcar (lambda (node) (valsi-plan-review--slice-line content node)) nodes))

;;;; Diff

(defun valsi-plan-diff (old-content new-content)
  "Return the task-level node diff from OLD-CONTENT to NEW-CONTENT.
Each change has :kind (`added', `removed' or `modified'), :id and the
applicable :old and :new lines.  Removals include :details for lines
that would otherwise be reassigned to the preceding task.  Ignore
tasks without ids and refuse ambiguous duplicate ids."
  (pcase-let* ((`(,old-ids . ,old) (valsi-plan-review--index old-content))
               (`(,new-ids . ,new) (valsi-plan-review--index new-content))
               (changes nil))
    (dolist (id old-ids)
      (let* ((task (gethash id old))
             (old-line (valsi-plan-review--slice-line old-content task))
             (other (gethash id new))
             (new-line (and other (valsi-plan-review--slice-line new-content other))))
        (cond
         ((null other)
          (push (list :kind 'removed :id id :old old-line
                      :details (valsi-plan-review--detail-lines
                                old-content (valsi-plan-review--details task)))
                changes))
         ((not (string= old-line new-line))
          (push (list :kind 'modified :id id :old old-line :new new-line)
                changes)))))
    (dolist (id new-ids)
      (unless (gethash id old)
        (push (list :kind 'added :id id
                    :new (valsi-plan-review--slice-line new-content (gethash id new)))
              changes)))
    (nreverse changes)))

;;;; Apply

(defun valsi-plan-apply-changes (old-content changes)
  "Apply accepted edits to OLD-CONTENT and return the resulting plan.
Each entry in CHANGES is keyed by task id.  A removal includes only
the task line and its reviewed :details.
Append additions at the end.  Return OLD-CONTENT unchanged on reject-all."
  (if (null changes)
      old-content
    (let ((tasks (cdr (valsi-plan-review--index old-content)))
          (seen (make-hash-table :test #'equal))
          edits additions)
      (dolist (ch changes)
        (let* ((id (plist-get ch :id))
               (task (gethash id tasks))
               (kind (plist-get ch :kind)))
          (when (gethash id seen)
            (user-error "Multiple changes for task %s" id))
          (puthash id t seen)
          (unless (if (eq kind 'added) (null task)
                    (and task (equal (plist-get ch :old)
                                     (valsi-plan-review--slice-line old-content task))))
            (user-error "Task %s differs from the reviewed plan" id))
          (when (memq kind '(added modified))
            (let* ((line (plist-get ch :new))
                   (box (and (stringp line) (valsi-parse-checkbox line))))
              (unless (and box (not (string-search "\n" line))
                           id (equal id (valsi-parse-id (plist-get box :rest))))
                (user-error "Invalid replacement for task %s" id))))
          (pcase kind
            ('added (push (plist-get ch :new) additions))
            ('modified (push (cons task (plist-get ch :new)) edits))
            ('removed
             (let ((nodes (valsi-plan-review--details task)))
               (unless (equal (plist-get ch :details)
                              (valsi-plan-review--detail-lines old-content nodes))
                 (user-error "Task %s has unreviewed details" id))
               (dolist (node (cons task nodes))
                 (push (cons node nil) edits))))
            (_ (user-error "Unknown review action %s" kind)))))
      ;; Use the parser's original offsets, last line first.  A text search
      ;; could hit an example with the same id inside a fenced code block.
      (with-temp-buffer
        (insert old-content)
        (dolist (edit (sort edits (lambda (a b) (> (valsi-node-beg (car a))
                                                   (valsi-node-beg (car b))))))
          (goto-char (+ (point-min) (valsi-node-beg (car edit))))
          (if (cdr edit)
              (progn (delete-region (point) (line-end-position))
                     (insert (cdr edit)))
            (delete-region (point) (+ (point-min) (valsi-node-end (car edit))))))
        (goto-char (point-max))
        (dolist (line (nreverse additions))
          (unless (or (bobp) (eq (char-before) ?\n)) (insert "\n"))
          (insert line "\n"))
        (buffer-string)))))

;;;; Interactive review buffer

(defvar-local valsi-plan-review--changes nil
  "The (CHANGE . ACCEPTED) rows under review in this buffer.")
(defvar-local valsi-plan-review--target nil
  "The buffer whose content is being reviewed.")
(defvar-local valsi-plan-review--old nil
  "The original content string under review.")

(defun valsi-plan-review--kind-label (ch)
  "Return a short human label for change CH."
  (pcase (plist-get ch :kind)
    ('added (format "+ %s" (plist-get ch :new)))
    ('removed (concat "- " (plist-get ch :old)
                      (when-let* ((lines (plist-get ch :details)))
                        (concat "  (also remove " (string-join lines " | ") ")"))))
    ('modified (format "~ %s  =>  %s" (plist-get ch :old) (plist-get ch :new)))))

(defun valsi-plan-review-update (new-content)
  "Review NEW-CONTENT against the entire buffer, even when narrowed.
Pops up a review buffer enumerating the task-level changes; accept/reject per
node, then apply.  With no changes, reports so and does nothing."
  (interactive
   (list
    (let ((proposal (read-file-name
                     "Proposed plan file: " nil buffer-file-name t)))
      (with-temp-buffer
        (insert-file-contents proposal)
        (buffer-string)))))
  (let* ((target (current-buffer))
         (old (save-restriction
                (widen)
                (buffer-substring-no-properties (point-min) (point-max))))
         (changes (valsi-plan-diff old new-content)))
    (if (null changes)
        (message "Valsi review: no task-level changes")
      (let ((buf (get-buffer-create
                  (if buffer-file-name
                      (format "*Valsi Review: %s*" (abbreviate-file-name buffer-file-name))
                    "*valsi-plan-review*"))))
        (with-current-buffer buf
          (valsi-plan-review-mode)
          (setq default-directory (buffer-local-value 'default-directory target)
                valsi-project-root (with-current-buffer target (valsi-project-current-root))
                valsi-plan-review--target target
                valsi-plan-review--old old
                valsi-plan-review--changes
                (mapcar (lambda (c) (cons c t)) changes)) ; accepted by default
          (valsi-plan-review--refresh))
        (switch-to-buffer buf)))))

(defvar valsi-plan-review-mode-map
  (let ((m (make-sparse-keymap)))
    (define-key m (kbd "H") #'valsi-help)
    (define-key m (kbd "t") #'valsi-plan-review-toggle)
    (define-key m (kbd "TAB") #'valsi-plan-review-toggle)
    (define-key m (kbd "a") #'valsi-plan-review-accept-all)
    (define-key m (kbd "r") #'valsi-plan-review-reject-all)
    (define-key m (kbd "RET") #'valsi-plan-review-apply)
    (define-key m (kbd "P") #'valsi-projects)
    (define-key m (kbd "M-n") #'valsi-project-menu)
    (define-key m (kbd "?") #'valsi-project-menu)
    (define-key m (kbd "w") #'valsi-project-switch)
    (define-key m (kbd "q") #'quit-window)
    m)
  "Keymap for `valsi-plan-review-mode'.")

(define-derived-mode valsi-plan-review-mode special-mode "Valsi-Review"
  "Major mode for reviewing an agent's plan node-diff."
  (valsi-view-setup-panel "Plan review"))

(defun valsi-plan-review--refresh ()
  "Redraw the review buffer from `valsi-plan-review--changes'."
  (let ((inhibit-read-only t))
    (erase-buffer)
    (insert (propertize (replace-regexp-in-string
                         "[[:cntrl:]]+" " "
                         (or (buffer-name valsi-plan-review--target) "Plan"))
                        'face 'valsi-section-face) "\n\n")
    (dolist (row valsi-plan-review--changes)
      (insert "  " (propertize (if (cdr row) "[x]" "[ ]")
                               'face (if (cdr row) 'valsi-section-face 'valsi-state-face))
              " " (valsi-plan-review--kind-label (car row)) "\n"))
    (valsi-view-insert-legend
     '("t" "toggle" "a" "accept all" "r" "reject all")
     '("RET" "apply" "H" "keys" "q" "quit"))
    (goto-char (point-min))
    (forward-line 2)))

(defun valsi-plan-review-toggle ()
  "Toggle acceptance of the change on the current line."
  (interactive)
  (let ((i (- (line-number-at-pos) 3)))
    (when (and (>= i 0) (< i (length valsi-plan-review--changes)))
      (let ((row (nth i valsi-plan-review--changes)))
        (setcdr row (not (cdr row))))
      ;; Refresh leaves point on row 0; move down to the toggled row.
      (valsi-plan-review--refresh)
      (forward-line i))))

(defun valsi-plan-review-accept-all ()
  "Mark every change accepted."
  (interactive)
  (dolist (row valsi-plan-review--changes) (setcdr row t))
  (valsi-plan-review--refresh))

(defun valsi-plan-review-reject-all ()
  "Mark every change rejected."
  (interactive)
  (dolist (row valsi-plan-review--changes) (setcdr row nil))
  (valsi-plan-review--refresh))

(defun valsi-plan-review-apply ()
  "Apply accepted edits to the target buffer and close the review.
Refuse edits when the target buffer changed or was killed since the review
opened.  Rejecting every change always leaves the target untouched."
  (interactive)
  (let* ((accepted (delq nil (mapcar (lambda (row) (and (cdr row) (car row)))
                                     valsi-plan-review--changes)))
         (old valsi-plan-review--old)
         (target valsi-plan-review--target))
    (when accepted
      (unless (buffer-live-p target)
        (user-error "Valsi review: the target buffer was closed"))
      (with-current-buffer target
        (save-restriction
          (widen)
          (unless (string= old (buffer-substring-no-properties (point-min) (point-max)))
            (user-error "Valsi review: %s changed since the review opened; \
re-run the review" (buffer-name)))
          (let ((result (valsi-plan-apply-changes old accepted)))
            (unless (string= result old)
              (valsi-view-apply-text result))))))
    (quit-window)
    (message "Valsi review: applied %d change(s)" (length accepted))))

(provide 'valsi-plan-review)
;;; valsi-plan-review.el ends here
