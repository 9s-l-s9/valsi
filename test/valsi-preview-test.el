;;; valsi-preview-test.el --- Temporary workspace previews -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Use actual windows and the same agent buffers as an ordinary visit.

;;; Code:

(require 'ert)
(require 'valsi-test-terminal)
(require 'valsi-agents)
(require 'valsi)

(ert-deftest valsi-preview-follows-rows-without-visiting ()
  "Navigation previews live agents without changing focus, input or history."
  (valsi-terminal-agent-test--with-root
    (save-window-excursion
      (delete-other-windows)
      (switch-to-buffer (generate-new-buffer " *valsi-draft*"))
      (insert "unfinished prompt\n")
      (goto-char 4)
      (let* ((draft (current-buffer))
             (origin (selected-window))
             (first (valsi-terminal-agent--start root "one" 'pi))
             (gone (valsi-terminal-agent--start root "stopped" 'pi))
             (other (file-name-as-directory (make-temp-file (expand-file-name "repo" root) t)))
             (second (valsi-terminal-agent--start other "one" 'codex))
             (valsi-terminal-agent-focus-hook (list (lambda (_) (ert-fail "Unexpected focus")))))
        (delete-process (get-buffer-process (valsi-terminal-agent-instance-buffer gone)))
        (valsi-terminal-agent-report-status first 'done)
        (valsi-terminal-agent-report-status second 'blocked)
        (valsi-agents root)
        (valsi-agents--goto 'valsi-agent first)
        (let ((layout (current-window-configuration))
              (panel (selected-window)))
          (execute-kbd-macro (kbd "SPC"))
          (should (get-buffer-window (valsi-terminal-agent-instance-buffer first)))
          (should (eq (selected-window) panel))
          (should (valsi-terminal-agent-attention-p first))
          (should (eq draft (window-buffer origin)))
          (should (= (window-point origin) 4))
          (execute-kbd-macro (kbd "n"))
          (should (eq second (valsi-agents--selected)))
          (should (get-buffer-window (valsi-terminal-agent-instance-buffer second)))
          (should-not (get-buffer-window (valsi-terminal-agent-instance-buffer first)))
          (execute-kbd-macro (kbd "p q"))
          (should (eq first (valsi-agents--selected)))
          (should (valsi-terminal-agent-attention-p first))
          (should (valsi-terminal-agent-attention-p second))
          (should (window-configuration-equal-p layout (current-window-configuration)))
          (should (eq (selected-window) panel))
          (should-not (frame-parameter nil 'valsi-agent-visits))
          (should-not valsi-agents--preview)
          (execute-kbd-macro (kbd "q"))
          (should (eq (current-buffer) draft))
          (should (= (point) 4))
          (should (buffer-modified-p))
          (should (equal (buffer-string) "unfinished prompt\n")))))))

(ert-deftest valsi-preview-commit-and-return ()
  "Opening or clicking a previewed result acknowledges it and saves no preview."
  (valsi-terminal-agent-test--with-root
    (save-window-excursion
      (delete-other-windows)
      (switch-to-buffer (generate-new-buffer " *valsi-work*"))
      (let ((origin (selected-window))
            (draft (current-buffer))
            (agent (valsi-terminal-agent--start root "review" 'pi)))
        (dolist (action '(key click))
          (valsi-terminal-agent-report-status agent 'working)
          (valsi-terminal-agent-report-status agent 'done)
          (valsi-agents root)
          (execute-kbd-macro (kbd "SPC"))
          (should (valsi-terminal-agent-attention-p agent))
          (if (eq action 'key)
              (execute-kbd-macro (kbd "RET"))
            (search-forward "review")
            (push-button (1- (point))))
          (should (eq agent (valsi-terminal-agent-current)))
          (should-not (valsi-terminal-agent-attention-p agent))
          (should (= 2 (length (window-list nil 'nomini))))
          (valsi-agents-back)
          (should (eq (selected-window) origin))
          (should (eq (current-buffer) draft))
          (should-not (get-buffer-window (valsi-terminal-agent-instance-buffer agent))))))))

(ert-deftest valsi-preview-leaves-existing-terminal-in-place ()
  "A terminal already on screen never becomes a disposable preview split."
  (valsi-terminal-agent-test--with-root
    (save-window-excursion
      (delete-other-windows)
      (let* ((agent (valsi-agent "visible" 'pi))
             (window (selected-window))
             (buffer (current-buffer))
             (other (valsi-terminal-agent--start root "other" 'pi)))
        (valsi-agents root)
        (execute-kbd-macro (kbd "SPC"))
        (should (= 2 (length (window-list nil 'nomini))))
        (execute-kbd-macro (kbd "n"))
        (should (get-buffer-window (valsi-terminal-agent-instance-buffer other)))
        (should (eq buffer (window-buffer window)))
        (execute-kbd-macro (kbd "p SPC"))
        (should (= 2 (length (window-list nil 'nomini))))
        (should (eq agent (valsi-agents--selected)))
        (should (eq buffer (window-buffer window)))))))

(ert-deftest valsi-preview-label-is-local-to-the-window ()
  "Keep custom panel and terminal headers intact, even across row changes."
  (valsi-terminal-agent-test--with-root
    (save-window-excursion
      (delete-other-windows)
      (let* ((agent (valsi-agent "visible" 'pi))
             (window (selected-window))
             (buffer (current-buffer))
             (terminal-header header-line-format)
             (other (valsi-terminal-agent--start root "other" 'codex)))
        (set-window-parameter window 'header-line-format "Original")
        (valsi-agents root)
        (setq-local header-line-format "Custom workspace")
        (valsi-agents--goto 'valsi-agent agent)
        (execute-kbd-macro (kbd "SPC"))
        (should (equal "Custom workspace" header-line-format))
        (should (eq terminal-header (buffer-local-value 'header-line-format buffer)))
        (should (string-match-p "Preview.*visible"
                                (cadr (window-parameter window 'header-line-format))))
        (execute-kbd-macro (kbd "n"))
        (should (equal "Original" (window-parameter window 'header-line-format)))
        (let ((split (get-buffer-window (valsi-terminal-agent-instance-buffer other))))
          (should (string-match-p "Preview.*other"
                                  (cadr (window-parameter split 'header-line-format)))))
        (execute-kbd-macro (kbd "p q"))
        (should (equal "Original" (window-parameter window 'header-line-format)))
        (should (equal "Custom workspace" header-line-format))))))

(ert-deftest valsi-preview-lifecycle ()
  "A stopped or replaced session cannot take over an active preview."
  (valsi-terminal-agent-test--with-root
    (save-window-excursion
      (delete-other-windows)
      (let* ((valsi-terminal-agent-change-hook '(valsi-agents-refresh))
             (agent (valsi-terminal-agent--start root "review" 'pi))
             (buffer (valsi-terminal-agent-instance-buffer agent)))
        (valsi-agents root)
        (execute-kbd-macro (kbd "SPC n"))
        (valsi-terminal-agent-report-status agent 'done)
        (should (get-buffer-window buffer))
        (should (valsi-terminal-agent-attention-p agent))
        (delete-process (get-buffer-process buffer))
        (should-not valsi-agents--preview)
        (should-not (get-buffer-window buffer))
        (should-error (valsi-agents-preview) :type 'user-error)
        (let ((replacement (valsi-terminal-agent--start root "review" 'codex)))
          (should-error (valsi-agents--show-preview agent) :type 'user-error)
          (should-not (get-buffer-window (valsi-terminal-agent-instance-buffer replacement)))
          (valsi-agents-preview)
          (kill-buffer (current-buffer))
          (should-not (get-buffer-window (valsi-terminal-agent-instance-buffer replacement)))
          (should-not (memq #'valsi-agents--check-preview window-state-change-functions)))))))

(ert-deftest valsi-preview-external-window-changes ()
  "Release an abandoned split, preserving windows repurposed by the user."
  (valsi-terminal-agent-test--with-root
    (save-window-excursion
      (delete-other-windows)
      (let* ((agent (valsi-terminal-agent--start root "test" 'pi))
             (terminal (valsi-terminal-agent-instance-buffer agent))
             (draft (generate-new-buffer " *valsi-user-draft*")))
        (valsi-agents root)
        (valsi-agents-preview)
        (let ((window (get-buffer-window terminal)))
          (set-window-buffer window draft)
          (valsi-agents--check-preview (selected-frame))
          (should-not valsi-agents--preview)
          (should (eq draft (window-buffer window)))
          (delete-window window))
        (valsi-agents-preview)
        (let ((panel (selected-window)))
          (delete-window panel)
          (valsi-agents--check-preview (selected-frame))
          (should-not (get-buffer-window terminal)))))))

(provide 'valsi-preview-test)
;;; valsi-preview-test.el ends here
