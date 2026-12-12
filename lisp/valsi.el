;;; valsi.el --- Grammar-aware views for agent artifacts -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Samuel Schmidt
;; Author: Samuel Schmidt <schmidt.l.samuel@gmail.com>
;; Version: 1.0.0
;; Package-Requires: ((emacs "29.1"))
;; Keywords: convenience, docs, tools
;; SPDX-License-Identifier: GPL-3.0-or-later
;; URL: https://github.com/9s-l-s9/valsi

;;; Commentary:

;; Valsi is the reference client of the Agent Artifact Protocol (AAP): it gives
;; agent-facing markdown files -- plan/tasks, instruction (AGENTS/CLAUDE),
;; prompt-files (SKILL), and memory -- grammar-aware views, dedicated
;; dashboards, and per-artifact keybindings, while every file on disk stays
;; ordinary, diffable markdown.
;;
;; This is the CLIENT.  The model + parse + grammar plugins live behind the
;; registry (the server model); here it runs in-process (the drop-in transport
;; the plan permits).  Enable `valsi-artifact-minor-mode' in any markdown buffer
;; -- or turn on `valsi-global-mode' to auto-enable wherever a grammar matches.
;;
;; The buffer stays plain markdown: `valsi-artifact-minor-mode' only layers
;; font-lock + a keymap on top (the minor-mode / liveness invariant).
;;
;; Optional dependencies (soft-required, never installed by this package):
;; markdown-mode for the usual markdown editing on top of the views, and Eat
;; (>= 0.9.4) for `valsi-agent' terminals.  The Package-Requires header above
;; is the single source of truth for the hard dependency set; README, the
;; manual, and the Guix package defer to it and `make verify-meta' checks
;; that the version and URL they repeat agree with it.

;;; Code:

(require 'cl-lib)
(require 'valsi-node)
(require 'valsi-parse)
(require 'valsi-registry)
(require 'valsi-proto)
(require 'valsi-view)
(require 'valsi-graph)
(require 'valsi-plan)
(require 'valsi-instruction)
(require 'valsi-promptfile)
(require 'valsi-memory)
(require 'valsi-changelog)
(require 'valsi-decision)
(require 'valsi-overview)
(require 'valsi-plan-review)
(require 'valsi-plan-agent)
(require 'valsi-terminal-agent)
(require 'valsi-agents)
(require 'valsi-comments)
(require 'valsi-app)
(require 'transient)

(declare-function outline-toggle-children "outline")
(declare-function outline-on-heading-p "outline" (&optional invisible-ok))

;;;; Initialization: register the bundled grammars

(defvar valsi--initialized nil
  "Non-nil once the bundled grammars are registered.")

;;;###autoload
(defun valsi-init ()
  "Register the generic grammar and all bundled artifact grammar plugins."
  (valsi-registry-register-bundled)
  (setq valsi--initialized t))

;;;; The connection (the transport seam)

;; In-process, the "connection" is the proto server itself: `valsi--request'
;; calls `valsi-proto-request' directly, passing elisp values (the plan's "same
;; JSON types, no stdio" transport).  To move the server out-of-process, swap
;; only this function for a `jsonrpc.el' call and (de)serialize with
;; `valsi-node-to-plist' / `valsi-node-from-plist' at the wire -- nothing else in
;; the client changes.

(defun valsi--request (method params)
  "Send AAP request METHOD with PARAMS to the server, returning the response."
  (valsi-proto-request method params))

;;;; Buffer-local model state (the client's view of the server model)

(defvar-local valsi--grammar nil
  "The grammar id the server resolved for the current buffer's document.")

(defvar-local valsi--tree nil
  "Cached tree (root `valsi-node') for the current buffer, in BUFFER coordinates.
Nil means stale; `valsi-tree' refetches it from the server via the proto layer.")

(defvar-local valsi--capabilities nil
  "Advertised action symbols for the current document (the degradation ladder).")

(defvar-local valsi--synced-version nil
  "Text tick and grammar revision last synchronized with the server.")

(defvar-local valsi--open-uri nil
  "The uri this buffer's document is open under on the server, or nil.")

(defvar valsi--interaction-state)
(defvar valsi--original-read-only)
(defvar valsi-artifact-minor-mode)

(defvar-local valsi--font-lock-key nil
  "The grammar id and registry generation whose keywords are installed.")

(defcustom valsi-idle-delay 0.15
  "Idle seconds before updating semantic context after an artifact edit."
  :type 'number
  :group 'valsi)

(defvar-local valsi--refresh-timer nil
  "Pending idle refresh of this artifact's semantic context.")

(defun valsi--version ()
  "Return the current widened document's text and grammar revision."
  (list (buffer-chars-modified-tick) valsi-registry-generation (valsi--uri)))

(defun valsi--uri ()
  "Return the document uri for the current buffer."
  (or buffer-file-name (buffer-name)))

(defun valsi--close-document ()
  "Send artifact/didClose for the uri this buffer's document is open under."
  (when valsi--open-uri
    (valsi--request 'artifact/didClose (list :uri valsi--open-uri))
    (setq valsi--open-uri nil)))

(defun valsi--forget-cloned-document ()
  "Detach a cloned buffer from the document of the buffer it was cloned from.
`clone-indirect-buffer' and `clone-buffer' copy every buffer-local
variable, so without this the clone would close its origin's document on
its first edit or when it is killed.  The clone opens its own on demand."
  (setq valsi--open-uri nil
        valsi--synced-version nil
        valsi--tree nil
        ;; The copied timer refreshes the origin buffer, which owns it.
        valsi--refresh-timer nil))

(defun valsi--sync (&optional open)
  "Push the buffer's content to the server (didChange, or didOpen when OPEN).
Records the resolved grammar + capabilities.  Marks the local tree stale."
  (unless valsi--initialized (valsi-init))
  ;; `rename-buffer' or `write-file' moved the document: close the old uri.
  (unless (equal valsi--open-uri (valsi--uri))
    (valsi--close-document)
    (setq open t))
  (let ((resp (save-restriction
                (widen)
                (valsi--request
                 (if open 'artifact/didOpen 'artifact/didChange)
                 (list :uri (valsi--uri)
                       :text (buffer-substring-no-properties
                              (point-min) (point-max)))))))
    (setq valsi--open-uri (valsi--uri))
    (setq valsi--grammar (plist-get resp :grammar))
    (setq valsi--capabilities (plist-get resp :capabilities))
    (setq valsi--tree nil)
    (setq valsi--synced-version (valsi--version))
    ;; Re-detection or a grammar reload changes which keywords apply.
    (when (and valsi-artifact-minor-mode
               (not (equal valsi--font-lock-key
                           (list valsi--grammar valsi-registry-generation))))
      (valsi--install-font-lock))
    resp))

(defun valsi-tree ()
  "Return the current buffer's tree in buffer coordinates, fetching if stale.
The server holds the model in document offsets; the client owns the single
offset->buffer-position translation here."
  (unless (equal valsi--synced-version (valsi--version))
    (valsi--sync (null valsi--grammar)))
  (or valsi--tree
      (progn
        (let ((sym (valsi--request 'artifact/symbols (list :uri (valsi--uri)))))
          (setq valsi--tree
                (when sym
                  ;; Deep-copy so shifting never mutates the server's tree, then
                  ;; translate document offsets to this buffer's positions.
                  (let ((local (valsi-node-deep-copy sym)))
                    (valsi-node-shift local 1)
                    local)))))))

;; Backwards-compatible accessor name used by earlier client code.
(defalias 'valsi-current-tree #'valsi-tree)

(defun valsi-refresh ()
  "Resync the buffer with the server and refetch its tree."
  (interactive)
  (valsi--sync (null valsi--grammar))
  (valsi-tree)
  (when (called-interactively-p 'interactive)
    (message "Valsi: %s grammar, %d nodes, caps: %s"
             valsi--grammar
             (if valsi--tree
                 (length (valsi-node-collect valsi--tree #'identity))
               0)
             valsi--capabilities))
  valsi--tree)

;;;; Generic action dispatch (client -> active grammar's command)

(defun valsi--dispatch (action)
  "Invoke the ACTION command advertised by the active grammar."
  (unless valsi--grammar (valsi-refresh))
  (let ((cmd (valsi-registry-command valsi--grammar action)))
    (if (and cmd (fboundp cmd))
        (let ((inhibit-read-only
               (or inhibit-read-only
                   (and (eq action 'toggle)
                        (eq valsi--interaction-state 'browse)
                        (not valsi--original-read-only)))))
          (call-interactively cmd))
      (message "Valsi: `%s' not supported by the %s grammar"
               action (or valsi--grammar 'generic)))))

(defvar execute-extended-command--last-typed)

(defun valsi--grammar-command-p (command)
  "Non-nil if COMMAND is advertised by the current buffer's grammar."
  (and valsi--grammar command (symbolp command)
       (rassq command (plist-get (valsi-registry-get valsi--grammar)
                                 :commands))))

(defun valsi--call-browse-editable (fn)
  "Call FN with Browse's own read-only lifted in the current buffer.
Browse makes the buffer read-only only to give letters their commands; a
grammar command run deliberately may still edit, as `valsi-toggle' does.
A buffer that was read-only before Valsi stays read-only."
  (let ((buffer (current-buffer)))
    (if (or (not (eq valsi--interaction-state 'browse))
            valsi--original-read-only
            (not buffer-read-only))
        (funcall fn)
      (unwind-protect
          (progn (setq buffer-read-only nil)
                 (funcall fn))
        (when (buffer-live-p buffer)
          (with-current-buffer buffer
            (when (eq valsi--interaction-state 'browse)
              (setq buffer-read-only t))))))))

(defun valsi-browse-execute-extended-command (prefixarg &optional
                                                         command-name typed)
  "Like `execute-extended-command', but grammar commands may edit in Browse.
Reading COMMAND-NAME, PREFIXARG and TYPED is unchanged.  When the command
is one the artifact's grammar advertises (for example
`valsi-decision-set-status'), the Browse state's read-only is lifted while
it runs, so it no longer prompts and then fails with `buffer-read-only'."
  (interactive
   (let ((execute-extended-command--last-typed nil))
     (list current-prefix-arg
           (read-extended-command)
           execute-extended-command--last-typed)))
  (let ((run (lambda ()
               (funcall-interactively #'execute-extended-command
                                      prefixarg command-name typed))))
    (if (valsi--grammar-command-p (intern-soft command-name))
        (valsi--call-browse-editable run)
      (funcall run))))

(defmacro valsi--defaction (name action doc)
  "Define command NAME dispatching ACTION to the active grammar, with DOC."
  `(defun ,name ()
     ,doc
     (interactive)
     (valsi--dispatch ',action)))

(valsi--defaction valsi-next next "Move to the next artifact element.")
(valsi--defaction valsi-previous prev "Move to the previous artifact element.")
(valsi--defaction valsi-goto goto "Jump to an element by id/name.")
(valsi--defaction valsi-toggle toggle "Toggle/cycle the element at point.")
(valsi--defaction valsi-info info "Echo info about the element at point.")
(valsi--defaction valsi-progress progress "Report progress for this artifact.")
(valsi--defaction valsi-occur occur-state "Occur over elements by state.")
(valsi--defaction valsi-next-actionable next-actionable
                 "Jump to the next actionable task.")
(valsi--defaction valsi-lint lint "Lint / validate this artifact.")
(valsi--defaction valsi-follow follow "Follow the reference at point.")
(valsi--defaction valsi-dashboard dashboard "Open this family's dashboard view.")
(valsi--defaction valsi-detect detect "Report the detected dialect.")

(defun valsi-describe-grammar ()
  "Describe the grammar owning this buffer and its advertised capabilities."
  (interactive)
  (unless valsi--grammar (valsi-refresh))
  (let ((d (valsi-registry-describe valsi--grammar)))
    (message "Valsi grammar: %s (%s, tier: %s) — caps: %s"
             (plist-get d :name) valsi--grammar
             (plist-get d :evidence) valsi--capabilities)))

;;;; Keymap

(defvar valsi-artifact-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c n h") #'valsi-help)
    (define-key map (kbd "<escape>") #'valsi-enter-browse)
    (define-key map (kbd "M-n") #'valsi-menu)
    (define-key map (kbd "C-c n n") #'valsi-next)
    (define-key map (kbd "C-c n p") #'valsi-previous)
    (define-key map (kbd "C-c n g") #'valsi-goto)
    (define-key map (kbd "C-c n t") #'valsi-toggle)
    (define-key map (kbd "C-c n i") #'valsi-info)
    (define-key map (kbd "C-c n %") #'valsi-progress)
    (define-key map (kbd "C-c n o") #'valsi-occur)
    (define-key map (kbd "C-c n a") #'valsi-next-actionable)
    (define-key map (kbd "C-c n l") #'valsi-lint)
    (define-key map (kbd "C-c n RET") #'valsi-follow)
    (define-key map (kbd "C-c n d") #'valsi-dashboard)
    (define-key map (kbd "C-c n D") #'valsi-detect)
    (define-key map (kbd "C-c n r") #'valsi-refresh)
    (define-key map (kbd "C-c n G") #'valsi-graph)
    (define-key map (kbd "C-c n c") #'valsi-hub)
    (define-key map (kbd "C-c n P") #'valsi-projects)
    (define-key map (kbd "C-c n A") #'valsi-agents)
    (define-key map (kbd "C-c n E") #'valsi-compose)
    (define-key map (kbd "C-c n !") #'valsi-agents-next-attention)
    (define-key map (kbd "C-c n w") #'valsi-project-switch)
    (define-key map (kbd "C-c n s") #'valsi-app-toggle-sidebar)
    (define-key map (kbd "C-c n @") #'valsi-app-handoff)
    (define-key map (kbd "C-c n ;") #'valsi-comment-add)
    (define-key map (kbd "C-c n C") #'valsi-comments)
    (define-key map (kbd "C-c n v") #'valsi-comment-voice)
    (define-key map (kbd "C-c n ?") #'valsi-describe-grammar)
    (define-key map (kbd "C-c n m") #'valsi-menu)
    map)
  "Keymap for `valsi-artifact-minor-mode'.")

(defvar-local valsi--interaction-state nil
  "Current artifact interaction state, either `browse' or `insert'.")
;; Survive the major-mode change mid `find-file': `buffer-read-only' does,
;; so the state describing who set it must as well.
(put 'valsi--interaction-state 'permanent-local t)

(defvar-local valsi--original-read-only nil
  "Read-only state before Valsi enabled in this buffer.")
(put 'valsi--original-read-only 'permanent-local t)

(defvar valsi-browse-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "H") #'valsi-help)
    (define-key map (kbd "n") #'valsi-next)
    (define-key map (kbd "p") #'valsi-previous)
    (define-key map (kbd "t") #'valsi-toggle)
    (define-key map (kbd "l") #'valsi-lint)
    (define-key map (kbd "G") #'valsi-goto)
    (define-key map (kbd "%") #'valsi-progress)
    (define-key map (kbd "o") #'valsi-occur)
    (define-key map (kbd "A") #'valsi-next-actionable)
    (define-key map (kbd "TAB") #'valsi-browse-toggle-fold)
    (define-key map (kbd "<tab>") #'valsi-browse-toggle-fold)
    (define-key map (kbd "RET") #'valsi-follow)
    (define-key map (kbd "i") #'valsi-enter-insert)
    (define-key map (kbd "<escape>") #'keyboard-quit)
    (define-key map (kbd "g") #'valsi-refresh)
    (define-key map (kbd "/") #'isearch-forward)
    (define-key map (kbd "?") #'valsi-menu)
    (define-key map (kbd "SPC") #'valsi-menu)
    (define-key map (kbd "M-n") #'valsi-menu)
    (define-key map (kbd "P") #'valsi-projects)
    (define-key map (kbd "w") #'valsi-project-switch)
    (define-key map (kbd "q") #'quit-window)
    (define-key map (kbd "c") #'valsi-hub)
    (define-key map (kbd "d") #'valsi-outline)
    (define-key map (kbd "s") #'valsi-app-toggle-sidebar)
    (define-key map (kbd "a") #'valsi-agent)
    (define-key map (kbd ";") #'valsi-comment-add)
    (define-key map (kbd "C") #'valsi-comments)
    (define-key map (kbd "v") #'valsi-comment-voice)
    (define-key map (kbd "@") #'valsi-app-handoff)
    (define-key map [remap execute-extended-command]
                #'valsi-browse-execute-extended-command)
    map)
  "Direct, modal bindings active while an artifact is in Browse state.")

(define-minor-mode valsi-browse-mode
  "Navigate a recognized artifact without editing its source."
  :init-value nil
  :lighter nil
  :keymap valsi-browse-mode-map)

(defun valsi-browse-toggle-fold ()
  "Toggle children of the heading at point, and never navigate."
  (interactive)
  (require 'outline)
  (save-excursion
    (beginning-of-line)
    (unless (outline-on-heading-p t)
      (user-error "No foldable heading at point"))
    (outline-toggle-children)))

(defvar valsi-enter-browse-hook nil
  "Hook run in the artifact buffer after it enters the Browse state.
Modal editing packages (meow, evil, ...) can synchronize their own state
here; it runs before the command rail is refreshed, so the rail reflects
the keymaps the hook leaves active.")

(defvar valsi-enter-insert-hook nil
  "Hook run in the artifact buffer after it enters the Insert state.
See `valsi-enter-browse-hook'.")

(defun valsi-enter-browse ()
  "Enter the read-only, semantic Browse state."
  (interactive)
  (unless valsi-artifact-minor-mode
    (user-error "This is not a recognized Valsi artifact"))
  (setq valsi--interaction-state 'browse)
  (valsi-browse-mode 1)
  (read-only-mode 1)
  (run-hooks 'valsi-enter-browse-hook)
  (when (fboundp 'valsi-app-show-command-rail)
    (valsi-app-show-command-rail (current-buffer)))
  (force-mode-line-update))

(defun valsi-enter-insert ()
  "Enter the ordinary editable Insert state."
  (interactive)
  (when valsi--original-read-only
    (user-error "This buffer was read-only before Valsi opened it"))
  (setq valsi--interaction-state 'insert)
  (valsi-browse-mode -1)
  (read-only-mode -1)
  (run-hooks 'valsi-enter-insert-hook)
  (when (fboundp 'valsi-app-show-command-rail)
    (valsi-app-show-command-rail (current-buffer)))
  (force-mode-line-update))

;;;; Header line

(defun valsi--header-line ()
  "Return the header-line string for the current artifact buffer."
  (concat
   (or (valsi-agents-header-indicator)
       (valsi-view-title))
   (when valsi-show-metadata
     (let ((d (and valsi--grammar (valsi-registry-describe valsi--grammar))))
       (propertize (format "%s " (or (plist-get d :name) "generic")) 'face 'valsi-section-face)))
   (let ((editing (eq valsi--interaction-state 'insert)))
     (concat (propertize (if editing "· INSERT" "· BROWSE") 'face 'valsi-section-face)
             (when valsi-show-key-hints
               (propertize (if editing " · ESC browse · C-c n h keys"
                             " · i edit · H keys")
                           'face 'valsi-state-face))))))

;;;; Minor mode

(defconst valsi--header-line-format '(:eval (valsi--header-line))
  "The `header-line-format' Valsi installs in artifact buffers.")

(defvar-local valsi--saved-header-line nil
  "The header line before Valsi enabled, as (LOCALP . VALUE), or nil.")

(defun valsi--install-font-lock ()
  "Install the active grammar's font-lock keywords."
  (let* ((spec (valsi-registry-get valsi--grammar))
         (kw (plist-get spec :font-lock)))
    (setq valsi--font-lock-key (list valsi--grammar valsi-registry-generation))
    (valsi-view-set-font-lock
     (if (functionp kw) (funcall kw (current-buffer)) kw))))

(defun valsi--grammar-registered (id)
  "Reinstall font-lock in every artifact buffer showing grammar ID.
Runs on `valsi-registry-hook', so a (re)registered grammar's keywords take
effect in open buffers immediately.  Re-detection follows on the next sync."
  (dolist (buffer (buffer-list))
    (with-current-buffer buffer
      (when (and valsi-artifact-minor-mode (eq valsi--grammar id))
        (valsi--install-font-lock)))))

(add-hook 'valsi-registry-hook #'valsi--grammar-registered)

(defun valsi--update-sidebar-context ()
  "Keep the visible project sidebar contextual to the selected artifact."
  (when (and valsi-app-auto-sidebar
             buffer-file-name
             ;; Keep the last context visible during a burst of typing.  The
             ;; idle refresh replaces it once the edited tree is available.
             valsi--tree
             (eq (window-buffer (selected-window)) (current-buffer)))
    (let ((source (current-buffer))
          (sidebar valsi-app--sidebar-buffer))
      (when (and (buffer-live-p sidebar) (get-buffer-window sidebar t))
        (let ((signature (valsi-app-context-signature source)))
          (with-current-buffer sidebar
            (unless (equal valsi-app--context-signature signature)
              (setq valsi-app--source-buffer source
                    valsi-app--context-signature signature)
              (valsi-app--render))))))))

;;;###autoload
(define-minor-mode valsi-artifact-minor-mode
  "Grammar-aware views + keybindings for agent artifacts.
The underlying file stays ordinary markdown; this only layers font-lock and
a keymap (\\{valsi-artifact-mode-map})."
  :lighter " Valsi"
  :keymap valsi-artifact-mode-map
  (if valsi-artifact-minor-mode
      (progn
        ;; The globalized mode can enable twice on one `find-file'; only a
        ;; fresh enable may capture the pre-Valsi read-only state.
        (unless valsi--interaction-state
          (setq valsi--original-read-only buffer-read-only))
        (unless valsi--initialized (valsi-init))
        (valsi--sync t)                  ; artifact/didOpen
        (valsi-tree)                     ; fetch symbols -> local tree
        (valsi--install-font-lock)
        ;; The globalized mode can enable twice; keep the first saved value.
        (unless (eq header-line-format valsi--header-line-format)
          (setq valsi--saved-header-line
                (cons (local-variable-p 'header-line-format)
                      header-line-format)))
        (setq-local header-line-format valsi--header-line-format)
        (add-hook 'after-change-functions #'valsi--after-change nil t)
        (add-hook 'after-save-hook #'valsi-refresh nil t)
        (add-hook 'post-command-hook #'valsi--update-sidebar-context nil t)
        (add-hook 'kill-buffer-hook #'valsi--cancel-refresh nil t)
        (add-hook 'kill-buffer-hook #'valsi--close-document nil t)
        (add-hook 'clone-indirect-buffer-hook #'valsi--forget-cloned-document
                  nil t)
        (add-hook 'clone-buffer-hook #'valsi--forget-cloned-document nil t)
        ;; No explicit sidebar display here: chrome is reconciled with the
        ;; displayed buffers by `valsi-app--sync-chrome' on the window hooks,
        ;; which fire once this buffer is actually shown.
        (valsi-app--install-window-hooks)
        ;; Insert survives only a major-mode rerun in place (`revert-buffer',
        ;; `normal-mode'), which keeps `buffer-read-only' as it was; Browse
        ;; there would leave its keymap on a writable buffer.
        (if (eq valsi--interaction-state 'insert)
            (valsi-enter-insert)
          (valsi-enter-browse)))
    (valsi--close-document)
    (setq valsi--tree nil valsi--synced-version nil)
    (valsi-view-set-font-lock nil)
    (setq valsi--font-lock-key nil)
    (when (eq header-line-format valsi--header-line-format)
      (if (car valsi--saved-header-line)
          (setq-local header-line-format (cdr valsi--saved-header-line))
        (kill-local-variable 'header-line-format)))
    (setq valsi--saved-header-line nil)
    (remove-hook 'after-change-functions #'valsi--after-change t)
    (remove-hook 'after-save-hook #'valsi-refresh t)
    (remove-hook 'post-command-hook #'valsi--update-sidebar-context t)
    (remove-hook 'kill-buffer-hook #'valsi--cancel-refresh t)
    (remove-hook 'kill-buffer-hook #'valsi--close-document t)
    (remove-hook 'clone-indirect-buffer-hook #'valsi--forget-cloned-document t)
    (remove-hook 'clone-buffer-hook #'valsi--forget-cloned-document t)
    (valsi--cancel-refresh)
    (valsi-browse-mode -1)
    (setq valsi--interaction-state nil)
    (read-only-mode (if valsi--original-read-only 1 -1))))

(defun valsi--cancel-refresh ()
  "Cancel the current artifact's pending idle refresh."
  (when valsi--refresh-timer
    (cancel-timer valsi--refresh-timer)
    (setq valsi--refresh-timer nil)))

(defun valsi--idle-refresh (buffer)
  "Refresh BUFFER's semantic context after editing pauses."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq valsi--refresh-timer nil)
      (when valsi-artifact-minor-mode
        (valsi-tree)
        (valsi--update-sidebar-context)))))

(defun valsi--after-change (&rest _)
  "Invalidate edited text and defer semantic work until an idle pause."
  ;; Fontification changes properties, not the document sent to AAP.
  (unless (equal valsi--synced-version (valsi--version))
    (setq valsi--tree nil)
    (valsi--cancel-refresh)
    (setq valsi--refresh-timer
          (run-with-idle-timer valsi-idle-delay nil
                               #'valsi--idle-refresh (current-buffer)))))

;;;; Transient menu (discoverable entry point)

(defvar valsi-outline-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "H") #'valsi-help)
    (set-keymap-parent map special-mode-map)
    (define-key map (kbd "n") #'forward-button)
    (define-key map (kbd "p") #'backward-button)
    (define-key map (kbd "TAB") #'forward-button)
    (define-key map (kbd "<backtab>") #'backward-button)
    (define-key map (kbd "g") #'revert-buffer)
    (define-key map (kbd "?") #'valsi-menu)
    (define-key map (kbd "SPC") #'valsi-menu)
    (define-key map (kbd "M-n") #'valsi-menu)
    (define-key map (kbd "P") #'valsi-projects)
    (define-key map (kbd "w") #'valsi-project-switch)
    (define-key map (kbd "q") #'quit-window)
    map)
  "Keymap for `valsi-outline-mode'.")

(define-derived-mode valsi-outline-mode special-mode "Valsi-Outline"
  "Sectioned semantic outline of one artifact.
The single deep rendering of the node tree; the sidebar shows the same
structure shallowly."
  (valsi-view-setup-panel "Outline"))

(defvar-local valsi-outline--source nil)

(defun valsi-outline--render ()
  "Render the outline of `valsi-outline--source' into the current buffer."
  (let ((source valsi-outline--source)
        (inhibit-read-only t))
    (unless (buffer-live-p source)
      (user-error "The source artifact buffer is gone"))
    (erase-buffer)
    (insert (propertize
             (format "%s\n\n"
                     (let ((file (buffer-local-value 'buffer-file-name
                                                     source)))
                       (if file
                           (file-name-nondirectory file)
                         (buffer-name source))))
             'face 'valsi-section-face))
    (valsi-view-insert-outline
     (with-current-buffer source (valsi-tree)) source 3)
    (valsi-view-insert-legend
     '("n/p" "move" "RET" "visit" "H" "keys" "q" "back"))
    (goto-char (point-min))))

(defun valsi-outline ()
  "Show the compressed semantic outline of the current artifact.
This is the grammar-agnostic replacement for the per-family tabulated
dashboards: same node tree, same sectioned rendering as the sidebar."
  (interactive)
  (unless valsi-artifact-minor-mode
    (user-error "This is not a recognized Valsi artifact"))
  (let* ((source (current-buffer))
         (buffer (get-buffer-create
                  (format "*Valsi Outline: %s*"
                          (if buffer-file-name
                              (abbreviate-file-name buffer-file-name)
                            (buffer-name))))))
    (with-current-buffer buffer
      (valsi-outline-mode)
      (setq valsi-outline--source source
            default-directory (buffer-local-value 'default-directory source)
            valsi-project-root (with-current-buffer source (valsi-project-current-root)))
      (setq-local revert-buffer-function
                  (lambda (&rest _) (valsi-outline--render)))
      (valsi-outline--render))
    (switch-to-buffer buffer)))

(transient-define-prefix valsi-menu ()
  "Valsi artifact command menu."
  [["Navigate"
    ("n" "next" valsi-next)
    ("p" "previous" valsi-previous)
    ("g" "goto id/name" valsi-goto)
    ("a" "next actionable" valsi-next-actionable)
    ("RET" "follow ref" valsi-follow)]
   ["Act"
    ("t" "toggle/cycle" valsi-toggle)
    ("i" "info at point" valsi-info)
    ("%" "progress" valsi-progress)
    ("o" "occur by state" valsi-occur)
    ("l" "lint/validate" valsi-lint)]
   ["Comments"
    (";" "comment on selection" valsi-comment-add)
    ("C" "file comments" valsi-comments)
    ("v" "start/stop voice note" valsi-comment-voice)]
   ["Views"
    ("P" "projects" valsi-projects)
    ("w" "switch project" valsi-project-switch)
    ("c" "project hub" valsi-hub)
    ("A" "agent terminal" valsi-agent)
    ("S" "all agents" valsi-agents)
    ("!" "next needing attention" valsi-agents-next-attention)
    ("@" "reference to agent" valsi-app-handoff)
    ("d" "artifact outline" valsi-outline)
    ("G" "cross-artifact graph" valsi-graph)
    ("D" "detect dialect" valsi-detect)
    ("?" "describe grammar" valsi-describe-grammar)
    ("r" "reparse" valsi-refresh)]])

;;;; Global auto-enable

(defcustom valsi-detect-head-limit 65536
  "How many characters of a buffer grammar detection reads.
`valsi-global-mode' runs `valsi-registry-detect' on every markdown buffer it
sees, on each major-mode change.  Every bundled grammar scores on the file
name plus signals near the top of the file (frontmatter, the first task
lines), so reading the whole of a large buffer is wasted work.  Nil means
read the whole buffer."
  :type '(choice (const :tag "Whole buffer" nil) (natnum :tag "Characters"))
  :group 'valsi)

(defun valsi--detection-text ()
  "Return the text `valsi--maybe-enable' hands to grammar detection.
Honors `valsi-detect-head-limit' and ignores narrowing."
  (save-restriction
    (widen)
    (buffer-substring-no-properties
     (point-min)
     (if valsi-detect-head-limit
         (min (point-max) (+ (point-min) valsi-detect-head-limit))
       (point-max)))))

(defun valsi--maybe-enable ()
  "Enable `valsi-artifact-minor-mode' if a grammar matches this buffer.
The cheap file-name test runs first; grammar detection, which needs the
buffer text, only runs for markdown files."
  (when (and buffer-file-name
             (string-match-p "\\.\\(md\\|mdc\\|markdown\\)\\'" buffer-file-name)
             (derived-mode-p 'text-mode 'markdown-mode 'fundamental-mode))
    (unless valsi--initialized (valsi-init))
    (unless (eq (valsi-registry-detect buffer-file-name (valsi--detection-text))
                'generic)
      (valsi-artifact-minor-mode 1))))

(defvar valsi-global-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c n h") #'valsi-help)
    (define-key map (kbd "C-c n P") #'valsi-projects)
    (define-key map (kbd "C-c n w") #'valsi-project-switch)
    (define-key map (kbd "C-c n A") #'valsi-agents)
    (define-key map (kbd "C-c n E") #'valsi-compose)
    (define-key map (kbd "C-c n !") #'valsi-agents-next-attention)
    (define-key map (kbd "C-c n j") #'valsi-agents-jump)
    (define-key map (kbd "C-c n b") #'valsi-agents-back)
    map)
  "Agent navigation available in ordinary buffers with global Valsi.")

;;;###autoload
(define-globalized-minor-mode valsi-global-mode
  valsi-artifact-minor-mode valsi--maybe-enable
  :keymap valsi-global-mode-map
  :group 'valsi)

(defun valsi--sync-comment-mode ()
  "Offer local comments independently of artifact grammar detection."
  (valsi-global-comments-mode (if valsi-global-mode 1 -1)))

(add-hook 'valsi-global-mode-hook #'valsi--sync-comment-mode)

(provide 'valsi)
;;; valsi.el ends here
