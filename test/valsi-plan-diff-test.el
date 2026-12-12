;;; valsi-plan-diff-test.el --- Task identity and removal in plan reviews -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Keep the regions shown by the review and the regions it edits in sync.

;;; Code:

(require 'ert)
(require 'valsi-plan-review)
(require 'valsi-plan-agent)

(ert-deftest valsi-plan-diff-removal-shows-and-removes-only-owned-lines ()
  "A task's steps, traces and checks must not migrate to the preceding task."
  (let* ((first "- [ ] T001 First\n")
         (second "- [ ] T002 Second\n")
         (details '("  - Prepare" "  _Requirements: 1.2_" "  **Verify:** `make second`"))
         (note "Unrelated prose.\n")
         (child "  - [ ] T002.1 Child\n    **Verify:** `make child`")
         (old (concat first second (car details) "\n" note
                      (cadr details) "\n" (caddr details) "\n" child))
         (changes (valsi-plan-diff old (concat first note)))
         (removal (car changes))
         (label (valsi-plan-review--kind-label removal))
         (result (valsi-plan-apply-changes old (list removal)))
         (tasks (valsi-node-of-type (valsi-plan-parse result) 'task)))
    (should (equal "T002" (plist-get removal :id)))
    (should (equal details (plist-get removal :details)))
    (dolist (line details) (should (string-search line label)))
    (should-not (string-search "make child" label))
    (should-not (string-search "\n" label))
    (should (equal (concat first note child) result))
    (should-not (valsi-plan--verify-command (car tasks)))
    (should (equal "make child" (valsi-plan--verify-command (cadr tasks))))
    (should (equal (concat first note) (valsi-plan-apply-changes old changes)))
    (should (equal old (valsi-plan-apply-changes old nil)))))

(ert-deftest valsi-plan-diff-removal-requires-reviewed-details ()
  "Do not remove lines that appeared after a removal was prepared."
  (let* ((old "- [ ] T001 First\n")
         (changes (valsi-plan-diff old "")))
    (should-error (valsi-plan-apply-changes
                   (concat old "  **Verify:** `make first`\n") changes)
                  :type 'user-error)))

(ert-deftest valsi-plan-diff-duplicate-ids-are-ambiguous ()
  "Reject duplicate ids on either side and on direct application."
  (let* ((first "- [ ] T001 First\n")
         (duplicate (concat first "- [ ] T001 Second\n")))
    (should-error (valsi-plan-diff first duplicate) :type 'user-error)
    (should-error (valsi-plan-diff duplicate first) :type 'user-error)
    (should-error (valsi-plan-apply-changes duplicate (valsi-plan-diff first ""))
                  :type 'user-error)
    (should (equal duplicate (valsi-plan-apply-changes duplicate nil)))))

(ert-deftest valsi-plan-diff-replacements-must-keep-task-identity ()
  "A missing replacement cannot delete a task or introduce a second id."
  (let ((old "- [ ] T001 First\n- [ ] T002 Second\n"))
    (dolist (new '(nil "- [ ] T002 Third" "- [ ] T001 First\n- [ ] T002 Third"))
      (should-error
       (valsi-plan-apply-changes
        old (list (list :kind 'modified :id "T001" :old "- [ ] T001 First" :new new)))
       :type 'user-error))))

(ert-deftest valsi-plan-diff-edits-parsed-lines-only ()
  "Skip examples with matching ids and preserve offsets and final newlines."
  (let* ((example "Übung\n```md\n- [ ] T001 Example\n- [ ] T002 Example\n```\n")
         (old (concat example "- [ ] T001 One\n- [ ] T002 Two\n- [ ] T003 Three"))
         (new (concat example "- [x] T001 Longer text\n- [x] T003 Last"))
         (changes (valsi-plan-diff old new)))
    (should (equal new (valsi-plan-apply-changes old (reverse changes))))
    (should (equal (concat new "\n- [ ] T004 Added\n- [ ] T005 Added\n")
                   (valsi-plan-apply-changes
                    old (valsi-plan-diff old (concat new "\n- [ ] T004 Added\n"
                                                     "- [ ] T005 Added\n")))))))

(provide 'valsi-plan-diff-test)
;;; valsi-plan-diff-test.el ends here
