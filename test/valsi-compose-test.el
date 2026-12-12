;;; valsi-compose-test.el --- Prompt editor regressions -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Check the editor with real Emacs windows and a stubbed Eat terminal.

;;; Code:

(require 'ert)
(require 'valsi-test-terminal)
(require 'valsi-compose)
(require 'valsi-agents)
(require 'valsi)

(ert-deftest valsi-compose-from-preview-and-global-picker ()
  "Keep the exact workspace target across preview, hide and global selection."
  (valsi-terminal-agent-test--with-root
    (save-window-excursion
      (delete-other-windows)
      (let* ((other (file-name-as-directory (make-temp-file (expand-file-name "repo" root) t)))
             (first (valsi-terminal-agent--start root "tests" 'pi))
             (second (valsi-terminal-agent--start other "tests" 'codex)))
        (valsi-terminal-agent-report-status second 'done)
        (valsi-agents root)
        (valsi-agents--goto 'valsi-agent first)
        (execute-kbd-macro (kbd "SPC n E"))
        (should (eq valsi-compose--instance second))
        (should (valsi-terminal-agent-attention-p second))
        (should-not (get-buffer-window (valsi-terminal-agent-instance-buffer second)))
        (let ((draft (current-buffer)))
          (insert "Only for Codex")
          (execute-kbd-macro (kbd "C-c C-k"))
          (should (eq second (valsi-agents--selected)))
          (execute-kbd-macro (kbd "C-c n E"))
          (should (eq draft (current-buffer)))
          (execute-kbd-macro (kbd "C-c C-k q"))
          (cl-letf (((symbol-function 'completing-read)
                     (lambda (_ choices &rest _)
                       (car (rassq second choices)))))
            (call-interactively (lookup-key valsi-global-mode-map (kbd "C-c n E")))
            (should (eq draft (current-buffer)))
            (should (equal "Only for Codex" (buffer-string)))))))))

(ert-deftest valsi-compose-rejects-unsafe-pastes ()
  "A plain terminal only accepts a single line without control codes."
  (valsi-terminal-agent-test--with-root
    (save-window-excursion
      (let* ((valsi-agent-terminal-custom-command '("cat"))
             (agent (valsi-terminal-agent--start root "plain" 'custom))
             (draft (valsi-compose agent))
             calls)
        (with-current-buffer (valsi-terminal-agent-instance-buffer agent)
          (setq-local eat-terminal 'plain))
        (cl-letf (((symbol-function 'eat--t-term-bracketed-yank) (lambda (_) nil))
                  ((symbol-function 'eat-term-send-string-as-yank)
                   (lambda (_ args) (push args calls))))
          (dolist (text '("one\ntwo" "x\ty" "abc\r" "x\e[201~" "a\0b"))
            (erase-buffer)
            (insert text)
            (should-error (valsi-compose-paste) :type 'user-error)
            (should (eq draft (current-buffer)))
            (should (equal text (buffer-string)))
            (should-not calls))
          (erase-buffer)
          (insert "one line")
          (valsi-compose-paste)
          (should (equal calls '(("one line")))))))))

(ert-deftest valsi-compose-keeps-drafts-per-instance ()
  "Hide and resume text with undo intact, including for same-named sessions."
  (valsi-terminal-agent-test--with-root
    (save-window-excursion
      (let* ((other (expand-file-name "other/" root))
             (_ (make-directory other))
             (first (valsi-terminal-agent--start root "review" 'pi))
             (second (valsi-terminal-agent--start other "review" 'pi))
             (source (switch-to-buffer (generate-new-buffer " *source*")))
             (draft (valsi-compose first)))
        (should (derived-mode-p 'text-mode))
        (should-not buffer-file-name)
        (should (eq (key-binding (kbd "H")) #'self-insert-command))
        (should (eq (cdr (assoc "C-c C-c" (valsi-view--key-bindings))) #'valsi-compose-paste))
        (insert "Keep")
        (undo-boundary)
        (insert " this")
        (execute-kbd-macro (kbd "C-c C-k"))
        (should (eq source (current-buffer)))
        (should-not (get-buffer-window draft))
        (cl-letf (((symbol-function 'valsi-agents-read) (lambda (_) second)))
          (valsi-compose)
          (should (eq valsi-compose--instance second))
          (should (zerop (buffer-size)))
          (valsi-compose-hide))
        (valsi-terminal-agent-show first)
        (should (eq draft (valsi-compose)))
        (should (equal "Keep this" (buffer-string)))
        (undo 1)
        (should (equal "Keep" (buffer-string)))))))

(ert-deftest valsi-compose-pastes-only-the-exact-draft ()
  "Pass plain multiline text to one agent and leave its terminal selected."
  (valsi-terminal-agent-test--with-root
    (save-window-excursion
      (let* ((agent (valsi-terminal-agent--start root "writer" 'pi))
             (draft (valsi-compose agent))
             (text "  Grüße α\n\tline two\n")
             calls)
        (with-current-buffer (valsi-terminal-agent-instance-buffer agent)
          (setq-local eat-terminal 'writer))
        (cl-letf (((symbol-function 'eat--t-term-bracketed-yank)
                   (lambda (terminal) (eq terminal 'writer)))
                  ((symbol-function 'eat-term-send-string-as-yank)
                   (lambda (terminal args) (push (cons terminal args) calls))))
          (insert "  ")
          (should-error (valsi-compose-paste) :type 'user-error)
          (erase-buffer)
          (insert (propertize text 'face 'bold))
          (save-restriction
            (narrow-to-region 1 4)
            (should-error (valsi-compose-paste) :type 'user-error))
          (should-not calls)
          (execute-kbd-macro (kbd "C-c C-c"))
          (should (equal calls (list (list 'writer text))))
          (should-not (text-properties-at 0 (cadar calls)))
          (should-not (buffer-live-p draft))
          (should (eq agent (valsi-terminal-agent-current)))
          (should (= (length (window-list)) 1)))))))

(ert-deftest valsi-compose-failed-paste-restores-draft-and-window ()
  "A terminal that stops accepting paste cannot discard the user's draft."
  (valsi-terminal-agent-test--with-root
    (save-window-excursion
      (let* ((agent (valsi-terminal-agent--start root "review" 'pi))
             (draft (valsi-compose agent))
             (windows (mapcar #'window-buffer (window-list))))
        (insert "Preserve me")
        (with-current-buffer (valsi-terminal-agent-instance-buffer agent)
          (setq-local eat-terminal 'review))
        (cl-letf (((symbol-function 'valsi-terminal-agent--prepare-paste)
                   (lambda () (valsi-terminal-agent-report-status agent 'blocked)))
                  ((symbol-function 'eat-term-send-string-as-yank)
                   (lambda (&rest _) (ert-fail "Pasted into a question"))))
          (should-error (valsi-compose-paste) :type 'user-error))
        (should (eq (valsi-terminal-agent-instance-status agent) 'blocked))
        (should (equal windows (mapcar #'window-buffer (window-list))))
        (should (eq draft (current-buffer)))
        (should (equal (buffer-string) "Preserve me"))
        (valsi-compose-hide)
        (delete-process (get-buffer-process (valsi-terminal-agent-instance-buffer agent)))
        (should-error (valsi-compose agent) :type 'user-error)
        (let ((replacement (valsi-terminal-agent--start root "review" 'pi)))
          (should-not (eq draft (valsi-compose replacement)))
          (should (zerop (buffer-size)))
          (should (eq agent (buffer-local-value 'valsi-compose--instance draft))))))))

(ert-deftest valsi-compose-keeps-changes-made-during-paste ()
  "An edit during terminal startup stays available for review."
  (valsi-terminal-agent-test--with-root
    (save-window-excursion
      (let* ((agent (valsi-terminal-agent--start root "docs" 'pi))
             (draft (valsi-compose agent))
             calls)
        (insert "Original")
        (with-current-buffer (valsi-terminal-agent-instance-buffer agent)
          (setq-local eat-terminal 'docs))
        (cl-letf (((symbol-function 'valsi-terminal-agent--prepare-paste)
                   (lambda () (with-current-buffer draft (insert " changed"))))
                  ((symbol-function 'eat-term-send-string-as-yank)
                   (lambda (_ args) (push args calls))))
          (valsi-compose-paste))
        (should (equal calls '(("Original"))))
        (should (eq draft (valsi-compose agent)))
        (should (equal (buffer-string) "Original changed"))))))

(provide 'valsi-compose-test)
;;; valsi-compose-test.el ends here
