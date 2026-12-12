;;; valsi-agents.el --- Switch and monitor agent terminals -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Samuel Schmidt
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; A side window over the same in-memory instances as Projects and the hub.
;; Keep the terminals in ordinary windows.  Status updates never select one.

;;; Code:

(require 'valsi-terminal-agent)
(require 'valsi-view)
(require 'button)
(require 'frameset)
(require 'text-property-search)

(declare-function valsi-hub "valsi-app")

;; Window configurations and markers are only meaningful in this Emacs.
(setf (alist-get 'valsi-agent-visits frameset-filter-alist) :never)

(defconst valsi-agents--buffer-name "*Valsi Agents*")
(defvar-local valsi-agents--origin nil "Project from which Agents was opened.")
(defvar-local valsi-agents--rows nil "Agent instances in display order.")
(defvar-local valsi-agents--projects nil "Workspace roots in display order.")
(defvar-local valsi-agents--folded nil "Project roots with hidden sessions.")
(defvar-local valsi-agents--attention-only nil "Whether to show pending items only.")

(defun valsi-agents--pending (agents)
  "List pending AGENTS, putting questions before unseen results."
  (let (questions results)
    (dolist (agent agents)
      (when (valsi-terminal-agent-attention-p agent)
        (if (eq (valsi-terminal-agent-instance-status agent) 'blocked)
            (push agent questions)
          (push agent results))))
    (nconc (nreverse questions) (nreverse results))))

(defvar valsi-agents--indicator nil "Mode line button for pending agents.")

(defun valsi-agents-header-indicator ()
  "Return the pending agent button when the mode line is hidden.
Use it in place of the Valsi label in a header line."
  (when (or (null mode-line-format)
            (and (stringp mode-line-format) (string-blank-p mode-line-format)))
    valsi-agents--indicator))

(defun valsi-agents--notify ()
  "Update the unobtrusive attention button without taking focus."
  (let ((count (seq-count #'valsi-terminal-agent-attention-p (valsi-terminal-agent-list))))
    (when valsi-agents--indicator
      (setq global-mode-string (remq valsi-agents--indicator global-mode-string)
            valsi-agents--indicator nil))
    (when (> count 0)
      (let ((map (make-sparse-keymap)))
        (define-key map [mode-line down-mouse-1] #'ignore)
        (define-key map [mode-line mouse-1] #'valsi-agents-next-attention)
        (define-key map [header-line down-mouse-1] #'ignore)
        (define-key map [header-line mouse-1] #'valsi-agents-next-attention)
        (setq valsi-agents--indicator
              (propertize (format " Valsi !%d " count) 'face 'valsi-attention-face
                          'mouse-face 'mode-line-highlight 'local-map map
                          'help-echo "Click or C-c n ! to visit the next waiting agent"))
        (unless global-mode-string (setq global-mode-string '("")))
        ;; A bare variable in a mode line loses its local keymap.
        (setq global-mode-string (append global-mode-string (list valsi-agents--indicator)))))
    (force-mode-line-update t)))

(add-hook 'valsi-terminal-agent-change-hook #'valsi-agents--notify)

(defun valsi-agents--selected ()
  "Return the instance at point in Agents, if any."
  (when (derived-mode-p 'valsi-agents-mode)
    (get-text-property (line-beginning-position) 'valsi-agent)))

(defun valsi-agents--require-agent ()
  "Return the instance at point or explain how to select one."
  (or (valsi-agents--selected) (user-error "Select an agent with n or p")))

(defun valsi-agents--root ()
  "Return the project at point or the project that opened the workspace."
  (or (get-text-property (line-beginning-position) 'valsi-root)
      valsi-agents--origin (car valsi-agents--projects)))

(defun valsi-agents--label (root roots)
  "Shorten ROOT when its name is unambiguous among ROOTS."
  (let* ((host (file-remote-p root 'host))
         (name (valsi-terminal-agent--project-name root))
         (others (seq-filter (lambda (other)
                               (and (not (equal root other))
                                    (equal name (valsi-terminal-agent--project-name other))
                                    (equal host (file-remote-p other 'host))))
                             roots))
         (path (directory-file-name root)))
    ;; Reveal only the parents needed to distinguish local checkouts.
    ;; Remote aliases can also differ in user, port or method.
    (when (and others (not host) (not valsi-show-metadata))
      (let ((parent (file-name-directory path)))
        (while (and parent (not (equal parent (directory-file-name parent)))
                    (seq-some (lambda (other) (string-suffix-p (concat "/" name "/") other))
                              others))
          (setq name (concat (file-name-nondirectory (directory-file-name parent)) "/" name)
                parent (file-name-directory (directory-file-name parent))))
        (when (and parent (equal parent (directory-file-name parent))) (setq name path))))
    (propertize
     (cond
      ((or valsi-show-metadata (string-empty-p name) (and host others))
       (valsi-project-label root))
      (host (concat host "/" name))
      (t name))
     'help-echo root 'face 'valsi-section-face)))

(defun valsi-agents--insert (agent &optional project)
  "Insert a clickable row for AGENT and optionally include PROJECT."
  (let* ((start (point))
         (live (valsi-terminal-agent--live-p agent))
         (attention (valsi-terminal-agent-attention-p agent))
         (status (valsi-terminal-agent-status-label agent))
         (backend (symbol-name (valsi-terminal-agent-instance-backend agent)))
         (detail (and live (valsi-terminal-agent-instance-detail agent)))
         (task (valsi-terminal-agent-instance-task agent)))
    (push agent valsi-agents--rows)
    (insert (if attention (propertize "  ! " 'face 'valsi-attention-face) "    "))
    (insert-text-button (valsi-terminal-agent-instance-name agent)
                        'follow-link t 'face (if live 'default 'valsi-state-face)
                        'help-echo (concat backend " · " status)
                        'action (lambda (_) (valsi-agents--open agent)))
    (insert (make-string (max 1 (- 14 (current-column))) ?\s)
            (propertize (if (and (not valsi-show-metadata) (equal status "ready to review"))
                            "ready" status)
                        'help-echo (concat backend " · " status)
                        'face (if attention 'valsi-attention-face 'valsi-state-face)))
    (when project (insert "\n    " project))
    (when valsi-show-metadata (insert " · " backend))
    (dolist (text (delq nil (list detail task)))
      (insert "\n    " (replace-regexp-in-string "[[:cntrl:]]+" " " text)))
    (insert "\n")
    (add-text-properties start (point)
                         (list 'valsi-agent agent
                               'valsi-root (valsi-terminal-agent-instance-root agent)))))

(defun valsi-agents--filter-button (label)
  "Insert a LABEL to switch between all agents and pending work."
  (insert-text-button label 'follow-link t
                      'action (lambda (_) (valsi-agents-toggle-attention))))

(defun valsi-agents--goto (property value)
  "Move to the first row with PROPERTY equal to VALUE, if any."
  (goto-char (point-min))
  (when-let* ((match (text-property-search-forward property value #'equal)))
    (goto-char (prop-match-beginning match))))

(defun valsi-agents--insert-project (root roots members)
  "Insert ROOT among ROOTS with its agent MEMBERS in the workspace."
  (let* ((start (point))
         (folded (and members (member root valsi-agents--folded)))
         (pending (seq-count #'valsi-terminal-agent-attention-p members))
         (running (seq-count #'valsi-terminal-agent--live-p members)))
    (if members
        (insert-text-button (if folded "▸ " "▾ ") 'face 'valsi-state-face 'follow-link t
                            'help-echo "Show or hide sessions"
                            'action (lambda (_) (valsi-agents-toggle-project root)))
      (insert "  "))
    (insert-text-button (valsi-agents--label root roots)
                        'face 'valsi-section-face 'follow-link t
                        'help-echo (concat "Resume " root)
                        'action (lambda (_) (valsi-agents-resume-project root)))
    (when folded
      (insert (propertize (format "  %d" (length members)) 'face 'valsi-state-face))
      (when (> pending 0)
        (insert (propertize (format " !%d" pending) 'face 'valsi-attention-face))))
    (insert "  ")
    (insert-text-button (if (and (null members) (null (cdr roots))) "Start an agent" "+")
                        'follow-link t 'help-echo "New session in this project"
                        'action (lambda (_) (valsi-agents-new root)))
    (insert "\n")
    (unless folded
      (when (> running 1)
        (insert (propertize "  ! shared working directory\n" 'face 'valsi-attention-face)))
      (dolist (agent members) (valsi-agents--insert agent)))
    (add-text-properties start (point) (list 'valsi-root root))))

(defun valsi-agents--render (&optional current origin)
  "Refresh Agents, keeping CURRENT, ORIGIN or the row at point selected."
  (let* ((inhibit-read-only t)
         (selected (or current (and (not origin) (valsi-agents--selected))))
         (heading (and (not selected) (not origin)
                       (get-text-property (line-beginning-position) 'valsi-root)))
         (root (or (and selected (valsi-terminal-agent-instance-root selected))
                   origin
                   (valsi-agents--root)))
         (name (and selected (valsi-terminal-agent-instance-name selected)))
         (agents (valsi-terminal-agent-list))
         (groups (seq-group-by #'valsi-terminal-agent-instance-root agents))
         ;; A remembered project can be idle.  Never probe a directory or
         ;; start an artifact scan just to list its sessions.
         (roots (delete-dups
                 (append (valsi-project-roots)
                         (and valsi-agents--origin (list valsi-agents--origin))
                         (mapcar #'valsi-terminal-agent-instance-root
                                 (seq-filter #'valsi-terminal-agent--live-p agents)))))
         (running (seq-count #'valsi-terminal-agent--live-p agents))
         (pending (valsi-agents--pending agents))
         (attention (length pending))
         (target nil))
    (erase-buffer)
    (setq valsi-agents--rows nil valsi-agents--projects roots)
    (cond
     (valsi-agents--attention-only
      (valsi-agents--filter-button "All agents")
      (insert "  ·  Attention\n\n")
      (unless pending (insert "Nothing waiting.\n"))
      (dolist (agent pending)
        (valsi-agents--insert
         agent (valsi-agents--label (valsi-terminal-agent-instance-root agent) roots)))
      (setq target (if (memq selected pending) selected (car pending))))
     ((or valsi-show-metadata (> running 0) (> attention 0))
      (insert (propertize (format " Running %d" running) 'face 'valsi-state-face))
      (when (or valsi-show-metadata (> attention 0))
        (insert " · ")
        (valsi-agents--filter-button (format "Attention %d" attention)))
      (insert "\n")))
    (dolist (project (unless valsi-agents--attention-only roots))
      (unless (bobp) (insert "\n"))
      (let ((members (cdr (assoc project groups))))
        (valsi-agents--insert-project project roots members)
        (when (and (equal project root) (not heading)
                   (not (member project valsi-agents--folded)))
          (setq target (or (seq-find (lambda (a) (equal name (valsi-terminal-agent-instance-name a)))
                                     members)
                           (car members))))))
    (setq valsi-agents--rows (nreverse valsi-agents--rows))
    (unless valsi-agents--attention-only
      (insert "\n  ")
      (insert-text-button "+ Project" 'follow-link t
                          'action (lambda (_) (call-interactively #'valsi-agents-add-project)))
      (insert "   ")
      (insert-text-button "Remote" 'follow-link t
                          'action (lambda (_) (call-interactively #'valsi-agents-add-remote)))
      (insert "\n"))
    (insert (propertize "\n [ ] project   n/p move\n RET open      TAB fold\n N new         v tile\n ! next        f filter\n ? keys        q close\n"
                        'face 'valsi-state-face))
    (if target
        (valsi-agents--goto 'valsi-agent target)
      (if roots
          (valsi-agents--goto 'valsi-root (if (member root roots) root (car roots)))
        (goto-char (point-min))))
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

(defun valsi-agents-toggle-attention ()
  "Toggle a live list of questions and unseen results across projects."
  (interactive)
  (setq valsi-agents--attention-only (not valsi-agents--attention-only))
  (valsi-agents--render))

(add-hook 'valsi-terminal-agent-change-hook #'valsi-agents-refresh)
(add-hook 'valsi-project-change-hook #'valsi-agents-refresh)

(defun valsi-agents--follow (agent)
  "Track explicitly focused AGENT when it is visible in the list."
  (when-let* ((window (get-buffer-window valsi-agents--buffer-name)))
    (with-current-buffer (window-buffer window)
      (when (memq agent valsi-agents--rows)
        (valsi-agents--goto 'valsi-agent agent)
        (set-window-point window (point))))))

(add-hook 'valsi-terminal-agent-focus-hook #'valsi-agents--follow)

(defun valsi-agents--move (backward)
  "Select the next row, or the previous row when BACKWARD is non-nil."
  (let* ((rows (if backward (reverse valsi-agents--rows) valsi-agents--rows))
         (selected (valsi-agents--selected))
         (next (or (if selected
                       (cadr (memq selected rows))
                     (save-excursion
                       (when-let* ((match (if backward
                                              (text-property-search-backward 'valsi-agent)
                                            (text-property-search-forward 'valsi-agent))))
                         (prop-match-value match))))
                   (car rows))))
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

(defun valsi-agents--require-root ()
  "Return the current workspace project or explain how to add one."
  (or (get-text-property (line-beginning-position) 'valsi-root)
      (user-error "Select a project with [ or ], or add one with +")))

(defun valsi-agents-next-project (&optional backward)
  "Move to the next project heading, or the previous one with BACKWARD."
  (interactive)
  (let* ((root (valsi-agents--root))
         (roots (if backward (reverse valsi-agents--projects) valsi-agents--projects))
         (next (or (cadr (member root roots)) (car roots))))
    (unless next (user-error "No projects yet, + adds one"))
    (when valsi-agents--attention-only (valsi-agents-toggle-attention))
    (valsi-agents--goto 'valsi-root next)))

(defun valsi-agents-previous-project ()
  "Move to the previous project heading."
  (interactive)
  (valsi-agents-next-project t))

(defun valsi-agents-toggle-project (&optional root)
  "Fold or expand ROOT, defaulting to the current project."
  (interactive)
  (when valsi-agents--attention-only (user-error "Use f to return to projects"))
  (let ((root (or root (valsi-agents--require-root))))
    (if (member root valsi-agents--folded)
        (setq valsi-agents--folded (delete root valsi-agents--folded))
      (push root valsi-agents--folded))
    (valsi-agents--render)
    (valsi-agents--goto 'valsi-root root)))

(defun valsi-agents-add-project (directory)
  "Remember the project at DIRECTORY and select it without opening a session."
  (interactive (list (project-prompt-project-dir)))
  (let ((root (valsi-project-add-directory directory)))
    (setq valsi-agents--attention-only nil)
    (valsi-agents--render)
    (valsi-agents--goto 'valsi-root root)))

(defun valsi-agents-add-remote (directory)
  "Add a project at a remote SSH DIRECTORY using Emacs file completion."
  (interactive
   (let ((use-file-dialog nil))
     (list (read-directory-name "Remote project: " "/ssh:" nil t))))
  (unless (member (file-remote-p directory 'method) '("ssh" "sshx"))
    (user-error "Use an SSH project directory such as /ssh:host:/path/to/repo/"))
  (valsi-agents-add-project directory))

(defun valsi-agents-forget-project (root)
  "Remove ROOT from the workspace without closing any terminal."
  (interactive (list (valsi-agents--require-root)))
  (when (seq-some #'valsi-terminal-agent--live-p (valsi-terminal-agent-list root))
    (user-error "Project has running agents, stop them explicitly before removal"))
  (valsi-project-forget root))

(defun valsi-agents--forget (root)
  "Drop the local selection and folds for forgotten ROOT."
  (when-let* ((buffer (get-buffer valsi-agents--buffer-name)))
    (with-current-buffer buffer
      (when (equal root valsi-agents--origin) (setq valsi-agents--origin nil))
      (setq valsi-agents--folded (delete root valsi-agents--folded)))))

(add-hook 'valsi-project-forget-functions #'valsi-agents--forget)

(defun valsi-agents--origin-window ()
  "Return the working window for the current agent visit."
  (let ((window (window-parameter nil 'valsi-agents-return-window)))
    (cond
     ((not (derived-mode-p 'valsi-agents-mode)) (selected-window))
     ((and (window-live-p window) (eq (window-frame window) (selected-frame))) window)
     (t (or (get-mru-window nil nil nil t) (user-error "No ordinary window available"))))))

(defun valsi-agents--visit (action)
  "Run ACTION and remember the previous working layout in this frame."
  (let* ((frame (selected-frame))
         (history (frame-parameter frame 'valsi-agent-visits))
         (workspace (get-buffer-window valsi-agents--buffer-name))
         (before (with-selected-window (valsi-agents--origin-window)
                   (list (current-window-configuration) (point-marker)
                         (frame-parameter frame 'valsi-project-current)
                         (and workspace
                              (buffer-local-value 'valsi-agents--origin
                                                  (window-buffer workspace))))))
         (complete nil))
    (unwind-protect
        (prog1 (funcall action)
          (setq complete t)
          (unless (window-configuration-equal-p
                   (car before) (current-window-configuration frame))
            (set-frame-parameter frame 'valsi-agent-visits
                                 (cons before (seq-take history 7)))))
      (unless complete (set-window-configuration (car before))))))

;;;###autoload
(defun valsi-agents-back ()
  "Restore the layout and point before the last agent visit in this frame."
  (interactive)
  (let* ((history (frame-parameter nil 'valsi-agent-visits))
         (last (car history))
         (marker (cadr last)))
    (unless last (user-error "No previous agent visit in this frame"))
    (set-window-configuration (car last))
    (set-frame-parameter nil 'valsi-project-current (nth 2 last))
    (set-frame-parameter nil 'valsi-agent-visits (cdr history))
    (when-let* ((root (nth 3 last))
                (window (get-buffer-window valsi-agents--buffer-name)))
      (set-window-parameter window 'valsi-agents-return-window (selected-window))
      (let ((agent (valsi-terminal-agent-current)))
        (with-current-buffer (window-buffer window)
          (when (member root valsi-agents--projects)
            (setq valsi-agents--origin root)
            (valsi-agents--render agent root)))))
    (when (eq (marker-buffer marker) (current-buffer))
      (goto-char (max (point-min) (min (point-max) (marker-position marker)))))))

(defun valsi-agents--open (agent)
  "Visit AGENT, restarting a stopped instance only from its own row."
  (let ((valsi-project-root (valsi-terminal-agent-instance-root agent))
        (name (valsi-terminal-agent-instance-name agent)))
    (unless (memq agent (valsi-terminal-agent-list))
      (user-error "Agent changed, refresh the list"))
    (valsi-agents--visit
     (lambda ()
       (valsi-agent name (valsi-terminal-agent-instance-backend agent))))))

(defun valsi-agents-resume-project (&optional root hub)
  "Resume ROOT's layout from the workspace, opening its artifact hub with HUB."
  (interactive)
  (let ((root (or root (valsi-agents--require-root)))
        (origin (valsi-agents--origin-window)))
    (valsi-agents--visit
     (lambda ()
       ;; Save the editor's layout under its own root, never the panel's.
       (select-window origin)
       (valsi-project-switch root)
       (when (and hub (not (derived-mode-p 'valsi-app-mode)))
         (let ((valsi-project-root root)) (valsi-hub)))
       (let ((working (selected-window)))
         (valsi-agents root)
         (select-window working))))))

(defun valsi-agents-hub ()
  "Open the selected project's artifact hub."
  (interactive)
  (valsi-agents-resume-project nil t))

(defun valsi-agents-projects ()
  "Open project details from the working window beside the workspace."
  (interactive)
  (select-window (valsi-agents--origin-window))
  (valsi-projects))

(defun valsi-agents-open ()
  "Open the selected session or resume the project at point."
  (interactive)
  (if-let* ((agent (valsi-agents--selected)))
      (valsi-agents--open agent)
    (valsi-agents-resume-project)))

;;;###autoload
(defun valsi-agents-jump ()
  "Find a live agent across projects by name, backend, status, task or path."
  (interactive)
  (let* ((live (seq-filter #'valsi-terminal-agent--live-p (valsi-terminal-agent-list)))
         (choices
          (mapcar
           (lambda (agent)
             (cons (string-join
                    (delq nil (list (valsi-terminal-agent-instance-name agent)
                                    (symbol-name (valsi-terminal-agent-instance-backend agent))
                                    (valsi-terminal-agent-status-label agent)
                                    (valsi-terminal-agent-instance-task agent)
                                    (valsi-project-label (valsi-terminal-agent-instance-root agent))))
                    " · ")
                   agent))
           live)))
    (unless choices (user-error "No live agents"))
    (let* ((completion-styles (append completion-styles '(substring)))
           (choice (completing-read "Jump to agent: " choices nil t))
           (target (cdr (assoc choice choices))))
      (unless target (user-error "Select a running agent"))
      ;; A selection never starts a replacement if the process exits meanwhile.
      (valsi-agents--visit (lambda () (valsi-terminal-agent-show target))))))

(defun valsi-agents-new (&optional root)
  "Start a new named terminal in ROOT or the project at point."
  (interactive)
  (let ((valsi-project-root (or root (valsi-agents--require-root))))
    (setq valsi-agents--folded (delete valsi-project-root valsi-agents--folded))
    (valsi-agents--visit (lambda () (call-interactively #'valsi-agent-new)))))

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
  (let* ((agents (valsi-agents--pending (valsi-terminal-agent-list)))
         (current (or (valsi-agents--selected) (valsi-terminal-agent-current)))
         (next (or (cadr (memq current agents)) (car agents))))
    (unless next (user-error "No agents need attention"))
    (valsi-agents--visit (lambda () (valsi-terminal-agent-show next)))))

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
    (valsi-agents--visit
     (lambda ()
       (unless (get-buffer-window buffer)
         (let ((window (or (get-mru-window nil nil nil t)
                           (user-error "No ordinary window available"))))
           (select-window
            (split-window window nil (if (>= (window-width window) 120) 'right 'below)))))
       (valsi-terminal-agent-show agent)))))

(defun valsi-agents--tile (window agents)
  "Divide WINDOW into balanced tiles displaying live AGENTS."
  (if (= (length agents) 1)
      (set-window-buffer window (valsi-terminal-agent-instance-buffer (car agents)))
    (let* ((half (/ (length agents) 2))
           (side (if (>= (window-body-width window) (* 4 (window-body-height window)))
                     'right 'below))
           (other (split-window window nil side)))
      (valsi-agents--tile window (seq-take agents half))
      (valsi-agents--tile other (nthcdr half agents)))))

;;;###autoload
(defun valsi-agents-tile (&optional all)
  "Show all live agents in the selected project together.
With prefix ALL, include all projects.  Use `valsi-agents-back' to return."
  (interactive "P")
  (let* ((panel (derived-mode-p 'valsi-agents-mode))
         (root (unless all (if panel (valsi-agents--root) (valsi-terminal-agent-project-root))))
         (live (seq-filter #'valsi-terminal-agent--live-p (valsi-terminal-agent-list root)))
         (focus (or (valsi-agents--selected) (valsi-terminal-agent-current))))
    (unless live (user-error "No live agents here"))
    (valsi-agents--visit
     (lambda ()
       (select-window (or (get-mru-window nil nil nil t)
                          (user-error "No ordinary window available")))
       (delete-other-windows)
       (valsi-agents--tile (selected-window) live)
       (valsi-terminal-agent-show (if (memq focus live) focus (car live)))))))

(defun valsi-agents-close ()
  "Close the side window and return to the window that opened it."
  (interactive)
  (let ((origin (window-parameter nil 'valsi-agents-return-window)))
    (quit-window)
    (when (window-live-p origin) (select-window origin))))

(transient-define-prefix valsi-agents-menu ()
  "Workspace actions."
  [["Projects"
    ("+" "add project" valsi-agents-add-project)
    ("R" "add SSH project" valsi-agents-add-remote)
    ("-" "forget project" valsi-agents-forget-project)
    ("TAB" "fold" valsi-agents-toggle-project)
    ("c" "project hub" valsi-agents-hub)
    ("P" "project details" valsi-agents-projects)]
   ["Sessions"
    ("N" "new" valsi-agents-new)
    ("s" "set status" valsi-agents-set-status)
    ("k" "stop" valsi-agents-stop)
    ("/" "find" valsi-agents-jump)
    ("!" "next pending" valsi-agents-next-attention)
    ("f" "filter pending" valsi-agents-toggle-attention)]
   ["Windows"
    ("o" "open alongside" valsi-agents-split)
    ("v" "tile project" valsi-agents-tile)
    ("b" "back" valsi-agents-back)
    ("q" "close" valsi-agents-close)]])

(defvar valsi-agents-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "H") #'valsi-help)
    (dolist (binding '(("n" . valsi-agents-next) ("p" . valsi-agents-previous)
                       ("]" . valsi-agents-next-project) ("[" . valsi-agents-previous-project)
                       ("+" . valsi-agents-add-project) ("R" . valsi-agents-add-remote)
                       ("-" . valsi-agents-forget-project) ("TAB" . valsi-agents-toggle-project)
                       ("c" . valsi-agents-hub) ("P" . valsi-agents-projects) ("?" . valsi-agents-menu)
                       ("RET" . valsi-agents-open) ("o" . valsi-agents-split)
                       ("v" . valsi-agents-tile) ("b" . valsi-agents-back)
                       ("/" . valsi-agents-jump) ("f" . valsi-agents-toggle-attention)
                       ("N" . valsi-agents-new) ("k" . valsi-agents-stop)
                       ("s" . valsi-agents-set-status) ("!" . valsi-agents-next-attention)
                       ("g" . valsi-agents-refresh) ("q" . valsi-agents-close)))
      (define-key map (kbd (car binding)) (cdr binding)))
    map)
  "Commands for the Agents side window.")

(define-derived-mode valsi-agents-mode special-mode "Valsi-Agents"
  "Monitor and switch between named agent terminals."
  (valsi-view-setup-panel "Workspace")
  (setq-local cursor-type 'bar
              word-wrap t truncate-lines nil truncate-partial-width-windows nil)
  ;; In this read-only control panel keep RET, k and q usable even if
  ;; a modal editor binds them for navigation in special-mode buffers.
  (setq-local emulation-mode-map-alists
              (cons `((t . ,valsi-agents-mode-map)) emulation-mode-map-alists))
  (hl-line-mode 1))

;;;###autoload
(defun valsi-agents (&optional root)
  "Show working projects and their sessions beside the editor, starting at ROOT."
  (interactive)
  (let* ((current (valsi-terminal-agent-current))
         (origin (selected-window))
         (project (or root (valsi-project-current-root)))
         (root (or project
                   (car (valsi-project-roots)) (valsi-terminal-agent-project-root)))
         (buffer (get-buffer-create valsi-agents--buffer-name)))
    (when (and project (not (member project (valsi-project-roots))))
      (setq root (valsi-project-register project)))
    (with-current-buffer buffer
      (unless (derived-mode-p 'valsi-agents-mode) (valsi-agents-mode))
      (setq valsi-agents--origin root valsi-agents--attention-only nil)
      (valsi-agents--render (and current (equal root (valsi-terminal-agent-instance-root current))
                                 current)
                            root))
    (select-window
     (or (get-buffer-window buffer)
          (display-buffer-in-side-window
           buffer '((side . left) (slot . -1) (window-width . 34)
                    (window-parameters . ((no-delete-other-windows . t)))))
         (user-error "No room for Agents")))
    (unless (eq origin (selected-window))
      (set-window-parameter nil 'valsi-agents-return-window origin))))

(provide 'valsi-agents)
;;; valsi-agents.el ends here
