;;; valsi-plan-review-test.el --- ERT tests for plan review + plan agent -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Unit tests for the node-diff review workflow (update / toggle /
;; accept-all / reject-all / apply) and for the plan-agent dispatch logic
;; with the terminal-agent layer mocked out via `cl-letf'.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'valsi)
(require 'valsi-plan-review)
(require 'valsi-plan-agent)

(defconst valsi-plan-review-test--old
  (concat "# Plan\n\n"
          "- [ ] 1.1 Write the parser\n"
          "- [ ] 1.2 Write the linter\n"
          "- [x] 1.3 Ship it\n")
  "The plan content before an agent edit.")

(defconst valsi-plan-review-test--new
  (concat "# Plan\n\n"
          "- [x] 1.1 Write the parser\n"
          "- [x] 1.3 Ship it\n"
          "- [ ] 1.4 Document it\n")
  "The agent's proposed plan: 1.1 modified, 1.2 removed, 1.4 added.")

(defmacro valsi-plan-review-test--with-proposal (proposal &rest body)
  "Review PROPOSAL against the current buffer and run BODY in the review."
  (declare (indent 1))
  `(cl-letf (((symbol-function 'switch-to-buffer) #'ignore)
             ((symbol-function 'quit-window) #'ignore))
     (valsi-plan-review-update ,proposal)
     (unwind-protect
         (with-current-buffer "*valsi-plan-review*" ,@body)
       (kill-buffer "*valsi-plan-review*"))))

(defmacro valsi-plan-review-test--with-review (&rest body)
  "Open a review of the fixture edit and run BODY in the review buffer."
  `(with-temp-buffer
     (insert valsi-plan-review-test--old)
     (valsi-plan-review-test--with-proposal valsi-plan-review-test--new
       ,@body)))

(ert-deftest valsi-test-plan-review-diff-kinds ()
  "The node diff reports modified, removed, and added tasks by id."
  (let ((changes (valsi-plan-diff valsi-plan-review-test--old
                                 valsi-plan-review-test--new)))
    (should (= 3 (length changes)))
    (let ((by-id (lambda (id) (cl-find id changes
                                       :key (lambda (c) (plist-get c :id))
                                       :test #'equal))))
      (should (eq 'modified (plist-get (funcall by-id "1.1") :kind)))
      (should (eq 'removed (plist-get (funcall by-id "1.2") :kind)))
      (should (eq 'added (plist-get (funcall by-id "1.4") :kind))))))

(ert-deftest valsi-test-plan-review-reject-all-byte-identical ()
  "Applying with every change rejected restores the file byte-identically."
  (valsi-plan-review-test--with-review
   (valsi-plan-review-reject-all)
   (should (cl-notany #'cdr valsi-plan-review--changes))
   (let ((target valsi-plan-review--target))
     (valsi-plan-review-apply)
     (should (equal valsi-plan-review-test--old
                    (with-current-buffer target (buffer-string)))))))

(ert-deftest valsi-test-plan-review-accept-all-yields-agent-version ()
  "Accept-all applies every task-level change: edit, removal, and addition."
  (valsi-plan-review-test--with-review
   (valsi-plan-review-reject-all)
   (valsi-plan-review-accept-all)
   (should (cl-every #'cdr valsi-plan-review--changes))
   (let ((target valsi-plan-review--target))
     (valsi-plan-review-apply)
     (with-current-buffer target
       (should (string-match-p "- \\[x\\] 1\\.1" (buffer-string)))
       (should-not (string-match-p "1\\.2" (buffer-string)))
       (should (string-match-p "- \\[ \\] 1\\.4 Document it" (buffer-string)))))))

(ert-deftest valsi-test-plan-review-toggle-partial-apply ()
  "Toggling one row off applies only the remaining accepted changes."
  (valsi-plan-review-test--with-review
   ;; Reject the first listed change (the modification of 1.1) only.
   (goto-char (point-min))
   (forward-line 2)
   (valsi-plan-review-toggle)
   (let ((target valsi-plan-review--target))
     (valsi-plan-review-apply)
     (with-current-buffer target
       (should (string-match-p "- \\[ \\] 1\\.1" (buffer-string)))
       (should-not (string-match-p "1\\.2" (buffer-string)))
       (should (string-match-p "1\\.4" (buffer-string)))))))

(ert-deftest valsi-test-plan-review-toggle-keeps-point-on-row ()
  "Toggling a row leaves point on that row, so a second toggle undoes it."
  (valsi-plan-review-test--with-review
   (dotimes (i (length valsi-plan-review--changes))
     (goto-char (point-min))
     (forward-line (+ 2 i))
     (valsi-plan-review-toggle)
     (should (= (+ 3 i) (line-number-at-pos)))
     (should-not (cdr (nth i valsi-plan-review--changes)))
     (valsi-plan-review-toggle)
     (should (= (+ 3 i) (line-number-at-pos)))
     (should (cl-every #'cdr valsi-plan-review--changes)))))

(ert-deftest valsi-test-plan-review-apply-refuses-stale-target ()
  "Applying after the target changed refuses and keeps the newer edits."
  (valsi-plan-review-test--with-review
   (let ((target valsi-plan-review--target))
     (with-current-buffer target
       (goto-char (point-max))
       (insert "- [ ] 1.5 Edited meanwhile\n"))
     (let ((edited (with-current-buffer target (buffer-string))))
       (should-error (valsi-plan-review-apply) :type 'user-error)
       (should (equal edited (with-current-buffer target (buffer-string))))))))

(ert-deftest valsi-test-plan-review-reject-all-leaves-buffer-unmodified ()
  "Applying with every change rejected does not mark the target modified."
  (valsi-plan-review-test--with-review
   (let ((target valsi-plan-review--target))
     (with-current-buffer target (set-buffer-modified-p nil))
     (valsi-plan-review-reject-all)
     (valsi-plan-review-apply)
     (should-not (buffer-modified-p target)))))

(ert-deftest valsi-test-plan-review-narrowed-source ()
  "Review the full plan while keeping the source restriction and point."
  (with-temp-buffer
    (insert valsi-plan-review-test--old)
    (goto-char (point-min))
    (forward-line 2)
    (narrow-to-region (point) (line-beginning-position 2))
    (search-forward "Write")
    (let ((position (point))
          (proposal (string-replace "[ ] 1.1" "[x] 1.1" valsi-plan-review-test--old)))
      (valsi-plan-review-test--with-proposal proposal
        (should (= 1 (length valsi-plan-review--changes)))
        (valsi-plan-review-apply))
      (should (= position (point)))
      (should (equal "- [x] 1.1 Write the parser\n" (buffer-string)))
      (widen)
      (should (equal proposal (buffer-string))))))

(ert-deftest valsi-test-plan-review-detects-hidden-edit ()
  "A change outside the visible region invalidates the review."
  (with-temp-buffer
    (insert valsi-plan-review-test--old)
    (goto-char (point-min))
    (forward-line 2)
    (narrow-to-region (point) (line-beginning-position 2))
    (valsi-plan-review-test--with-proposal valsi-plan-review-test--new
      (with-current-buffer valsi-plan-review--target
        (save-restriction
          (widen)
          (goto-char (point-max))
          (insert "More notes\n")))
      (should-error (valsi-plan-review-apply) :type 'user-error)
      (valsi-plan-review-reject-all)
      (valsi-plan-review-apply))
    (should (buffer-narrowed-p))
    (widen)
    (should (equal (concat valsi-plan-review-test--old "More notes\n")
                   (buffer-string)))))

(ert-deftest valsi-test-plan-review-respects-read-only-and-browse ()
  "Browse allows explicit changes only in originally writable buffers."
  (dolist (read-only '(nil t))
    (with-temp-buffer
      (insert valsi-plan-review-test--old)
      (setq buffer-read-only read-only)
      (cl-letf (((symbol-function 'valsi-app-show-command-rail) #'ignore))
        (valsi-artifact-minor-mode 1)
        (should buffer-read-only)
        (valsi-plan-review-test--with-proposal valsi-plan-review-test--new
          (if read-only
              (should-error (valsi-plan-review-apply) :type 'buffer-read-only)
            (valsi-plan-review-apply)))
        (should buffer-read-only)
        (should (equal (if read-only valsi-plan-review-test--old
                         valsi-plan-review-test--new)
                       (buffer-string)))
        (valsi-artifact-minor-mode -1)))))

(ert-deftest valsi-test-plan-review-apply-is-atomic ()
  "A failed change rolls back the full edit."
  (valsi-plan-review-test--with-review
   (with-current-buffer valsi-plan-review--target
     (add-hook 'after-change-functions
               (lambda (&rest _) (error "Edit failed")) nil t))
   (should-error (valsi-plan-review-apply))
   (with-current-buffer valsi-plan-review--target
     (should (equal valsi-plan-review-test--old (buffer-string))))))

(ert-deftest valsi-test-plan-review-apply-refuses-closed-target ()
  "A closed source cannot report a successful edit."
  (valsi-plan-review-test--with-review
   (kill-buffer valsi-plan-review--target)
   (should-error (valsi-plan-review-apply) :type 'user-error)))

(ert-deftest valsi-test-plan-review-diff-is-task-level ()
  "Only id-bearing task lines are diffed; added tasks append at the end."
  (should-not (valsi-plan-diff "- [ ] 1 a\n- [ ] foo\n  - step\n"
                               "- [ ] 1 a\n- [ ] foo\n  - step2\n"))
  (let* ((old "- [ ] 1 a\n- [ ] 3 c\n")
         (new "- [ ] 1 a\n- [ ] 2 b\n- [ ] 3 c\n")
         (changes (valsi-plan-diff old new)))
    (should (equal "- [ ] 1 a\n- [ ] 3 c\n- [ ] 2 b\n"
                   (valsi-plan-apply-changes old changes)))))

(ert-deftest valsi-test-plan-review-no-changes-no-buffer ()
  "An identical proposal opens no review buffer."
  (with-temp-buffer
    (insert valsi-plan-review-test--old)
    (valsi-plan-review-update valsi-plan-review-test--old)
    (should-not (get-buffer "*valsi-plan-review*"))))

;;;; Plan agent (terminal layer mocked)

(defconst valsi-plan-agent-test--plan
  (concat "## Sprint 1\n\n"
          "- [ ] 1.1 Build parser (deps: none) `lisp/valsi-parse.el`\n"
          "  - Step one\n"
          "  - _Verify: run `make check`_\n")
  "A plan fixture with one task carrying steps and verify metadata.")

(ert-deftest valsi-test-plan-agent-bundle-and-prompt ()
  "The context bundle and rendered prompt carry id, group, and steps."
  (let* ((root (valsi-plan-parse valsi-plan-agent-test--plan))
         (task (car (valsi-node-of-type root 'task)))
         (bundle (valsi-plan-context-bundle root task))
         (prompt (valsi-plan-bundle->prompt bundle)))
    (should (equal "1.1" (plist-get bundle :id)))
    (should (equal "Sprint 1" (plist-get bundle :group)))
    (should (string-match-p "Implement task 1.1" prompt))
    (should (string-match-p "Group: Sprint 1" prompt))
    (should (string-match-p "  - Step one" prompt))))

(ert-deftest valsi-test-plan-agent-dispatch-pastes-without-submit ()
  "Dispatch pastes the task prompt into the mocked agent terminal."
  (let (inserted task)
    (cl-letf (((symbol-function 'valsi-terminal-agent-insert)
               (lambda (text &optional _name reference)
                 (setq inserted text task reference)))
              ((symbol-function 'message) #'ignore))
      (with-temp-buffer
        (insert valsi-plan-agent-test--plan)
        (goto-char (point-min))
        (search-forward "1.1")
        (valsi-plan-dispatch-task)))
    (should inserted)
    (should (equal "@task:1.1" task))
    (should (string-match-p "Implement task 1.1" inserted))
    (should (string-match-p "context hints" inserted))))

(ert-deftest valsi-test-plan-agent-dispatch-errors-off-task ()
  "Dispatch on a non-task line signals a user error, touching no agent."
  (cl-letf (((symbol-function 'valsi-terminal-agent-insert)
             (lambda (&rest _) (error "Must not be called"))))
    (with-temp-buffer
      (insert valsi-plan-agent-test--plan)
      (goto-char (point-min))               ; the heading line
      (should-error (valsi-plan-dispatch-task) :type 'user-error))))

(ert-deftest valsi-test-plan-agent-distill-done ()
  "Distill-done emits modified diffs only for not-yet-done listed ids."
  (let ((changes (valsi-plan-distill-done valsi-plan-review-test--old
                                         '("1.1" "1.3"))))
    (should (= 1 (length changes)))
    (let ((ch (car changes)))
      (should (equal "1.1" (plist-get ch :id)))
      (should (eq 'modified (plist-get ch :kind)))
      (should (string-match-p "\\[x\\]" (plist-get ch :new))))))

(provide 'valsi-plan-review-test)
;;; valsi-plan-review-test.el ends here
