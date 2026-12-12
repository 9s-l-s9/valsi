;;; valsi-compose.el --- Draft prompts for live agent terminals -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Samuel Schmidt
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Edit ordinary text in a temporary window.  A draft belongs to the exact
;; terminal instance selected when it was opened, even across a restart.

;;; Code:

(require 'valsi-terminal-agent)
(require 'valsi-view)

(autoload 'valsi-agents-read "valsi-agents")
(declare-function meow-insert "meow-command")

(defvar-local valsi-compose--instance nil
  "Agent instance for this draft.")

(defun valsi-compose-hide ()
  "Hide this prompt, keeping the draft and its undo history in Emacs."
  (interactive)
  (unless valsi-compose--instance (user-error "No Valsi prompt here"))
  (quit-restore-window nil 'bury))

(defun valsi-compose-paste ()
  "Paste this prompt once and leave submission to the user in the terminal.
Keep the draft on failure, including when the original agent has stopped."
  (interactive)
  (unless valsi-compose--instance (user-error "No Valsi prompt here"))
  (when (buffer-narrowed-p) (user-error "Widen the prompt before pasting"))
  (let ((text (buffer-substring-no-properties (point-min) (point-max)))
        (draft (current-buffer))
        (tick (buffer-chars-modified-tick))
        (layout (current-window-configuration))
        pasted)
    (when (string-blank-p text) (user-error "The prompt is empty"))
    ;; Focusing Eat can change the layout before a startup wait times out.
    (unwind-protect
        (progn
          (valsi-terminal-agent-paste-prompt valsi-compose--instance text)
          (setq pasted t))
      (unless pasted (set-window-configuration layout)))
    (when (buffer-live-p draft)
      (if (/= tick (buffer-chars-modified-tick draft))
          (message "Prompt pasted.  Edits made during the paste remain in %s"
                   (buffer-name draft))
        (save-selected-window
          (if-let* ((window (get-buffer-window draft)))
              (quit-restore-window window 'kill)
            (kill-buffer draft)))))))

(defvar valsi-compose-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-c") #'valsi-compose-paste)
    (define-key map (kbd "C-c C-k") #'valsi-compose-hide)
    (define-key map (kbd "C-c n h") #'valsi-help)
    map)
  "Commands available while editing a prompt.")

(define-derived-mode valsi-compose-mode text-mode "Valsi-Prompt"
  "Edit a prompt for an agent in a regular text buffer."
  (setq-local valsi-view--panel "Prompt"
              word-wrap t truncate-lines nil truncate-partial-width-windows nil))

(defun valsi-compose--draft (instance)
  "Find or create the editable prompt for INSTANCE."
  (or (seq-find (lambda (buffer)
                  (eq instance (buffer-local-value 'valsi-compose--instance buffer)))
                (buffer-list))
      (let* ((root (valsi-terminal-agent-instance-root instance))
             (name (valsi-terminal-agent-instance-name instance))
             (title (format "*Valsi Prompt: %s · %s*" (valsi-project-label root) name)))
        (with-current-buffer (generate-new-buffer title)
          (valsi-compose-mode)
          (setq-local valsi-compose--instance instance
                      valsi-project-root root
                      default-directory root
                      header-line-format
                      `("" ,(propertize " Prompt  " 'face 'valsi-section-face)
                        ,(valsi-terminal-agent--header-label root (valsi-project-roots))
                        " · " ,(string-replace "%" "%%" name)
                        (:eval (when valsi-show-key-hints
                                 (propertize "   C-c C-c paste   C-c C-k hide"
                                             'face 'valsi-state-face)))))
          (current-buffer)))))

;;;###autoload
(defun valsi-compose (&optional instance)
  "Open an editable draft for INSTANCE, defaulting to the current terminal.
Elsewhere choose a running agent across all projects.  Use \\[valsi-compose-paste]
to paste without submitting or \\[valsi-compose-hide] to resume later."
  (interactive)
  (let ((agent (or instance valsi-compose--instance
                   (when-let* ((current (valsi-terminal-agent-current))
                               ((valsi-terminal-agent--live-p current)))
                     current)
                   (valsi-agents-read "Compose for: "))))
    (unless (valsi-terminal-agent--current-live-p agent)
      (user-error "The original agent is no longer running"))
    (pop-to-buffer (valsi-compose--draft agent)
                   '((display-buffer-reuse-window display-buffer-in-side-window)
                     (side . bottom) (slot . 1) (window-height . 0.3)))
    (when (and (bound-and-true-p meow-mode)
               (not (bound-and-true-p meow-insert-mode))
               (fboundp 'meow-insert))
      (meow-insert))
    (current-buffer)))

(provide 'valsi-compose)
;;; valsi-compose.el ends here
