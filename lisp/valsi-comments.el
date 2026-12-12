;;; valsi-comments.el --- Discuss selected text without editing it -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Samuel Schmidt
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Works independently of artifact recognition and the Markdown major mode.
;; Source buffers own the overlays.  One side window displays a discussion
;; list for a specific source.  Only explicit handoff reaches a terminal.

;;; Code:

(require 'valsi-comment-store)
(require 'text-property-search)

(autoload 'valsi-terminal-agent-insert "valsi-terminal-agent")
(autoload 'valsi-comment-voice "valsi-comment-audio" nil t)
(autoload 'valsi-comment-play "valsi-comment-audio" nil t)

(defface valsi-comment-face
  '((t :inherit highlight :underline t))
  "Text with an open comment."
  :group 'valsi-comments)

(defconst valsi-comments--panel "*Valsi Comments*")
(defvar-local valsi-comments--document nil "Last loaded review document.")
(defvar-local valsi-comments--overlays nil "Source overlays indexed by thread id.")
(defvar-local valsi-comments--source nil "Source buffer shown by this panel.")
(defvar-local valsi-comments--source-file nil "Canonical path shown by this panel.")
(defvar-local valsi-comments--all nil "Whether the panel includes resolved threads.")
(defvar-local valsi-comments--rows nil "Visible thread ids in display order.")
(defvar valsi-comments-detach-hook nil "Hook before detaching source comments.")
(defvar valsi-comments-mode)

(defvar valsi-comments--marker-map
  (let ((map (make-sparse-keymap)))
    (define-key map [mouse-1] #'valsi-comments-click)
    map)
  "Keymap for the numbered comment markers.")

(defun valsi-comments--file ()
  "Return the current source's canonical local file name."
  (unless (and buffer-file-name (not (file-remote-p buffer-file-name)))
    (user-error "Visit a local file to comment on it"))
  (file-truename buffer-file-name))

(defun valsi-comments--threads ()
  "Return the current source's threads."
  (plist-get valsi-comments--document :threads))

(defun valsi-comments--open-p (thread)
  "Return non-nil if THREAD is open."
  (equal (plist-get thread :state) "open"))

(defun valsi-comments--entry (text)
  "Make a timestamped entry for TEXT."
  (when (string-blank-p text) (user-error "Comment cannot be empty"))
  (list :date (format-time-string "%Y-%m-%d %H:%M")
        :text (substring-no-properties text)))

(defun valsi-comments--clear ()
  "Remove this buffer's comment overlays."
  (dolist (item valsi-comments--overlays)
    (when (eq (overlay-buffer (cdr item)) (current-buffer))
      (delete-overlay (cdr item))))
  (setq valsi-comments--overlays nil))

(defun valsi-comments--paint ()
  "Locate current threads and highlight open ones without changing the source."
  (valsi-comments--clear)
  (when (length> (valsi-comments--threads) 0)
    (save-restriction
      (widen)
      (let ((hash (secure-hash 'sha256 (current-buffer))))
        (seq-doseq (thread (valsi-comments--threads))
          (when-let* ((range (valsi-comment-store-locate (plist-get thread :anchor) hash)))
            (let* ((id (plist-get thread :id))
                   (ov (make-overlay (car range) (cdr range) nil t nil)))
              (push (cons id ov) valsi-comments--overlays)
              (overlay-put ov 'valsi-comment id)
              (overlay-put ov 'evaporate t)
              (when (valsi-comments--open-p thread)
                (overlay-put ov 'face 'valsi-comment-face)
                (let ((preview (plist-get (aref (plist-get thread :messages) 0) :text)))
                  (overlay-put ov 'help-echo preview)
                  (overlay-put ov 'after-string
                               (propertize (format " [#%d]" id)
                                           'face 'font-lock-comment-face
                                           'valsi-thread id 'help-echo preview
                                           'keymap valsi-comments--marker-map
                                           'mouse-face 'highlight 'pointer 'hand))))))))))
  (force-mode-line-update))

(defun valsi-comments--position (id)
  "Return the current source position for ID, or nil if unplaced."
  (when-let* ((ov (alist-get id valsi-comments--overlays)))
    (overlay-start ov)))

(defun valsi-comments--selected ()
  "Return the panel thread id on this line."
  (get-text-property (line-beginning-position) 'valsi-thread))

(defun valsi-comments--goto (id)
  "Move to the row for ID in the panel."
  (goto-char (point-min))
  (when-let* ((match (and id (text-property-search-forward 'valsi-thread id #'eq))))
    (goto-char (prop-match-beginning match))))

(defun valsi-comments--row (thread)
  "Insert THREAD and its replies into the current panel."
  (let* ((id (plist-get thread :id))
         (start (point))
         (line (with-current-buffer valsi-comments--source
                 (when-let* ((pos (valsi-comments--position id)))
                   (save-restriction (widen) (line-number-at-pos pos)))))
         (quote (plist-get (plist-get thread :anchor) :quote)))
    (insert (propertize (format "#%d  %s  %s%s\n" id
                                (if line (format "L%d" line) "Unplaced")
                                (plist-get thread :state)
                                (if (plist-get thread :audio) "  [voice]" ""))
                        'face (cond ((null line) 'warning)
                                    ((valsi-comments--open-p thread) 'bold)
                                    (t 'shadow)))
            (propertize (concat "› " (truncate-string-to-width
                                      (string-join (split-string quote) " ")
                                      140 nil nil "…") "\n")
                        'face 'font-lock-doc-face))
    (seq-doseq (entry (plist-get thread :messages))
      (insert (propertize (concat "  " (plist-get entry :date) "\n") 'face 'shadow)
              "  " (string-replace "\n" "\n  " (plist-get entry :text)) "\n"))
    (insert "\n")
    (add-text-properties start (point) (list 'valsi-thread id))))

(defun valsi-comments--render (&optional id)
  "Refresh this panel and select ID or preserve the current selection."
  (let* ((inhibit-read-only t)
         (id (or id (valsi-comments--selected)))
         (threads (with-current-buffer valsi-comments--source (valsi-comments--threads)))
         (open (seq-count #'valsi-comments--open-p threads)))
    (erase-buffer)
    (setq valsi-comments--rows nil)
    (insert (propertize (file-name-nondirectory valsi-comments--source-file)
                        'face 'bold 'help-echo valsi-comments--source-file)
            (format "\n%d open · %d resolved\n\n" open (- (length threads) open)))
    (seq-doseq (thread threads)
      (when (or valsi-comments--all (valsi-comments--open-p thread))
        (push (plist-get thread :id) valsi-comments--rows)
        (valsi-comments--row thread)))
    (setq valsi-comments--rows (nreverse valsi-comments--rows))
    (unless valsi-comments--rows
      (insert "No open comments.\nUse C-c n ; in the source.\n\n"))
    (insert (propertize (concat "n/p move    RET visit   r reply\n"
                                "e edit last   d resolve/reopen\n"
                                "a open/all   v play   @ to agent\n"
                                "D delete     g refresh   q close\n")
                        'face 'shadow))
    (valsi-comments--goto (if (memq id valsi-comments--rows) id
                            (car valsi-comments--rows)))
    (dolist (window (get-buffer-window-list (current-buffer) 'nomini))
      (set-window-point window (point)))
    (set-buffer-modified-p nil)))

(defun valsi-comments--refresh-panel ()
  "Update an existing panel for this source without taking focus."
  (let ((source (current-buffer)))
    (when-let* ((panel (get-buffer valsi-comments--panel)))
      (with-current-buffer panel
        (when (eq source valsi-comments--source)
          (valsi-comments--render))))))

(defun valsi-comments--load ()
  "Load the current source's saved threads and attach them to its text."
  (when (and valsi-comments--document
             (not (equal (valsi-comments--file) (plist-get valsi-comments--document :source))))
    (valsi-comments--detach))
  (setq valsi-comments--document (valsi-comment-store-read (valsi-comments--file)))
  (valsi-comments--paint)
  (valsi-comments--refresh-panel))

(defun valsi-comments--auto-load ()
  "Refresh without letting an unreadable review block a source file operation."
  (condition-case err
      (valsi-comments--load)
    (error (message "Valsi comments: %s" (error-message-string err)))))

(defun valsi-comments--ensure ()
  "Ensure comments are enabled for the current source."
  (let ((file (valsi-comments--file)))
    (unless valsi-comments-mode (valsi-comments-mode 1))
    (unless (equal file (plist-get valsi-comments--document :source))
      (valsi-comments--load))))

(defun valsi-comments--panel-source ()
  "Return the panel's live source, refusing to follow a different file."
  (let ((source valsi-comments--source)
        (file valsi-comments--source-file))
    (unless (and (buffer-live-p source)
                 (with-current-buffer source
                   (and valsi-comments-mode (equal file (valsi-comments--file)))))
      (user-error "Reopen Comments from the source file"))
    source))

(defun valsi-comments--thread ()
  "Return the currently selected panel thread."
  (let ((id (valsi-comments--selected)))
    (or (with-current-buffer (valsi-comments--panel-source)
          (seq-find (lambda (item) (eq id (plist-get item :id))) (valsi-comments--threads)))
        (user-error "Select a comment with n or p"))))

(defun valsi-comments--commit (id thread)
  "Save THREAD for ID in this source and update its displays."
  (unless (and valsi-comments-mode
               (equal (valsi-comments--file) (plist-get valsi-comments--document :source)))
    (user-error "The source changed, reopen Comments"))
  (setq valsi-comments--document
        (valsi-comment-store-update valsi-comments--document id thread))
  (valsi-comments--paint)
  (valsi-comments--refresh-panel))

(defun valsi-comments--show (id)
  "Display this source's panel at ID and return its window."
  (let ((panel (get-buffer-create valsi-comments--panel))
        (source (current-buffer))
        (file (valsi-comments--file)))
    (with-current-buffer panel
      (unless (derived-mode-p 'valsi-comments-panel-mode)
        (valsi-comments-panel-mode))
      (unless (eq source valsi-comments--source)
        (setq valsi-comments--all nil)
        (goto-char (point-min)))
      (setq valsi-comments--source source valsi-comments--source-file file)
      (valsi-comments--render id))
    (or (get-buffer-window panel)
        (display-buffer-in-side-window panel '((side . left) (slot . 1) (window-width . 42))))))

(defun valsi-comments--add (anchor text &optional audio)
  "Create a thread at ANCHOR with TEXT and optional AUDIO basename."
  (let* ((id (plist-get valsi-comments--document :next))
         (thread (list :id id :state "open" :anchor anchor
                       :messages (vector (valsi-comments--entry text)))))
    (when audio (setq thread (plist-put thread :audio audio)))
    (valsi-comments--commit nil thread)
    (deactivate-mark)
    (valsi-comments--show id)
    (message "Saved comment #%d" id)))

;;;###autoload
(defun valsi-comment-add (&optional reattach)
  "Comment on the region or current line without modifying the source.
With prefix REATTACH, move an existing thread to the selected text."
  (interactive "P")
  (valsi-comments--ensure)
  (let ((anchor (valsi-comment-store-anchor)))
    (if (not reattach)
        (valsi-comments--add anchor (read-string "Comment: "))
      (let* ((choices (mapcar
                       (lambda (thread)
                         (cons (format "#%d  %s" (plist-get thread :id)
                                       (plist-get (aref (plist-get thread :messages) 0) :text))
                               thread))
                       (valsi-comments--threads)))
             (thread (and choices
                          (cdr (assoc (completing-read "Reattach: " choices nil t) choices))))
             (id (plist-get thread :id)))
        (unless id (user-error "No comment selected"))
        (valsi-comments--commit id (plist-put (copy-sequence thread) :anchor anchor))
        (deactivate-mark)
        (valsi-comments--show id)))))

;;;###autoload
(defun valsi-comments (&optional thread-id)
  "Open the current file's comment panel at THREAD-ID or near point."
  (interactive)
  (if valsi-comments-mode (valsi-comments--load) (valsi-comments--ensure))
  (let ((id (or thread-id
                (seq-some (lambda (ov) (overlay-get ov 'valsi-comment))
                          (overlays-at (point))))))
    (select-window (or (valsi-comments--show id) (user-error "No room for Comments")))))

(defun valsi-comments-click (event)
  "Open the discussion on the numbered marker clicked in EVENT."
  (interactive "e")
  (let* ((position (event-start event))
         (marker (posn-string position))
         (id (and marker (get-text-property (cdr marker) 'valsi-thread (car marker)))))
    (unless id (user-error "Click a numbered comment marker"))
    (select-window (posn-window position))
    (valsi-comments id)))

(defun valsi-comments-refresh ()
  "Reload the comments from disk and check their locations."
  (interactive)
  (with-current-buffer (valsi-comments--panel-source)
    (valsi-comments--load)))

(defun valsi-comments-toggle-all ()
  "Toggle showing resolved threads in the panel."
  (interactive)
  (valsi-comments--panel-source)
  (setq valsi-comments--all (not valsi-comments--all))
  (valsi-comments--render))

(defun valsi-comments-next (&optional backward)
  "Move to the next visible thread, or the previous one with BACKWARD."
  (interactive)
  (let ((rows (if backward (reverse valsi-comments--rows) valsi-comments--rows)))
    (unless rows (user-error "No visible comments"))
    (valsi-comments--goto (or (cadr (memq (valsi-comments--selected) rows)) (car rows)))))

(defun valsi-comments-previous ()
  "Move to the previous visible thread."
  (interactive)
  (valsi-comments-next t))

(defun valsi-comments-visit ()
  "Visit the selected quote, refusing an uncertain location."
  (interactive)
  (let ((id (plist-get (valsi-comments--thread) :id))
        (source (valsi-comments--panel-source)))
    (with-current-buffer source (valsi-comments--paint))
    (valsi-comments--render id)
    (let ((pos (with-current-buffer source (valsi-comments--position id))))
      (unless pos (user-error "Unplaced comment.  Select text in source and use C-u C-c n ;"))
      (pop-to-buffer source)
      (unless (<= (point-min) pos (point-max))
        (user-error "Comment outside narrowing, widen the source to visit it"))
      (goto-char pos))))

(defun valsi-comment-reply (&optional edit)
  "Reply to this thread, or change its last message when EDIT is non-nil."
  (interactive)
  (let* ((thread (copy-sequence (valsi-comments--thread)))
         (entries (plist-get thread :messages))
         (last (1- (length entries)))
         (text (if edit
                   (read-string "Edit: " (plist-get (aref entries last) :text))
                 (read-string "Reply: "))))
    (setf (plist-get thread :messages)
          (vconcat (if edit (seq-take entries last) entries)
                   (vector (valsi-comments--entry text))))
    (unless edit (setf (plist-get thread :state) "open"))
    (with-current-buffer (valsi-comments--panel-source)
      (valsi-comments--commit (plist-get thread :id) thread))))

(defun valsi-comment-edit ()
  "Edit the last message of the selected thread."
  (interactive)
  (valsi-comment-reply t))

(defun valsi-comment-resolve ()
  "Resolve or reopen the selected thread."
  (interactive)
  (let ((thread (copy-sequence (valsi-comments--thread))))
    (setf (plist-get thread :state) (if (valsi-comments--open-p thread) "resolved" "open"))
    (with-current-buffer (valsi-comments--panel-source)
      (valsi-comments--commit (plist-get thread :id) thread))))

(defun valsi-comment-delete ()
  "Delete the selected discussion and any voice note after confirmation."
  (interactive)
  (let* ((thread (valsi-comments--thread))
         (id (plist-get thread :id))
         (audio (plist-get thread :audio)))
    (when (yes-or-no-p (format "Delete comment #%d and all replies%s? "
                               id (if audio " including audio" "")))
      (with-current-buffer (valsi-comments--panel-source)
        (valsi-comments--commit id nil)
        (when audio
          (let ((path (expand-file-name audio valsi-comments-directory)))
            (when (file-exists-p path) (delete-file path))))))))

(defun valsi-comments--prompt (thread)
  "Prepare a text-only handoff for THREAD in the current source."
  (let* ((id (plist-get thread :id))
         (pos (valsi-comments--position id)))
    (unless pos (user-error "Reattach comment #%d before handing it off" id))
    (format "Comment #%d on %s:%d, quote %S. Discussion: %s"
            id (valsi-comments--file) (line-number-at-pos pos t)
            (plist-get (plist-get thread :anchor) :quote)
            (mapconcat (lambda (entry) (plist-get entry :text))
                       (plist-get thread :messages) " / "))))

(defun valsi-comment-handoff (&optional all)
  "Paste the selected discussion into an agent prompt for review.
With prefix ALL, include every open discussion in this file.  Only text
is sent, never voice files.  Submission is left to the user."
  (interactive "P")
  (let* ((thread (unless all (valsi-comments--thread)))
         (source (valsi-comments--panel-source))
         (text
          (with-current-buffer source
            (valsi-comments--paint)
            (let ((threads (if all (seq-filter #'valsi-comments--open-p (valsi-comments--threads))
                             (list thread))))
              (unless threads (user-error "No open comments"))
              (mapconcat #'valsi-comments--prompt threads "\n\n")))))
    (pop-to-buffer source)
    (valsi-terminal-agent-insert text)))

(defvar valsi-comments-panel-mode-map
  (let ((map (make-sparse-keymap)))
    (dolist (binding '(("n" . valsi-comments-next) ("p" . valsi-comments-previous)
                       ("RET" . valsi-comments-visit) ("r" . valsi-comment-reply)
                       ("e" . valsi-comment-edit) ("d" . valsi-comment-resolve)
                       ("D" . valsi-comment-delete) ("a" . valsi-comments-toggle-all)
                       ("v" . valsi-comment-play) ("@" . valsi-comment-handoff)
                       ("g" . valsi-comments-refresh) ("q" . quit-window)))
      (define-key map (kbd (car binding)) (cdr binding)))
    map)
  "Commands for the comment panel.")

(define-derived-mode valsi-comments-panel-mode special-mode "Valsi-Comments"
  "Review and discuss selections in a source file."
  (setq-local header-line-format " Valsi · Comments" word-wrap t truncate-lines nil)
  (setq-local emulation-mode-map-alists
              (cons `((t . ,valsi-comments-panel-mode-map)) emulation-mode-map-alists))
  (hl-line-mode 1))

(defvar valsi-comments-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c n ;") #'valsi-comment-add)
    (define-key map (kbd "C-c n C") #'valsi-comments)
    (define-key map (kbd "C-c n v") #'valsi-comment-voice)
    map)
  "Source commands for local comments.")

(defun valsi-comments--detach ()
  "Remove overlays and release the panel belonging to this source."
  (run-hooks 'valsi-comments-detach-hook)
  (valsi-comments--clear)
  (setq valsi-comments--document nil)
  (when-let* ((panel (get-buffer valsi-comments--panel))
              ((eq (current-buffer) (buffer-local-value 'valsi-comments--source panel))))
    (kill-buffer panel)))

;;;###autoload
(define-minor-mode valsi-comments-mode
  "Annotate selected text in a local file without changing the file."
  :keymap valsi-comments-mode-map
  :lighter (:eval (when valsi-comments--overlays " Notes"))
  (if valsi-comments-mode
      (progn
        (add-hook 'after-save-hook #'valsi-comments--auto-load nil t)
        (add-hook 'after-revert-hook #'valsi-comments--auto-load nil t)
        (add-hook 'after-set-visited-file-name-hook #'valsi-comments--auto-load nil t)
        (add-hook 'kill-buffer-hook #'valsi-comments--detach nil t)
        (add-hook 'change-major-mode-hook #'valsi-comments--detach nil t)
        (valsi-comments--auto-load))
    (remove-hook 'after-save-hook #'valsi-comments--auto-load t)
    (remove-hook 'after-revert-hook #'valsi-comments--auto-load t)
    (remove-hook 'after-set-visited-file-name-hook #'valsi-comments--auto-load t)
    (remove-hook 'kill-buffer-hook #'valsi-comments--detach t)
    (remove-hook 'change-major-mode-hook #'valsi-comments--detach t)
    (valsi-comments--detach)))

(defun valsi-comments--maybe-enable ()
  "Enable local comments in Markdown buffers, including plain Markdown."
  (when (and buffer-file-name (not (file-remote-p buffer-file-name))
             (string-match-p "\\.\\(md\\|mdc\\|markdown\\)\\'" buffer-file-name))
    (valsi-comments-mode 1)))

;;;###autoload
(define-globalized-minor-mode valsi-global-comments-mode
  valsi-comments-mode valsi-comments--maybe-enable
  :group 'valsi-comments)

(provide 'valsi-comments)
;;; valsi-comments.el ends here
