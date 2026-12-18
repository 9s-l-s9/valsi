;;; valsi-terminal-agent.el --- Project-scoped terminal agents -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Samuel Schmidt
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Thin lifecycle and display glue around real agent CLIs.  The selected CLI
;; owns its prompt, transcript, authentication, tools, and sessions; Valsi only
;; associates an Eat terminal with an Emacs project and agent name.

;;; Code:

(require 'cl-lib)
(require 'project)
(require 'seq)
(require 'subr-x)
(require 'transient)
(require 'valsi-project)
(require 'valsi-status)
(require 'valsi-view)

(defvar eat-terminal)
(defvar eat-term-name)
(defvar eat-message-handler-alist)
(defvar eat-minimum-latency)
(defvar eat-maximum-latency)
(defvar eat-input-chunk-size)
(defvar eat-term-scrollback-size)
(defvar eat-enable-shell-prompt-annotation)
(defvar eat--cursor-blink-type)
(defvar eat--synchronize-scroll-function)
(defvar eat--auto-line-mode-pending-toggles)
(defvar eat--line-mode)
(defvar eat--pending-output-chunks)
(defvar eat--output-queue-first-chunk-time)
(defvar eat--process-output-queue-timer)
(defvar eat--shell-prompt-annotation-correction-timer)
(defvar global-hl-line-mode)
(defvar show-paren-mode)
(declare-function eat-semi-char-mode "eat")
(declare-function eat-self-input "eat" (n &optional e))
(declare-function eat--t-term-bracketed-yank "eat" (terminal))
(declare-function eat-yank "eat" (&optional arg))
(declare-function eat-xterm-paste "eat" (event))
(declare-function eat--filter "eat" (process output))
(declare-function eat--set-cursor "eat" (terminal state))
(declare-function eat--synchronize-scroll-windows "eat" (&optional force-selected))
(declare-function eat--line-mode-do-toggles "eat" ())
(declare-function eat-term-parameter "eat" (terminal parameter))
(declare-function eat-term-set-parameter "eat" (terminal parameter value))
(declare-function eat-term-beginning "eat" (terminal))
(declare-function eat-term-end "eat" (terminal))
(declare-function eat-term-display-beginning "eat" (terminal))
(declare-function eat-term-display-cursor "eat" (terminal))
(declare-function eat-term-size "eat" (terminal))
(declare-function eat-term-in-alternative-display-p "eat" (terminal))
(declare-function eat-term-process-output "eat" (terminal output))
(declare-function eat-term-redisplay "eat" (terminal))
(declare-function hl-line-mode "hl-line" (&optional arg))
(declare-function show-paren-local-mode "paren" (&optional arg))
(declare-function meow-insert "meow-command")
(declare-function eat-term-send-string-as-yank "eat" (terminal args))
(autoload 'valsi-agents "valsi-agents" nil t)
(autoload 'valsi-agents-next-attention "valsi-agents" nil t)
(autoload 'valsi-agents-split "valsi-agents" nil t)
(autoload 'valsi-agents-jump "valsi-agents" nil t)
(autoload 'valsi-agents-back "valsi-agents" nil t)
(autoload 'valsi-compose "valsi-compose" nil t)
(declare-function valsi-hub "valsi-app")
(declare-function valsi-app-focus-agent "valsi-app")
(declare-function valsi-app-focus-artifacts "valsi-app")
(declare-function valsi-app-leave "valsi-app")
(declare-function valsi-agent-with-artifacts "valsi-app")

(defgroup valsi-terminal-agent nil
  "Terminal-native coding agents associated with Valsi projects."
  :group 'valsi)

(defcustom valsi-agent-terminal-backend 'pi
  "Backend used by `valsi-agent' when no backend is requested explicitly."
  :type '(choice (const pi) (const codex) (const claude) (const custom))
  :group 'valsi-terminal-agent)

(defcustom valsi-agent-terminal-backends
  '((pi :program "pi"
        :arguments nil
        :capability full)
    (codex :program "codex" :arguments nil :capability terminal)
    (claude :program "claude" :arguments nil :capability terminal)
    (custom :program nil :arguments nil :capability terminal))
  "Agent terminal backend declarations.
Each entry is (ID :program PROGRAM :arguments STRINGS :capability LEVEL).
The initial LEVEL values are `full' and `terminal'; they describe Valsi
integration, not the underlying CLI's coding capability.
Pi chooses its own provider and model.  By default, Valsi selects a stable
Pi session for each project/name pair, including primary.  Explicit session
selection arguments override that default; see
`valsi-terminal-agent--pi-session-arguments'."
  :type '(repeat
          (list symbol
                (const :program) (choice (const nil) string)
                (const :arguments) (repeat string)
                (const :capability) symbol))
  :group 'valsi-terminal-agent)

(defcustom valsi-agent-terminal-custom-command nil
  "Custom agent command as a list of PROGRAM followed by its arguments.
When nil, `valsi-agent' asks for a command when the custom backend is selected."
  :type '(choice (const nil) (repeat string))
  :group 'valsi-terminal-agent)

(defcustom valsi-agent-pi-extension-file nil
  "Optional path to Valsi's Pi extension.
When nil, look beside the installed Lisp files and then in the source tree.
Pi remains usable without this extension, with terminal-only capability."
  :type '(choice (const nil) file)
  :group 'valsi-terminal-agent)

(defcustom valsi-terminal-agent-auto-status t
  "Listen for OSC 7501 status reports in new Valsi terminals.
Local Pi sessions with the Valsi extension use their own events instead.
Programs without reports still show basic process state."
  :type 'boolean
  :group 'valsi-terminal-agent)

(defcustom valsi-terminal-agent-auto-input t
  "Enter terminal input when a Valsi command focuses a live agent.
When Meow is active this also enters Insert.  Ordinary Emacs window
changes preserve the current mode, for example when reading scrollback."
  :type 'boolean
  :group 'valsi-terminal-agent)

(defcustom valsi-terminal-agent-paste-timeout 8
  "Seconds to wait for a new TUI to enable bracketed paste.
Set to nil for programs that do not support it.  Custom commands never
wait.  This affects pasting, not typing or answering startup questions."
  :type '(choice (const nil) number)
  :group 'valsi-terminal-agent)

(defcustom valsi-terminal-agent-minimum-latency 0.001
  "Minimum output coalescing delay in seconds for Valsi Eat terminals.
Shorter delays reduce interactive typing latency while still letting
consecutive writes from one TUI frame merge into a single redisplay."
  :type 'number
  :group 'valsi-terminal-agent)

(defcustom valsi-terminal-agent-pi-hardware-cursor t
  "Show Pi's hardware cursor in Valsi Eat terminals unless configured otherwise.
When non-nil, pass PI_HARDWARE_CURSOR=1 unless already set in the environment.
Pi's own settings still take precedence.  Using the real terminal cursor lets
Emacs cursor features and cursor animations track Pi's prompt smoothly."
  :type 'boolean
  :group 'valsi-terminal-agent)

(defvar-local valsi-terminal-agent--await-paste nil
  "Non-nil until the agent first enables bracketed paste.")

(defvar-local valsi-terminal-agent--sync-output nil
  "Non-nil while inside a DEC mode 2026 synchronized output frame.")

(defvar-local valsi-terminal-agent--sync-tail ""
  "Trailing escape prefix saved across chunk boundaries for mode 2026.")

(defvar-local valsi-terminal-agent--tagged-state nil
  "Last (LINE-MODE . ALT-DISPLAY) state for incremental text-property tagging.")

(defvar-local valsi-terminal-agent--scroll-cache nil
  "Per-window scroll alignment cache for Eat scroll synchronization.")

(defvar-local valsi-terminal-agent--cursor-state nil
  "Last terminal cursor state passed to Eat in this buffer.")

(defconst valsi-terminal-agent--header-hint
  (propertize " · M-n menu · C-c n h keys " 'face 'valsi-state-face)
  "Pre-propertized key hint suffix for agent terminal headers.")

(cl-defstruct (valsi-terminal-agent-instance
               (:constructor valsi-terminal-agent-instance-create))
  "Lightweight metadata for one real agent terminal.
ROOT is the current logical project identity.  WORKTREE is the CLI's
execution directory; they are equal until linked-worktree discovery lands.
CAPABILITY describes Valsi integration, while TASK is an optional semantic
artifact reference.  No transcript, session, or credential data belongs here."
  name backend capability task root worktree buffer status detail seen)

(defvar valsi-terminal-agent--instances (make-hash-table :test #'equal)
  "Map project-root/name keys to terminal agent instances.")

(defvar valsi-terminal-agent-change-hook nil
  "Hook run after terminal lifecycle or explicit task status changes.")

(defvar valsi-terminal-agent-focus-hook nil
  "Functions called with an instance after Valsi focuses its terminal.")

(defun valsi-terminal-agent-attention-p (instance)
  "Return non-nil when live INSTANCE explicitly reports needing attention."
  (and (valsi-terminal-agent--live-p instance)
       (pcase (valsi-terminal-agent-instance-status instance)
         ('blocked t)
         ((or 'done 'error) (not (valsi-terminal-agent-instance-seen instance))))))

(defun valsi-terminal-agent--current-live-p (instance)
  "Return non-nil if INSTANCE is still the live owner of its name."
  (and instance
       (eq instance (valsi-terminal-agent-get
                     (valsi-terminal-agent-instance-root instance)
                     (valsi-terminal-agent-instance-name instance)))))

(defun valsi-terminal-agent--status-display (instance)
  "Return the label, icon name and Unicode marker for INSTANCE."
  (if (not (valsi-terminal-agent--live-p instance))
      '("stopped" "nf-cod-chrome_close" "×")
    (pcase (valsi-terminal-agent-instance-status instance)
      ('working '("working" "nf-cod-pulse" "∿"))
      ('blocked '("needs input" "nf-md-help" "?"))
      ('error '("failed" "nf-cod-warning" "!"))
      ('done (if (valsi-terminal-agent-instance-seen instance)
                 '("seen" "nf-cod-check_all" "✓")
               '("ready to review" "nf-cod-check" "✓")))
      ('idle '("idle" "nf-cod-circle_large" "○"))
      (_ '("running" "nf-cod-arrow_right" "→")))))

(defun valsi-terminal-agent-status-label (instance)
  "Return an evidence-based status label for INSTANCE."
  (car (valsi-terminal-agent--status-display instance)))

(defun valsi-terminal-agent-status-face (instance)
  "Return the face for INSTANCE, accenting questions and new failures."
  (cond
   ((not (valsi-terminal-agent-attention-p instance)) 'valsi-state-face)
   ((memq (valsi-terminal-agent-instance-status instance) '(blocked error)) 'valsi-attention-face)
   (t 'default)))

(defun valsi-terminal-agent-summary-face (instances)
  "Accent a summary for questions and new failures in INSTANCES."
  (if (seq-some (lambda (agent)
                  (eq (valsi-terminal-agent-status-face agent) 'valsi-attention-face))
                instances)
      'valsi-attention-face
    'valsi-state-face))

(defun valsi-terminal-agent-status-text (instance &optional compact)
  "Return display text for INSTANCE, shortening ready results when COMPACT."
  (let ((label (valsi-terminal-agent-status-label instance)))
    (propertize (if (and compact (equal label "ready to review")) "ready" label)
                'face (valsi-terminal-agent-status-face instance)
                'help-echo (format "%s · %s" (valsi-terminal-agent-instance-backend instance)
                                   label))))

(defun valsi-terminal-agent-status-marker (instance &optional plain)
  "Return a one-cell marker for INSTANCE with optional PLAIN fallback."
  (pcase-let ((`(,label ,name ,glyph) (valsi-terminal-agent--status-display instance))
              (attention (valsi-terminal-agent-attention-p instance)))
    (propertize (valsi-view-icon name glyph (or plain (if attention "!" " "))
                                 (valsi-terminal-agent-status-face instance))
                'help-echo label)))

(defun valsi-terminal-agent-report-status (instance status &optional detail)
  "Report explicit STATUS and optional DETAIL for the current INSTANCE.
STATUS is working, blocked, done, error, idle, or nil for unknown task state.
Stale reports from a replaced instance or an exited process are rejected.
This client-side reporting boundary is outside AAP."
  (unless (memq status '(nil working blocked done error idle))
    (user-error "Unknown agent task status: %s" status))
  (unless (or (null detail) (stringp detail))
    (user-error "Agent status detail must be text"))
  (unless (valsi-terminal-agent--current-live-p instance)
    (user-error "Agent instance is no longer running"))
  (unless (eq status (valsi-terminal-agent-instance-status instance))
    (setf (valsi-terminal-agent-instance-seen instance) nil))
  (setf (valsi-terminal-agent-instance-status instance) status
        (valsi-terminal-agent-instance-detail instance) detail)
  (run-hooks 'valsi-terminal-agent-change-hook))

(defun valsi-terminal-agent-set-status (&optional instance)
  "Record an explicit task status for INSTANCE or a live project agent."
  (interactive)
  (let* ((instance (or instance (valsi-terminal-agent-current)
                       (valsi-terminal-agent--choose "Set status for: ")))
         (status (completing-read "Task status: " '("working" "blocked" "done" "error" "idle" "unknown") nil t)))
    (valsi-terminal-agent-report-status
     instance (unless (equal status "unknown") (intern status)))))

(defun valsi-terminal-agent--changed (&rest _)
  "Notify views after a change to a terminal process or buffer."
  (run-hooks 'valsi-terminal-agent-change-hook))

(defun valsi-terminal-agent-project-root (&optional directory)
  "Return canonical project root for DIRECTORY or `default-directory'."
  (or (and (null directory) valsi-project-root)
      (let* ((default-directory (file-name-as-directory
                             (expand-file-name
                              (or directory default-directory))))
         (project (project-current nil default-directory))
         (root (if project (project-root project) default-directory)))
    (file-name-as-directory (file-truename root)))))

(defun valsi-terminal-agent--project-name (root)
  "Return display name for project ROOT."
  (file-name-nondirectory (directory-file-name root)))

(defun valsi-terminal-agent-project-label (root roots)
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

(defvar-local valsi-terminal-agent--short-label nil
  "Escaped short project label, computed outside redisplay.")

(defun valsi-terminal-agent--header-label (root roots)
  "Return a compact header for ROOT among ROOTS with a full path tooltip."
  (let ((valsi-show-metadata nil))
    (propertize (string-replace "%" "%%" (valsi-terminal-agent-project-label root roots))
                'help-echo root)))

(defun valsi-terminal-agent--action-header (instance title keys)
  "Show TITLE and INSTANCE in the header, adding KEYS when they fit."
  (let* ((root (valsi-terminal-agent-instance-root instance))
         (name (valsi-terminal-agent-instance-name instance))
         (label (concat (propertize (concat " " title "  ") 'face 'valsi-section-face)
                        (valsi-terminal-agent--header-label root (valsi-project-roots))
                        " · " (string-replace "%" "%%" name)))
         (hint (propertize (concat "   " keys) 'face 'valsi-state-face)))
    `("" ,label
      (:eval (when (and valsi-show-key-hints
                        (< ,(+ (string-width label) (string-width hint)) (window-body-width)))
               ,hint)))))

(defun valsi-terminal-agent--refresh-labels ()
  "Refresh existing terminal headers after adding or removing a project."
  (when-let* ((agents (valsi-terminal-agent-list)))
    (let ((roots (valsi-project-roots)))
      (dolist (instance agents)
        (let ((buffer (valsi-terminal-agent-instance-buffer instance)))
          (when (buffer-live-p buffer)
            (with-current-buffer buffer
              (setq valsi-terminal-agent--short-label
                    (valsi-terminal-agent--header-label
                     (valsi-terminal-agent-instance-root instance) roots))
              (force-mode-line-update))))))))

(add-hook 'valsi-project-change-hook #'valsi-terminal-agent--refresh-labels)

(defun valsi-terminal-agent--key (root name)
  "Return registry key for ROOT and agent NAME.
Resolve local aliases.  Remote roots have already been resolved on launch.
Looking up an existing terminal must never reconnect to its host."
  (cons (if (file-remote-p root) (file-name-as-directory root)
          (valsi-project-canonical-root root))
        name))

(defun valsi-terminal-agent--backend (backend)
  "Return declaration for BACKEND, or signal a user error."
  (or (assq backend valsi-agent-terminal-backends)
      (user-error "Unknown Valsi terminal backend: %s" backend)))

(defun valsi-terminal-agent--eat ()
  "Load Eat or explain the reproducible dependency."
  (unless (require 'eat nil t)
    (user-error
     (concat "Valsi agent terminals require Eat; install emacs-eat or run "
             "inside `guix shell -D -f valsi.scm'"))))

(defun valsi-terminal-agent--live-p (instance)
  "Return non-nil when INSTANCE has a live terminal process."
  (when-let* ((buffer (valsi-terminal-agent-instance-buffer instance)))
    (and (buffer-live-p buffer)
         (process-live-p (get-buffer-process buffer)))))

(defun valsi-terminal-agent--custom-command ()
  "Read a custom terminal program and return its declaration plist."
  (let* ((parts
          (or valsi-agent-terminal-custom-command
              (split-string-and-unquote
               (read-shell-command "Custom agent command: "))))
         (program (car parts)))
    (unless program
      (user-error "A custom agent command is required"))
    (list :program program :arguments (cdr parts) :capability 'terminal)))

(defun valsi-terminal-agent--ensure-program (program backend)
  "Resolve PROGRAM for BACKEND on the host of `default-directory'."
  (or (and program
           (let ((remote (file-remote-p default-directory)))
             (cond
              ((file-remote-p program)
               (user-error "Use a program name or an absolute path on the project host"))
              ((file-name-absolute-p program)
               (and (file-executable-p (concat remote program)) program))
              (remote
               (when-let* ((found (executable-find program t)))
                 (file-local-name found)))
              (t (executable-find program)))))
      (user-error
       "Cannot find `%s' for Valsi backend %s; install it or customize `%s'"
       program backend
       (if (eq backend 'custom)
           'valsi-agent-terminal-custom-command
         'valsi-agent-terminal-backends))))

(defun valsi-terminal-agent--pi-extension ()
  "Return the readable Pi extension path, or nil."
  (let* ((library (or (locate-library "valsi-terminal-agent")
                      load-file-name
                      buffer-file-name))
         (lisp-dir (and library (file-name-directory library)))
         (candidates
          (delq nil
                (list valsi-agent-pi-extension-file
                      (and lisp-dir
                           (expand-file-name
                            "valsi-pi-extension/index.ts" lisp-dir))
                      (and lisp-dir
                           (expand-file-name
                            "../extensions/valsi-pi/index.ts" lisp-dir))))))
    (seq-find #'file-readable-p candidates)))

(defun valsi-terminal-agent--pi-session-arguments (root name arguments)
  "Select the Pi session for ROOT and NAME unless ARGUMENTS already do so.
An explicit --session, --session-id, --continue, --resume, --fork, or
--no-session (including short forms) leaves session selection to the user.
--session-dir changes storage only, so it still receives a stable identity.
Pi owns session storage and resumes the exact ID, creating it when absent."
  (unless (seq-some
           (lambda (argument)
             (member (car (split-string argument "="))
                     '("--session" "--session-id" "--continue" "-c"
                       "--resume" "-r" "--fork" "--no-session")))
           arguments)
    (list "--session-id"
          (concat "valsi-"
                  (secure-hash
                   'sha256
                   (encode-coding-string
                    (concat (valsi-project-canonical-root root) "\0" name)
                    'utf-8))))))

(defun valsi-terminal-agent--command-arguments (backend arguments &optional root name)
  "Return ARGUMENTS with Valsi integration for BACKEND at ROOT and NAME."
  (if (not (eq backend 'pi))
      arguments
    (append arguments
            (and root name
                 (valsi-terminal-agent--pi-session-arguments root name arguments))
            (when-let* (((not (and root (file-remote-p root))))
                        (extension (valsi-terminal-agent--pi-extension)))
              (list "--extension" extension)))))

(defvar valsi-terminal-agent-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c n h") #'valsi-help)
    ;; Only complete Valsi prefix sequences are captured.  All ordinary
    ;; terminal and CLI keys remain owned by Eat and the agent.
    (define-key map (kbd "C-c n c") #'valsi-hub)
    (define-key map (kbd "C-c n P") #'valsi-projects)
    (define-key map (kbd "C-c n w") #'valsi-project-switch)
    (define-key map (kbd "C-c n a") #'valsi-app-focus-artifacts)
    (define-key map (kbd "C-c n f") #'valsi-app-focus-agent)
    (define-key map (kbd "C-c n A") #'valsi-agents)
    (define-key map (kbd "C-c n E") #'valsi-compose)
    (define-key map (kbd "C-c n !") #'valsi-agents-next-attention)
    (define-key map (kbd "C-c n j") #'valsi-agents-jump)
    (define-key map (kbd "C-c n b") #'valsi-agents-back)
    (define-key map (kbd "C-c n o") #'valsi-agents-split)
    (define-key map (kbd "C-c n i") #'valsi-terminal-agent-input)
    (define-key map (kbd "C-c n e") #'valsi-terminal-agent-escape)
    (define-key map (kbd "C-c n 1") #'valsi-terminal-agent-focus)
    (define-key map (kbd "C-c n 2") #'valsi-agent-with-artifacts)
    (define-key map (kbd "C-c n q") #'valsi-app-leave)
    (define-key map (kbd "C-c n m") #'valsi-terminal-agent-menu)
    (define-key map (kbd "M-n") #'valsi-terminal-agent-menu)
    (define-key map [remap eat-yank] #'valsi-terminal-agent-yank)
    (define-key map [remap eat-xterm-paste] #'valsi-terminal-agent-paste)
    ;; Pi enables terminal mouse reporting.  Without explicit higher-priority
    ;; bindings Eat forwards wheel events to Pi, where they navigate prompt
    ;; history instead of moving through terminal scrollback.
    (define-key map [wheel-up] #'mwheel-scroll)
    (define-key map [wheel-down] #'mwheel-scroll)
    (define-key map [mouse-4] #'mwheel-scroll)
    (define-key map [mouse-5] #'mwheel-scroll)
    map)
  "Terminal-safe Valsi workspace bindings.")

(defvar valsi-terminal-agent--emulation-map-alist
  `((valsi-terminal-agent-mode . ,valsi-terminal-agent-mode-map))
  "High-priority terminal bindings for Valsi agent buffers.")

(define-minor-mode valsi-terminal-agent-mode
  "Add Valsi workspace and scrollback bindings to an agent terminal."
  :lighter " Valsi-Agent"
  :keymap valsi-terminal-agent-mode-map
  ;; Eat dynamically enables its own mouse-reporting minor mode when a TUI
  ;; requests it.  Emulation maps precede those dynamic maps, ensuring the
  ;; four scrollback bindings above remain Emacs actions.
  (setq-local emulation-mode-map-alists
              (copy-sequence emulation-mode-map-alists))
  (if valsi-terminal-agent-mode
      (add-to-list 'emulation-mode-map-alists
                   'valsi-terminal-agent--emulation-map-alist)
    (setq emulation-mode-map-alists
          (delq 'valsi-terminal-agent--emulation-map-alist
                emulation-mode-map-alists))))

(transient-define-prefix valsi-terminal-agent-menu ()
  "Valsi terminal workspace menu.
Deliberately small: the CLI owns every printable key."
  [["Workspace"
    ("P" "projects" valsi-projects)
    ("w" "switch project" valsi-project-switch)
    ("c" "project hub" valsi-hub)
    ("a" "artifact index" valsi-app-focus-artifacts)
    ("f" "focus agent" valsi-app-focus-agent)
    ("q" "leave" valsi-app-leave)]
   ["Agents"
    ("A" "all agents" valsi-agents)
    ("!" "next needing attention" valsi-agents-next-attention)
    ("j" "find any agent" valsi-agents-jump)
    ("b" "back to previous layout" valsi-agents-back)
    ("N" "new agent" valsi-agent-new)
    ("S" "switch agent" valsi-agent-switch)
    ("o" "open alongside" valsi-agents-split)
    ("s" "record task status" valsi-terminal-agent-set-status)
    ("k" "stop agent" valsi-terminal-agent-stop)]
   ["Input"
    ("E" "edit prompt" valsi-compose)
    ("i" "resume typing" valsi-terminal-agent-input)
    ("e" "send Escape" valsi-terminal-agent-escape)]])

(define-obsolete-function-alias 'valsi-terminal-agent-help
  'valsi-terminal-agent-menu "1.1")

(defun valsi-terminal-agent-input ()
  "Resume typing in this agent's Eat terminal, including under Meow."
  (interactive)
  (unless (and (derived-mode-p 'eat-mode) (bound-and-true-p eat-terminal))
    (user-error "No active Eat terminal"))
  (when (and (bound-and-true-p meow-mode)
             (not (bound-and-true-p meow-insert-mode))
             (fboundp 'meow-insert))
    (meow-insert))
  ;; Meow's Insert hook may already have selected an Eat input mode.
  (unless (or (bound-and-true-p eat--semi-char-mode)
              (bound-and-true-p eat--char-mode))
    (eat-semi-char-mode)))

(defun valsi-terminal-agent-escape ()
  "Send a literal Escape to the CLI, even when a modal editor owns ESC."
  (interactive)
  (valsi-terminal-agent-input)
  (eat-self-input 1 ?\e))

(defun valsi-terminal-agent--prepare-paste ()
  "Wait for the prompt's paste mode before sending the first paste.
Pasting into a newly spawned PTY can truncate a long line or echo it
before the CLI takes over.  Never queue a delayed send or retry a paste."
  (when (and valsi-terminal-agent--await-paste
             valsi-terminal-agent-paste-timeout
             ;; Eat 0.9.4 exposes no public predicate for this mode.
             (fboundp 'eat--t-term-bracketed-yank))
    (let ((buffer (current-buffer))
          (process (get-buffer-process (current-buffer)))
          (deadline (+ (float-time) valsi-terminal-agent-paste-timeout)))
      (while (and (eq buffer (current-buffer)) (process-live-p process) eat-terminal
                  (not (eat--t-term-bracketed-yank eat-terminal))
                  (< (float-time) deadline))
        (accept-process-output process 0.05))
      (unless (and (eq buffer (current-buffer)) (process-live-p process) eat-terminal
                   (eq process (get-buffer-process buffer))
                   (eat--t-term-bracketed-yank eat-terminal))
        (user-error "Agent not ready for paste, nothing sent.  Check its terminal"))
      (setq valsi-terminal-agent--await-paste nil))))

(defun valsi-terminal-agent-yank (&optional arg)
  "Yank into a ready agent terminal, passing ARG to Eat."
  (interactive "*P")
  (valsi-terminal-agent--prepare-paste)
  (eat-yank arg))

(defun valsi-terminal-agent-paste (event)
  "Forward terminal paste EVENT to Eat once the agent is ready."
  (interactive "e")
  (valsi-terminal-agent--prepare-paste)
  (eat-xterm-paste event))

(defun valsi-terminal-agent-current ()
  "Return the instance associated with the current terminal, if any."
  (seq-find (lambda (instance)
              (eq (current-buffer) (valsi-terminal-agent-instance-buffer instance)))
            (valsi-terminal-agent-list)))

(defun valsi-terminal-agent-show (instance)
  "Select live INSTANCE, reusing an existing window in this frame."
  (unless (valsi-terminal-agent--current-live-p instance)
    (user-error "Agent %s is no longer running"
                (valsi-terminal-agent-instance-name instance)))
  (let ((buffer (valsi-terminal-agent-instance-buffer instance)))
    (if-let* ((visible (get-buffer-window buffer)))
        (select-window visible)
      (when (or (window-dedicated-p) (window-parameter nil 'window-side))
        (select-window (or (get-mru-window nil nil nil t)
                           (user-error "No ordinary window available"))))
      (switch-to-buffer buffer))
    (when (and valsi-terminal-agent-auto-input (derived-mode-p 'eat-mode))
      (valsi-terminal-agent-input)))
  ;; A visit acknowledges only a completed turn.  Opening a question
  ;; never answers it, grants permission or changes a task.
  (when (and (memq (valsi-terminal-agent-instance-status instance) '(done error))
             (not (valsi-terminal-agent-instance-seen instance)))
    (setf (valsi-terminal-agent-instance-seen instance) t)
    (run-hooks 'valsi-terminal-agent-change-hook))
  (run-hook-with-args 'valsi-terminal-agent-focus-hook instance)
  instance)

(defun valsi-terminal-agent--receive-status (instance &rest args)
  "Accept one known Eat status in ARGS inside INSTANCE's own buffer.
Treat terminal messages as advisory.  They can only update this
instance's display, never trigger actions or insert arbitrary text."
  (let ((status (pcase args
                  ('("idle") 'idle)
                  ('("working") 'working)
                  ('("blocked") 'blocked)
                  ('("done") 'done))))
    (when (and status
               (eq (current-buffer) (valsi-terminal-agent-instance-buffer instance))
               (valsi-terminal-agent--current-live-p instance))
      (valsi-terminal-agent-report-status instance status))))

(defun valsi-terminal-agent--last-search (needle string)
  "Return the index of the last occurrence of NEEDLE in STRING, or nil."
  (let ((step (length needle))
        (pos (string-search needle string))
        last)
    (while pos
      (setq last pos
            pos (string-search needle string (+ pos step))))
    last))

(defun valsi-terminal-agent--update-sync-output (output)
  "Update DEC mode 2026 synchronized output tracking for OUTPUT."
  (let* ((len (length output))
         (tail valsi-terminal-agent--sync-tail)
         (bridge (unless (string-empty-p tail)
                   (concat tail (substring output 0 (min 7 len)))))
         (bh (and bridge (valsi-terminal-agent--last-search "\e[?2026h" bridge)))
         (bl (and bridge (valsi-terminal-agent--last-search "\e[?2026l" bridge)))
         (oh (valsi-terminal-agent--last-search "\e[?2026h" output))
         (ol (valsi-terminal-agent--last-search "\e[?2026l" output)))
    (cond
     ((or oh ol)
      (setq valsi-terminal-agent--sync-output
            (and oh (or (null ol) (> oh ol)))))
     ((or bh bl)
      (setq valsi-terminal-agent--sync-output
            (and bh (or (null bl) (> bh bl))))))
    (let ((esc (and (> len 0)
                    (string-search "\e" output (max 0 (- len 7))))))
      (setq valsi-terminal-agent--sync-tail
            (if esc (substring output esc) "")))))

(defun valsi-terminal-agent--line-offset (beg pos)
  "Return the number of newlines between BEG and POS without regexps."
  (if (<= pos beg)
      0
    (- (count-lines beg pos)
       (if (save-excursion (goto-char pos) (bolp)) 0 1))))

(defun valsi-terminal-agent--synchronize-scroll (windows)
  "Synchronize point and scroll for WINDOWS, skipping redundant recenters."
  (when (bound-and-true-p eat-terminal)
    (let* ((cursor (eat-term-display-cursor eat-terminal))
           (disp-beg (marker-position (eat-term-display-beginning eat-terminal)))
           (term-end (eat-term-end eat-terminal))
           (term-height (cdr (eat-term-size eat-terminal))))
      (dolist (window windows)
        (if (eq window 'buffer)
            (unless (= (point) cursor) (goto-char cursor))
          (when (window-live-p window)
            (unless (= (window-point window) cursor)
              (set-window-point window cursor))
            (let* ((win-px (window-body-height window t))
                   (win-w (window-body-width window t))
                   (win-start (window-start window))
                   (cached (assq window valsi-terminal-agent--scroll-cache))
                   (entry (cdr cached)))
              (unless (and entry
                           (<= term-height (window-body-height window))
                           (<= disp-beg cursor)
                           (<= cursor term-end)
                           (= (car entry) disp-beg)
                           (= (nth 1 entry) term-height)
                           (= (nth 2 entry) win-px)
                           (= (nth 3 entry) win-w)
                           (= (nth 4 entry) win-start))
                (with-selected-window window
                  (recenter
                   (- (valsi-terminal-agent--line-offset disp-beg cursor)
                      term-height
                      (max 0 (- (floor (window-screen-lines)) term-height)))))
                (let ((new-entry (list disp-beg term-height win-px win-w
                                       (window-start window))))
                  (if cached
                      (setcdr cached new-entry)
                    (push (cons window new-entry)
                          valsi-terminal-agent--scroll-cache))))))))
      ;; Drop dead windows from the cache if it ever grows.
      (when (nthcdr 4 valsi-terminal-agent--scroll-cache)
        (setq valsi-terminal-agent--scroll-cache
              (cl-delete-if-not (lambda (cell) (window-live-p (car cell)))
                                valsi-terminal-agent--scroll-cache))))))

(defun valsi-terminal-agent--send-input (terminal input)
  "Send INPUT to TERMINAL's process without polling on single-chunk writes."
  (when-let* ((proc (eat-term-parameter terminal 'eat--process)))
    (let ((len (length input))
          (chunk (or (bound-and-true-p eat-input-chunk-size) 1024)))
      (if (<= len chunk)
          (process-send-string proc input)
        (let ((i 0))
          (while (< i len)
            (let ((j (min (+ i chunk) len)))
              (process-send-string proc (substring input i j))
              (when (< j len)
                (accept-process-output))
              (setq i j))))))))

(defun valsi-terminal-agent--set-cursor (terminal state)
  "Apply cursor STATE to TERMINAL only when it actually changed."
  (unless (and (eq state valsi-terminal-agent--cursor-state)
               (boundp 'eat--cursor-blink-type)
               (equal cursor-type (car eat--cursor-blink-type)))
    (setq valsi-terminal-agent--cursor-state state)
    (eat--set-cursor terminal state)))

(defun valsi-terminal-agent--process-output-queue (buffer)
  "Process Eat's pending output queue in BUFFER with incremental property work."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when (bound-and-true-p eat-terminal)
        (let ((inhibit-quit t)
              (sync-windows (eat--synchronize-scroll-windows))
              (eat--auto-line-mode-pending-toggles nil))
          (save-restriction
            (widen)
            (let ((inhibit-read-only t)
                  (inhibit-modification-hooks t)
                  (buffer-undo-list t)
                  (old-disp-beg (marker-position
                                 (eat-term-display-beginning eat-terminal))))
              (when eat--process-output-queue-timer
                (cancel-timer eat--process-output-queue-timer)
                (setq eat--process-output-queue-timer nil))
              (setq eat--output-queue-first-chunk-time nil
                    valsi-terminal-agent--sync-output nil)
              (while eat--pending-output-chunks
                (let ((queue eat--pending-output-chunks)
                      (eat--output-queue-first-chunk-time t))
                  (setq eat--pending-output-chunks nil)
                  (dolist (output (nreverse queue))
                    (eat-term-process-output eat-terminal output))))
              (eat-term-redisplay eat-terminal)
              (when (and eat-term-scrollback-size
                         (< eat-term-scrollback-size
                            (- (point) (point-min))))
                (let ((trim-end
                       (max (point-min)
                            (- (eat-term-display-beginning eat-terminal)
                               eat-term-scrollback-size))))
                  (when (> trim-end (point-min))
                    (setq old-disp-beg
                          (max (point-min)
                               (- old-disp-beg (- trim-end (point-min)))))
                    (delete-region (point-min) trim-end))))
              (let* ((term-beg (eat-term-beginning eat-terminal))
                     (term-end (eat-term-end eat-terminal))
                     (disp-beg (eat-term-display-beginning eat-terminal))
                     (state (cons (and (boundp 'eat--line-mode) eat--line-mode)
                                  (and (fboundp 'eat-term-in-alternative-display-p)
                                       (eat-term-in-alternative-display-p eat-terminal))))
                     (prop-beg (if (equal state valsi-terminal-agent--tagged-state)
                                   (max term-beg (min old-disp-beg disp-beg))
                                 (setq valsi-terminal-agent--tagged-state state)
                                 term-beg)))
                (when (< prop-beg term-end)
                  (add-text-properties
                   prop-beg term-end
                   (if (car state)
                       '(read-only t field eat-terminal
                                   front-sticky t rear-nonsticky t)
                     '(read-only t field eat-terminal)))))))
          (when (fboundp 'eat--line-mode-do-toggles)
            (eat--line-mode-do-toggles))
          (funcall eat--synchronize-scroll-function sync-windows))
        (run-hooks 'eat-update-hook)))))

(defun valsi-terminal-agent--eat-filter (process output)
  "Coalesce PROCESS OUTPUT with low interactive latency and mode 2026 framing."
  (when (buffer-live-p (process-buffer process))
    (with-current-buffer (process-buffer process)
      (when eat--process-output-queue-timer
        (cancel-timer eat--process-output-queue-timer)
        (setq eat--process-output-queue-timer nil))
      (when eat--shell-prompt-annotation-correction-timer
        (cancel-timer eat--shell-prompt-annotation-correction-timer)
        (setq eat--shell-prompt-annotation-correction-timer nil))
      (unless eat--output-queue-first-chunk-time
        (setq eat--output-queue-first-chunk-time (current-time)))
      (valsi-terminal-agent--update-sync-output output)
      (push output eat--pending-output-chunks)
      (unless (eq eat--output-queue-first-chunk-time t)
        (let ((time-left
               (- eat-maximum-latency
                  (float-time
                   (time-subtract nil eat--output-queue-first-chunk-time)))))
          (if (<= time-left 0)
              (valsi-terminal-agent--process-output-queue (current-buffer))
            (let ((delay (if valsi-terminal-agent--sync-output
                             time-left
                           (min time-left eat-minimum-latency))))
              (if (<= delay 0)
                  (valsi-terminal-agent--process-output-queue (current-buffer))
                (setq eat--process-output-queue-timer
                      (run-with-timer
                       delay nil
                       #'valsi-terminal-agent--process-output-queue
                       (current-buffer)))))))))))

(defun valsi-terminal-agent--tune-eat ()
  "Configure low-latency interactive I/O and display for a Valsi Eat buffer."
  (when (and (derived-mode-p 'eat-mode) (bound-and-true-p eat-terminal))
    (setq-local bidi-inhibit-bpa t
                global-hl-line-mode nil
                show-paren-mode nil
                eat-minimum-latency valsi-terminal-agent-minimum-latency
                eat-enable-shell-prompt-annotation nil
                eat--synchronize-scroll-function
                #'valsi-terminal-agent--synchronize-scroll)
    (when (bound-and-true-p hl-line-mode)
      (hl-line-mode -1))
    (when (fboundp 'show-paren-local-mode)
      (show-paren-local-mode -1))
    (when (fboundp 'eat-term-set-parameter)
      (eat-term-set-parameter eat-terminal 'input-function
                              #'valsi-terminal-agent--send-input)
      (when (fboundp 'eat--set-cursor)
        (eat-term-set-parameter eat-terminal 'set-cursor-function
                                #'valsi-terminal-agent--set-cursor)))
    (when-let* ((process (get-buffer-process (current-buffer)))
                ((eq (process-filter process) #'eat--filter)))
      (set-process-filter process #'valsi-terminal-agent--eat-filter))))

(defun valsi-terminal-agent--color-environment (environment)
  "Return ENVIRONMENT announcing 24-bit color when Eat provides it.
Eat sets TERM to eat-truecolor but leaves COLORTERM unset, which most
programs, Pi included, read instead.  They then fall back to 256 colors
and map theme colors to the nearest palette entry, turning Pi's dark
blue input background cyan.  An explicit COLORTERM is kept."
  (let ((term (and (boundp 'eat-term-name)
                   (if (functionp eat-term-name)
                       (funcall eat-term-name)
                     eat-term-name))))
    (if (and (stringp term)
             (string-match-p "truecolor\\|direct" term)
             (not (getenv "COLORTERM")))
        (cons "COLORTERM=truecolor" environment)
      environment)))

(defun valsi-terminal-agent--start (root name backend)
  "Start and return agent NAME using BACKEND at ROOT."
  (when (and (file-remote-p root)
             (not (member (file-remote-p root 'method) '("ssh" "sshx"))))
    (user-error "Remote terminals require an ssh or sshx project"))
  (setq root (valsi-project-canonical-root root))
  (when (valsi-terminal-agent-get root name)
    (user-error "Agent %s is already running in this project" name))
  (valsi-terminal-agent--eat)
  (let* ((default-directory root)
         (decl (cdr (valsi-terminal-agent--backend backend)))
         (decl (if (eq backend 'custom)
                   (valsi-terminal-agent--custom-command)
                 decl))
         (program (valsi-terminal-agent--ensure-program
                   (plist-get decl :program) backend))
         (extension (and (eq backend 'pi) (not (file-remote-p root))
                         (valsi-terminal-agent--pi-extension)))
         (arguments
          (valsi-terminal-agent--command-arguments
           backend (copy-sequence (plist-get decl :arguments)) root name))
         (project-name (valsi-project-label root))
         (terminal-name (format "Valsi Agent: %s · %s" project-name name))
         (process-environment (if extension
                                  (cons "VALSI_EAT_STATUS=1" process-environment)
                                process-environment))
         (process-environment
          (if (and (eq backend 'pi)
                   valsi-terminal-agent-pi-hardware-cursor
                   (not (getenv "PI_HARDWARE_CURSOR")))
              (cons "PI_HARDWARE_CURSOR=1" process-environment)
            process-environment))
         (process-environment
          (valsi-terminal-agent--color-environment process-environment))
         ;; Eat uses the target buffer's directory for make-process with
         ;; :file-handler t.  A stopped terminal may have changed directory.
         (old (get-buffer (concat "*" terminal-name "*")))
         (_ (when old
              (when (process-live-p (get-buffer-process old))
                (user-error "Terminal buffer %s is already in use" terminal-name))
              (with-current-buffer old (setq-local default-directory root))))
         (buffer
          (let ((eat-enable-shell-prompt-annotation nil))
            (apply (symbol-function 'eat-make)
                   terminal-name program nil arguments)))
         (instance
          (valsi-terminal-agent-instance-create
           :name name
           :backend backend
           :capability (if (and (eq backend 'pi) (null extension))
                           'terminal
                         (plist-get decl :capability))
           :task nil
           :root root
           :worktree root
           :buffer buffer)))
    (with-current-buffer buffer
      (setq-local default-directory root)
      (setq-local valsi-project-root root)
      (setq-local valsi-terminal-agent--await-paste
                  (and (derived-mode-p 'eat-mode) (memq backend '(pi claude codex))))
      (valsi-terminal-agent--tune-eat)
      (when (and extension (boundp 'eat-message-handler-alist))
        (setq-local eat-message-handler-alist
                    (cons (cons "valsi-status"
                                (apply-partially #'valsi-terminal-agent--receive-status
                                                 instance))
                          eat-message-handler-alist)))
      (setq valsi-terminal-agent--short-label
            (valsi-terminal-agent--header-label root (valsi-project-roots)))
      (setq-local header-line-format
                  `("" (:eval (or (and (fboundp 'valsi-agents-header-indicator)
                                       (valsi-agents-header-indicator))
                                  (valsi-view-title)))
                    ,(propertize "· AGENT · " 'face 'valsi-section-face)
                    ,(string-replace "%" "%%" name)
                    " · "
                    ,(symbol-name backend)
                    " · "
                    ;; Strings in mode-line constructs expand %-sequences.
                    (valsi-show-metadata ,(string-replace "%" "%%" project-name)
                                         (:eval valsi-terminal-agent--short-label))
                    (valsi-show-key-hints ,valsi-terminal-agent--header-hint)))
      (valsi-terminal-agent-mode 1)
      (add-hook 'kill-buffer-hook #'valsi-terminal-agent--changed nil t))
    (puthash (valsi-terminal-agent--key root name)
             instance valsi-terminal-agent--instances)
    (valsi-project-register root)
    (when-let* ((process (get-buffer-process buffer)))
      (when (and valsi-terminal-agent-auto-status (not extension))
        (valsi-status-watch
         process
         (lambda (status detail)
           (when (and (eq process (get-buffer-process buffer))
                      (valsi-terminal-agent--current-live-p instance)
                      (not (and (eq status (valsi-terminal-agent-instance-status instance))
                                (equal detail (valsi-terminal-agent-instance-detail instance)))))
             (valsi-terminal-agent-report-status instance status detail)))))
      (add-function :after (process-sentinel process) #'valsi-terminal-agent--changed))
    (run-hooks 'valsi-terminal-agent-change-hook)
    instance))

(defun valsi-terminal-agent-get (&optional root name)
  "Return live agent instance for ROOT and NAME, or nil."
  (let* ((root (or root (valsi-terminal-agent-project-root)))
         (name (or name "primary"))
         (instance
          (gethash (valsi-terminal-agent--key root name)
                   valsi-terminal-agent--instances)))
    (and instance (valsi-terminal-agent--live-p instance) instance)))

(defun valsi-terminal-agent-list (&optional root)
  "Return registered agent instances, optionally limited to ROOT."
  (let ((root (and root (if (file-remote-p root) root
                          (valsi-project-canonical-root root))))
        result)
    (maphash
     (lambda (_key instance)
       (when (or (null root)
                 (equal root (valsi-terminal-agent-instance-root instance)))
         (push instance result)))
     valsi-terminal-agent--instances)
    (nreverse result)))

(defun valsi-terminal-agent--read-backend ()
  "Read one configured terminal backend."
  (intern
   (completing-read
    "Agent backend: "
    (mapcar (lambda (entry) (symbol-name (car entry)))
            valsi-agent-terminal-backends)
    nil t nil nil (symbol-name valsi-agent-terminal-backend))))

(defun valsi-terminal-agent--check-name (name)
  "Return agent NAME without surrounding whitespace.
Signal a user error when nothing remains."
  (let ((name (string-trim (or name ""))))
    (when (or (string-empty-p name) (string-match-p "[[:cntrl:]]" name))
      (user-error "Enter a nonempty agent name without control characters"))
    name))

(defun valsi-terminal-agent--read-name (root &optional prompt new)
  "Read an agent name at ROOT, using PROMPT when supplied.
When NEW is non-nil the name is for a new agent: only stopped agents are
offered for reuse and no running name is proposed as the default."
  (let* ((instances (valsi-terminal-agent-list root))
         (names
          (mapcar #'valsi-terminal-agent-instance-name
                  (if new
                      (seq-remove #'valsi-terminal-agent--live-p instances)
                    instances))))
    (valsi-terminal-agent--check-name
     (completing-read (or prompt "Agent name: ") names nil nil nil nil
                      (if (and (not new) (member "primary" names)) "primary" nil)))))

(defun valsi-terminal-agent--choose (prompt &optional instances)
  "Read a live agent with PROMPT from INSTANCES or the current project."
  (let* ((agents (or instances
                     (seq-filter #'valsi-terminal-agent--live-p
                                 (valsi-terminal-agent-list
                                  (valsi-terminal-agent-project-root)))))
         (choices (mapcar (lambda (agent)
                            (cons (valsi-terminal-agent-instance-name agent) agent))
                          agents)))
    (unless choices (user-error "No live Valsi agents in this project"))
    (let ((agent (cdr (assoc (completing-read prompt choices nil t) choices))))
      (unless (valsi-terminal-agent--current-live-p agent)
        (user-error "Selected agent is no longer running"))
      agent)))

(defun valsi-terminal-agent--target (&optional name)
  "Return the current project's live target agent, optionally named NAME.
An explicit NAME that is not running is a user error; the fallbacks apply
only when no NAME is requested."
  (let* ((root (valsi-terminal-agent-project-root))
         (instances
          (seq-filter #'valsi-terminal-agent--live-p
                      (valsi-terminal-agent-list root))))
    (if name
        (or (valsi-terminal-agent-get root name)
            (user-error "Agent %s is not running" name))
      (or (and (= (length instances) 1) (car instances))
          (and instances
               (valsi-terminal-agent--choose "Insert into agent: " instances))
          (valsi-terminal-agent--start root "primary" valsi-agent-terminal-backend)))))

(defun valsi-terminal-agent-paste-prompt (instance text)
  "Paste TEXT verbatim once into live INSTANCE without pressing Return.
Require bracketed paste for newlines and tabs.  Refuse control characters
that could end the paste or act as terminal commands."
  (when (string-match-p "[\0-\10\13-\37\177-\237]" text)
    (user-error "Prompt contains a terminal control character"))
  (when (eq 'blocked (valsi-terminal-agent-instance-status instance))
    (user-error "Agent needs input, answer the question before handing off"))
  (valsi-terminal-agent-show instance)
  (unless (bound-and-true-p eat-terminal)
    (user-error "Agent buffer is not an active Eat terminal"))
  (let ((terminal eat-terminal)
        (process (get-buffer-process (current-buffer))))
    (valsi-terminal-agent--prepare-paste)
    ;; Waiting can run process filters, sentinels and window hooks.
    (unless (and (eq (current-buffer) (valsi-terminal-agent-instance-buffer instance))
                 (eq process (get-buffer-process (current-buffer)))
                 (eq terminal eat-terminal)
                 (valsi-terminal-agent--current-live-p instance))
      (user-error "Agent changed while preparing the paste"))
    (when (eq 'blocked (valsi-terminal-agent-instance-status instance))
      (user-error "Agent needs input, answer the question before handing off"))
    (when (and (string-match-p "[\n\t]" text)
               (not (and (fboundp 'eat--t-term-bracketed-yank)
                         (eat--t-term-bracketed-yank terminal))))
      (user-error "Multiline prompts and tabs require bracketed paste"))
    (eat-term-send-string-as-yank eat-terminal (list text))
    instance))

(defun valsi-terminal-agent-insert (text &optional name task)
  "Paste TEXT without submitting, optionally associating TASK with NAME.
Choose between multiple live terminals when NAME is omitted."
  (let ((instance (valsi-terminal-agent--target name)))
    ;; Artifact handoffs remain single-line even on a plain terminal.
    (valsi-terminal-agent-paste-prompt
     instance (string-trim (replace-regexp-in-string "[[:cntrl:]]+" "  " text)))
    (when task
      (setf (valsi-terminal-agent-instance-task instance) task)
      (run-hooks 'valsi-terminal-agent-change-hook))
    instance))

;;;###autoload
(defun valsi-agent (&optional name backend)
  "Open or start project terminal agent NAME using BACKEND.
NAME defaults to \"primary\" and BACKEND to
`valsi-agent-terminal-backend'.  The CLI runs directly inside Eat."
  (interactive
   (if current-prefix-arg
       (let ((root (valsi-terminal-agent-project-root)))
         (list (valsi-terminal-agent--read-name root)
               (valsi-terminal-agent--read-backend)))
     (list nil nil)))
  (let* ((root (valsi-terminal-agent-project-root))
         (name (if name (valsi-terminal-agent--check-name name) "primary"))
         (backend (or backend valsi-agent-terminal-backend))
         (instance (or (valsi-terminal-agent-get root name)
                       (valsi-terminal-agent--start root name backend))))
    (valsi-terminal-agent-show instance)))

;;;###autoload
(defun valsi-agent-new (name backend)
  "Start a new named terminal agent NAME using BACKEND."
  (interactive
   (let ((root (valsi-terminal-agent-project-root)))
     (list (valsi-terminal-agent--read-name root "New agent name: " t)
           (valsi-terminal-agent--read-backend))))
  (let ((root (valsi-terminal-agent-project-root))
        (name (valsi-terminal-agent--check-name name)))
    (when (valsi-terminal-agent-get root name)
      (user-error "Agent %s is already running in this project" name))
    (valsi-agent name backend)))

;;;###autoload
(defun valsi-agent-switch ()
  "Select and focus a live terminal agent in the current project."
  (interactive)
  (valsi-terminal-agent-show (valsi-terminal-agent--choose "Switch to agent: ")))

(defun valsi-terminal-agent-focus ()
  "Show this agent or the project's primary terminal as the only window."
  (interactive)
  (if-let* ((current (valsi-terminal-agent-current)))
      (valsi-terminal-agent-show current)
    (valsi-agent))
  (delete-other-windows))

(defun valsi-terminal-agent--read-registered (root prompt)
  "Read the name of a registered agent at ROOT, running or stopped, with PROMPT.
The current terminal's agent, else \"primary\", is the default."
  (let* ((instances (valsi-terminal-agent-list root))
         (names (mapcar #'valsi-terminal-agent-instance-name instances))
         (current (seq-find (lambda (instance)
                              (eq (current-buffer)
                                  (valsi-terminal-agent-instance-buffer instance)))
                            instances)))
    (unless names (user-error "No Valsi agents in this project"))
    (completing-read prompt names nil t nil nil
                     (cond (current (valsi-terminal-agent-instance-name current))
                           ((member "primary" names) "primary")))))

;;;###autoload
(defun valsi-terminal-agent-stop (&optional name root)
  "Stop project agent NAME after confirmation.
A stopped agent is dismissed from the project.  NAME defaults to
\"primary\" and ROOT to the current project.  Interactively, read NAME
among the project's running and stopped agents."
  (interactive
   (list (valsi-terminal-agent--read-registered
          (valsi-terminal-agent-project-root) "Stop agent: ")))
  (let* ((root (or root (valsi-terminal-agent-project-root)))
         (name (or name "primary"))
         (key (valsi-terminal-agent--key root name))
         (instance (gethash key valsi-terminal-agent--instances)))
    (unless instance (user-error "No Valsi agent named %s" name))
    (when (yes-or-no-p (format "%s agent %s in %s? "
                               (if (valsi-terminal-agent--live-p instance)
                                   "Stop" "Dismiss")
                               name (valsi-project-label root)))
      (unless (eq instance (gethash key valsi-terminal-agent--instances))
        (user-error "Agent %s changed during confirmation" name))
      (when-let* ((buffer (valsi-terminal-agent-instance-buffer instance)))
        (when-let* ((process (get-buffer-process buffer)))
          (delete-process process))
        (when (buffer-live-p buffer) (kill-buffer buffer)))
      (remhash key valsi-terminal-agent--instances)
      (run-hooks 'valsi-terminal-agent-change-hook))))

(provide 'valsi-terminal-agent)
;;; valsi-terminal-agent.el ends here
