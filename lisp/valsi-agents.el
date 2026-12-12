;;; valsi-agents.el --- Switch and monitor agent terminals -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Samuel Schmidt
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; A side window over the same in-memory instances as Projects and the hub.
;; Keep the terminals in ordinary windows.  Status updates never select one.

;;; Code:

(require 'valsi-terminal-agent)
(require 'valsi-view)

(defconst valsi-agents--buffer-name "*Valsi Agents*")
(defvar-local valsi-agents--origin nil "Project from which Agents was opened.")
(defvar-local valsi-agents--rows nil "Agent instances in display order.")

(defun valsi-agents--selected ()
  "Return the instance at point in Agents, if any."
  (when (derived-mode-p 'valsi-agents-mode)
    (get-text-property (line-beginning-position) 'valsi-agent)))

(defun valsi-agents--require-agent ()
  "Return the instance at point or explain how to select one."
  (or (valsi-agents--selected) (user-error "Select an agent with n or p")))

(defun valsi-agents--root ()
  "Return the project at point, defaulting to the originating project."
  (or (get-text-property (line-beginning-position) 'valsi-root)
      valsi-agents--origin))

(defun valsi-agents--insert (agent)
  "Insert one row for AGENT, with status and task on indented lines."
  (let* ((start (point))
         (live (valsi-terminal-agent--live-p agent))
         (attention (valsi-terminal-agent-attention-p agent))
         (detail (and live (valsi-terminal-agent-instance-detail agent)))
         (task (valsi-terminal-agent-instance-task agent)))
    (push agent valsi-agents--rows)
    (insert (if attention (propertize "! " 'face 'warning) "  ")
            (propertize (valsi-terminal-agent-instance-name agent)
                        'face (if live 'bold 'shadow))
            " · " (symbol-name (valsi-terminal-agent-instance-backend agent))
            "\n    " (propertize (valsi-terminal-agent-status-label agent)
                                'face (if attention 'warning 'shadow)))
    (dolist (text (delq nil (list detail task)))
      (insert "\n    " (replace-regexp-in-string "[[:cntrl:]]+" " " text)))
    (insert "\n")
    (add-text-properties start (point) (list 'valsi-agent agent))))

(defun valsi-agents--goto (property value)
  "Move to the first row with PROPERTY equal to VALUE, if any."
  (goto-char (point-min))
  (when-let* ((match (text-property-search-forward property value #'equal)))
    (goto-char (prop-match-beginning match))))

(defun valsi-agents--render (&optional current origin)
  "Refresh Agents, keeping CURRENT, ORIGIN or the row at point selected."
  (let* ((inhibit-read-only t)
         (selected (or current (and (not origin) (valsi-agents--selected))))
         (root (or (and selected (valsi-terminal-agent-instance-root selected))
                   origin
                   (valsi-agents--root)))
         (name (and selected (valsi-terminal-agent-instance-name selected)))
         (agents (valsi-terminal-agent-list))
         (groups (seq-group-by #'valsi-terminal-agent-instance-root agents))
         (roots (delete-dups (cons valsi-agents--origin (mapcar #'car groups))))
         (running (seq-count #'valsi-terminal-agent--live-p agents))
         (attention (seq-count #'valsi-terminal-agent-attention-p agents))
         (target nil))
    (erase-buffer)
    (setq valsi-agents--rows nil)
    (when (or valsi-show-metadata (> running 0) (> attention 0))
      (insert (propertize
               (concat (format " Running %d" running)
                       (when (or valsi-show-metadata (> attention 0))
                         (format " · Attention %d" attention))
                       "\n")
               'face (if (> attention 0) 'warning 'bold))))
    (dolist (project roots)
      (unless (bobp) (insert "\n"))
      (let ((start (point))
            (members (cdr (assoc project groups))))
        (insert (propertize (valsi-project-label project) 'face 'font-lock-keyword-face) "\n")
        ;; Today every instance of a project runs in the project directory.
        (when (> (seq-count #'valsi-terminal-agent--live-p members) 1)
          (insert (propertize "  ! shared working directory\n" 'face 'warning)))
        (unless members (insert "  N  Start an agent\n"))
        (dolist (agent members)
          (when (and (equal project root)
                     (or (null target) (equal (valsi-terminal-agent-instance-name agent) name)))
            (setq target agent))
          (valsi-agents--insert agent))
        (add-text-properties start (point) (list 'valsi-root project))))
    (setq valsi-agents--rows (nreverse valsi-agents--rows))
    (insert (propertize "\n RET open     o split\n N new        k stop\n s status     ! attention\n n/p move     q close\n"
                        'face 'shadow))
    (if target
        (valsi-agents--goto 'valsi-agent target)
      (valsi-agents--goto 'valsi-root (if (member root roots) root valsi-agents--origin)))
    ;; Erasing the buffer resets nonselected windows' points.  Without
    ;; this, selecting the side window again jumps to the first line.
    (dolist (window (get-buffer-window-list (current-buffer) 'nomini))
      (set-window-point window (point)))
    (set-buffer-modified-p nil)))

(defun valsi-agents-refresh ()
  "Refresh the agent list without moving focus."
  (interactive)
  (when-let* ((buffer (get-buffer valsi-agents--buffer-name)))
    (with-current-buffer buffer
      (when (derived-mode-p 'valsi-agents-mode)
        (valsi-agents--render)))))

(add-hook 'valsi-terminal-agent-change-hook #'valsi-agents-refresh)

(defun valsi-agents--move (backward)
  "Select the next row, or the previous row when BACKWARD is non-nil."
  (let* ((rows (if backward (reverse valsi-agents--rows) valsi-agents--rows))
         (next (or (cadr (memq (valsi-agents--selected) rows)) (car rows))))
    (unless next (user-error "No agents yet, N starts one"))
    (valsi-agents--goto 'valsi-agent next)))

(defun valsi-agents-next ()
  "Select the next agent row."
  (interactive)
  (valsi-agents--move nil))

(defun valsi-agents-previous ()
  "Select the previous agent row."
  (interactive)
  (valsi-agents--move t))

(defun valsi-agents-open ()
  "Open the selected terminal or restart it with its previous backend."
  (interactive)
  (let* ((agent (valsi-agents--require-agent))
         (valsi-project-root (valsi-terminal-agent-instance-root agent)))
    (valsi-agent (valsi-terminal-agent-instance-name agent)
                 (valsi-terminal-agent-instance-backend agent))))

(defun valsi-agents-new ()
  "Start a new named terminal in the project at point."
  (interactive)
  (let ((valsi-project-root (valsi-agents--root)))
    (call-interactively #'valsi-agent-new)))

(defun valsi-agents-stop ()
  "Confirm stopping or dismissing the selected agent."
  (interactive)
  (let ((agent (valsi-agents--require-agent)))
    (valsi-terminal-agent-stop (valsi-terminal-agent-instance-name agent)
                               (valsi-terminal-agent-instance-root agent))))

(defun valsi-agents-set-status ()
  "Record an explicit status on the selected agent."
  (interactive)
  (valsi-terminal-agent-set-status (valsi-agents--require-agent)))

;;;###autoload
(defun valsi-agents-next-attention ()
  "Visit the next live agent needing input or review across all projects."
  (interactive)
  (let* ((agents (seq-filter #'valsi-terminal-agent-attention-p
                             (valsi-terminal-agent-list)))
         (current (or (valsi-agents--selected) (valsi-terminal-agent-current)))
         (next (or (cadr (memq current agents)) (car agents))))
    (unless next (user-error "No agents need attention"))
    (when (derived-mode-p 'valsi-agents-mode)
      (valsi-agents--goto 'valsi-agent next))
    (valsi-terminal-agent-show next)))

;;;###autoload
(defun valsi-agents-split ()
  "Show the selected or another project agent alongside the current buffer.
Reuse its window if already displayed.  Stack windows on narrow frames."
  (interactive)
  (let* ((agent (if (derived-mode-p 'valsi-agents-mode)
                    (valsi-agents--require-agent)
                  (valsi-terminal-agent--choose "Show alongside: ")))
         (buffer (valsi-terminal-agent-instance-buffer agent)))
    (unless (valsi-terminal-agent--live-p agent)
      (user-error "Agent is stopped, RET restarts it"))
    (unless (get-buffer-window buffer)
      (let ((window (or (get-mru-window nil nil nil t)
                        (user-error "No ordinary window available"))))
        (select-window
         (split-window window nil (if (>= (window-width window) 120) 'right 'below)))))
    (valsi-terminal-agent-show agent)))

(defun valsi-agents-close ()
  "Close the side window and return to the window that opened it."
  (interactive)
  (let ((origin (window-parameter nil 'valsi-agents-return-window)))
    (quit-window)
    (when (window-live-p origin) (select-window origin))))

(defvar valsi-agents-mode-map
  (let ((map (make-sparse-keymap)))
    (dolist (binding '(("n" . valsi-agents-next) ("p" . valsi-agents-previous)
                       ("RET" . valsi-agents-open) ("o" . valsi-agents-split)
                       ("N" . valsi-agents-new) ("k" . valsi-agents-stop)
                       ("s" . valsi-agents-set-status) ("!" . valsi-agents-next-attention)
                       ("g" . valsi-agents-refresh) ("q" . valsi-agents-close)))
      (define-key map (kbd (car binding)) (cdr binding)))
    map)
  "Commands for the Agents side window.")

(define-derived-mode valsi-agents-mode special-mode "Valsi-Agents"
  "Monitor and switch between named agent terminals."
  (setq-local header-line-format " Valsi · Agents"
              word-wrap t truncate-lines nil truncate-partial-width-windows nil)
  ;; In this read-only control panel keep RET, k and q usable even if
  ;; a modal editor binds them for navigation in special-mode buffers.
  (setq-local emulation-mode-map-alists
              (cons `((t . ,valsi-agents-mode-map)) emulation-mode-map-alists))
  (hl-line-mode 1))

;;;###autoload
(defun valsi-agents (&optional root)
  "Show all registered agents beside this workspace, starting at ROOT."
  (interactive)
  (let* ((current (unless root (valsi-terminal-agent-current)))
         (origin (selected-window))
         (root (or root (valsi-terminal-agent-project-root)))
         (buffer (get-buffer-create valsi-agents--buffer-name)))
    (with-current-buffer buffer
      (unless (derived-mode-p 'valsi-agents-mode) (valsi-agents-mode))
      (setq valsi-agents--origin root)
      (valsi-agents--render current root))
    (select-window
     (or (get-buffer-window buffer)
         (display-buffer-in-side-window
          buffer '((side . left) (slot . -1) (window-width . 34)))
         (user-error "No room for Agents")))
    (unless (eq origin (selected-window))
      (set-window-parameter nil 'valsi-agents-return-window origin))))

(provide 'valsi-agents)
;;; valsi-agents.el ends here
