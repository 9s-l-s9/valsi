;;; valsi-comments.el --- Local discussions on text, pages and pictures -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Samuel Schmidt
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Works independently of artifact recognition and source format.
;; Source buffers own the overlays.  One side window displays a discussion
;; list for a specific source.  Only explicit handoff reaches a terminal.

;;; Code:

(require 'valsi-comment-store)
(require 'valsi-comment-media)
(require 'valsi-view)
(require 'button)
(require 'text-property-search)

(declare-function org-fold-show-context "org-fold" (&optional key))

(autoload 'valsi-terminal-agent-insert "valsi-terminal-agent")
(autoload 'valsi-comment-voice "valsi-comment-audio" nil t)
(autoload 'valsi-comment-play "valsi-comment-audio" nil t)

(defface valsi-comment-face
  '((((class color) (min-colors 89)) :inherit valsi-current-row-face :extend nil)
    (t :underline t))
  "Text with an open comment."
  :group 'valsi-comments)

(defconst valsi-comments--panel "*Valsi Comments*")
(defvar-local valsi-comments--document nil "Last loaded review document.")
(defvar-local valsi-comments--overlays nil "Source overlays indexed by thread id.")
(defvar-local valsi-comments--source nil "Source buffer shown by this panel.")
(defvar-local valsi-comments--origin nil "Window that opened this panel.")
(defvar-local valsi-comments--source-file nil "Canonical path shown by this panel.")
(defvar-local valsi-comments--all nil "Whether the panel includes resolved threads.")
(defvar-local valsi-comments--rows nil "Visible thread ids in display order.")
(defvar valsi-comments-detach-hook nil "Hook before detaching source comments.")
(defvar valsi-comments-mode)

(defcustom valsi-comments-display-action
  '((display-buffer-reuse-window display-buffer-in-side-window)
    (side . right) (slot . 0) (window-width . 0.32)
    (window-parameters . ((no-delete-other-windows . t))))
  "Action for `display-buffer' when opening the comment panel.
Rules in `display-buffer-alist' can route it to a shared side window."
  :type 'sexp :group 'valsi-comments)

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
    (when-let* ((marker (overlay-get (cdr item) 'valsi-marker))
                ((eq (overlay-buffer marker) (current-buffer))))
      (delete-overlay marker))
    (when (eq (overlay-buffer (cdr item)) (current-buffer))
      (delete-overlay (cdr item))))
  (setq valsi-comments--overlays nil))

(defun valsi-comments--mark (ov id preview)
  "Highlight OV and put a clickable marker for ID with PREVIEW at line end."
  (overlay-put ov 'face 'valsi-comment-face)
  (overlay-put ov 'help-echo preview)
  ;; Even a partial-word selection should leave code and prose readable.
  (let* ((end (overlay-end ov))
         (eol (save-excursion (goto-char end) (line-end-position)))
         (marker (if (= end eol) ov (make-overlay eol eol nil t t))))
    (unless (eq ov marker) (overlay-put ov 'valsi-marker marker))
    (overlay-put marker 'after-string
                 (propertize (format " [#%d]" id)
                             'face 'valsi-state-face
                             'valsi-thread id 'help-echo preview
                             'keymap valsi-comments--marker-map
                             'mouse-face 'highlight 'pointer 'hand))))

(defun valsi-comments--paint ()
  "Locate current threads and highlight open ones without changing the source."
  (valsi-comments--clear)
  (when (and (not (valsi-comment-media-kind)) (length> (valsi-comments--threads) 0))
    (save-restriction
      (widen)
      (let ((hash (secure-hash 'sha256 (current-buffer))))
        (seq-doseq (thread (valsi-comments--threads))
          (when-let* ((anchor (plist-get thread :anchor))
                      ((not (plist-get anchor :kind)))
                      (range (valsi-comment-store-locate anchor hash)))
            (let* ((id (plist-get thread :id))
                   (ov (make-overlay (car range) (cdr range) nil t nil)))
              (push (cons id ov) valsi-comments--overlays)
              (overlay-put ov 'valsi-comment id)
              (overlay-put ov 'evaporate t)
              (when (valsi-comments--open-p thread)
                (valsi-comments--mark
                 ov id (plist-get (aref (plist-get thread :messages) 0) :text)))))))))
  (force-mode-line-update))

(defun valsi-comments--position (id)
  "Return the current source position for ID, or nil if unplaced."
  (when-let* ((ov (alist-get id valsi-comments--overlays)))
    (overlay-start ov)))

(defun valsi-comments--location (thread &optional detailed)
  "Return THREAD's line or visual location, or nil if unplaced.
Include full area coordinates when DETAILED is non-nil."
  (let ((anchor (plist-get thread :anchor)))
    (if (plist-get anchor :kind)
        (and (valsi-comment-media-current-p anchor)
             (valsi-comment-media-label anchor detailed))
      (when-let* ((pos (valsi-comments--position (plist-get thread :id))))
        (save-restriction (widen) (line-number-at-pos pos))))))

(defvar valsi-comments--capture-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map button-map)
    ;; The default mouse-drag-region would clear the source selection
    ;; before push-button gets the release event in the panel.
    (define-key map [down-mouse-1] #'ignore)
    map)
  "Buttons that operate on the selection in another window.")

(defun valsi-comments--action (label command &optional index)
  "Insert a clickable LABEL for COMMAND, optionally targeting message INDEX."
  (insert-text-button label 'follow-link t 'valsi-command command
                      'face (if (eq command 'valsi-comments-visit)
                                'valsi-action-face 'valsi-state-face)
                      'keymap (if (memq command '(valsi-comments-new valsi-comments-reattach))
                                  valsi-comments--capture-map button-map)
                      'valsi-entry-index index
                      'action (lambda (button)
                                (goto-char (button-start button))
                                (if-let* ((n (button-get button 'valsi-entry-index)))
                                    (valsi-comment-edit n)
                                  (call-interactively (button-get button 'valsi-command))))))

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
         (location (with-current-buffer valsi-comments--source
                     (valsi-comments--location thread valsi-show-metadata)))
         (quote (plist-get (plist-get thread :anchor) :quote)))
    (if location
        (valsi-comments--action
         (format "#%d  %s" id (if (numberp location) (format "L%d" location) location))
         #'valsi-comments-visit)
      (insert (propertize (format "#%d  Unplaced" id) 'face 'valsi-attention-face)))
    (when (or valsi-show-metadata (not (valsi-comments--open-p thread)))
      (insert "  " (propertize (plist-get thread :state) 'face 'valsi-state-face)))
    (when (plist-get thread :audio)
      (insert "  ") (valsi-comments--action "[voice]" #'valsi-comment-play))
    (insert "\n")
    (unless (string-empty-p quote)
      (insert (propertize (concat "› " (truncate-string-to-width
                                        (string-join (split-string quote) " ")
                                        140 nil nil "…") "\n")
                          'face 'valsi-state-face)))
    (cl-loop for entry across (plist-get thread :messages) for i from 0
             for beg = (point) do
             (if (zerop i)
                 (insert (plist-get entry :text))
               (insert (propertize "↳ " 'face 'valsi-state-face)
                       (string-replace "\n" "\n  " (plist-get entry :text))))
             (insert "  ")
             (valsi-comments--action "Edit" #'valsi-comment-edit i)
             (when valsi-show-metadata
               (insert "  " (propertize (plist-get entry :date) 'face 'valsi-state-face)))
             (insert "\n")
             (put-text-property beg (point) 'valsi-entry-index i))
    (valsi-comments--action "Reply" #'valsi-comment-reply)
    (insert "   ")
    (valsi-comments--action (if (valsi-comments--open-p thread) "Resolve" "Reopen")
                            #'valsi-comment-resolve)
    (insert "   ")
    (if location
        (valsi-comments--action "To agent" #'valsi-comment-handoff)
      (valsi-comments--action "Reattach" #'valsi-comments-reattach))
    (insert "   ")
    (valsi-comments--action "Delete" #'valsi-comment-delete)
    (insert "\n\n")
    (add-text-properties start (point) (list 'valsi-thread id))))

(defun valsi-comments--render (&optional id)
  "Refresh this panel and select ID or preserve the current selection."
  (let* ((inhibit-read-only t)
         (id (or id (valsi-comments--selected)))
         (threads (with-current-buffer valsi-comments--source (valsi-comments--threads))))
    (erase-buffer)
    (setq valsi-comments--rows nil)
    (insert (propertize (file-name-nondirectory valsi-comments--source-file)
                        'face 'valsi-section-face 'help-echo valsi-comments--source-file) "\n")
    (when valsi-show-metadata
      (let ((open (seq-count #'valsi-comments--open-p threads)))
        (insert (format "%d open · %d resolved\n" open (- (length threads) open)))))
    (valsi-comments--action "+ Comment" #'valsi-comments-new)
    (insert "   ")
    (valsi-comments--action (if valsi-comments--all "Open only" "Show all")
                            #'valsi-comments-toggle-all)
    (insert "   ")
    (valsi-comments--action "Close" #'quit-window)
    (insert "\n\n")
    (seq-doseq (thread threads)
      (when (or valsi-comments--all (valsi-comments--open-p thread))
        (push (plist-get thread :id) valsi-comments--rows)
        (valsi-comments--row thread)))
    (setq valsi-comments--rows (nreverse valsi-comments--rows))
    (unless valsi-comments--rows
      (insert "No open comments.\nUse C-c n ; in the source.\n\n"))
    (valsi-view-insert-legend
     '("n/p" "move" "RET" "visit")
     '("e" "edit" "r" "reply")
     '("d" "resolve" "a" "open/all")
     '("D" "delete" "g" "refresh")
     '("H" "keys" "q" "close"))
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

(defun valsi-comments--bind-panel (panel origin &optional id)
  "Show this source from ORIGIN in PANEL, selecting thread ID if provided."
  (let ((source (current-buffer))
        (file (plist-get valsi-comments--document :source)))
    (with-current-buffer panel
      (unless (derived-mode-p 'valsi-comments-panel-mode)
        (valsi-comments-panel-mode))
      (unless (eq source valsi-comments--source)
        (setq valsi-comments--all nil)
        (goto-char (point-min)))
      (setq valsi-comments--source source valsi-comments--source-file file
            valsi-comments--origin origin)
      (valsi-comments--render id))))

(defun valsi-comments--follow (window)
  "Follow the file displayed in the original WINDOW of a visible panel."
  ;; Emacs notifies both old and new buffers.  Only the new one can take
  ;; over the panel.  Do no disk I/O or window management during redisplay.
  (when-let* ((panel (get-buffer valsi-comments--panel))
              ((plist-get valsi-comments--document :source))
              ((eq (window-buffer window) (current-buffer)))
              ((eq window (buffer-local-value 'valsi-comments--origin panel)))
              ((not (eq (current-buffer) (buffer-local-value 'valsi-comments--source panel))))
              ((get-buffer-window panel (window-frame window))))
    (valsi-comments--bind-panel panel window)))

(defun valsi-comments--show (id)
  "Display this source's panel at ID and return its window."
  (let ((panel (get-buffer-create valsi-comments--panel)))
    (valsi-comments--bind-panel panel (get-buffer-window (current-buffer)) id)
    (or (get-buffer-window panel)
        (display-buffer panel valsi-comments-display-action))))

(defun valsi-comments--select-source ()
  "Return from the panel to the source, preserving the original viewer window."
  (let* ((source (valsi-comments--panel-source))
         (window (if (and (window-live-p valsi-comments--origin)
                          (eq source (window-buffer valsi-comments--origin)))
                     valsi-comments--origin
                   (get-buffer-window source))))
    (if window (select-window window) (pop-to-buffer source))))

(defun valsi-comments-new ()
  "Add a comment at the source's selection, current line, page or image."
  (interactive)
  (valsi-comments--select-source)
  (valsi-comment-add))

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

(defun valsi-comments--anchor (&optional event)
  "Capture the current location, optionally from a mouse EVENT."
  (cond
   ((valsi-comment-media-kind) (valsi-comment-media-capture event))
   ((null event) (valsi-comment-store-anchor))
   (t
    (let ((beg (posn-point (event-start event)))
          (end (posn-point (event-end event))))
      (unless (and (integerp beg) (integerp end))
        (user-error "Choose text in the source"))
      (cond ((/= beg end) (valsi-comment-store-anchor (cons (min beg end) (max beg end))))
            ((and (use-region-p) (<= (region-beginning) beg (region-end)))
             (valsi-comment-store-anchor))
            (t (save-excursion
                 (goto-char beg)
                 (valsi-comment-store-anchor
                  (cons (line-beginning-position) (line-end-position))))))))))

(defun valsi-comments--attach (thread anchor)
  "Move THREAD to ANCHOR in this source."
  (let ((id (plist-get thread :id)))
    (unless id (user-error "No comment selected"))
    (valsi-comments--commit id (plist-put (copy-sequence thread) :anchor anchor))
    (deactivate-mark)
    (valsi-comments--show id)))

(defun valsi-comments-reattach ()
  "Reattach the panel's current thread to the current source selection."
  (interactive)
  (let ((thread (valsi-comments--thread)))
    (valsi-comments--select-source)
    (valsi-comments--attach thread (valsi-comments--anchor))))

;;;###autoload
(defun valsi-comment-add (&optional reattach event)
  "Comment on selected text, the current line, page, image or mouse EVENT.
With prefix REATTACH, move an existing thread to this location."
  (interactive "P")
  (valsi-comments--ensure)
  (let ((anchor (valsi-comments--anchor event)))
    (if (not reattach)
        (valsi-comments--add anchor (read-string "Comment: "))
      (let* ((choices (mapcar
                       (lambda (thread)
                         (cons (format "#%d  %s" (plist-get thread :id)
                                       (plist-get (aref (plist-get thread :messages) 0) :text))
                               thread))
                       (valsi-comments--threads)))
             (thread (and choices
                          (cdr (assoc (completing-read "Reattach: " choices nil t) choices)))))
        (valsi-comments--attach thread anchor)))))

(defun valsi-comment-mouse (event)
  "Comment at the clicked position or on the area dragged in EVENT."
  (interactive "e")
  (let ((window (posn-window (event-start event))))
    (unless (and (window-live-p window) (eq window (posn-window (event-end event))))
      (user-error "Select a location in one source window"))
    (select-window window)
    (valsi-comment-add current-prefix-arg event)))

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
  (let* ((thread (valsi-comments--thread))
         (id (plist-get thread :id))
         (anchor (plist-get thread :anchor))
         (source (valsi-comments--panel-source)))
    (with-current-buffer source (valsi-comments--paint))
    (valsi-comments--render id)
    (unless (with-current-buffer source (valsi-comments--location thread))
      (user-error "Unplaced comment.  Choose a location in the source and use Reattach"))
    (valsi-comments--select-source)
    (if (plist-get anchor :kind)
        (valsi-comment-media-visit anchor)
      (let ((pos (valsi-comments--position id)))
        (unless (<= (point-min) pos (point-max))
          (user-error "Comment outside narrowing, widen the source to visit it"))
        (goto-char pos)
        (when (and (derived-mode-p 'org-mode) (invisible-p pos)
                   (fboundp 'org-fold-show-context))
          (org-fold-show-context 'link))))))

(defun valsi-comment-reply ()
  "Reply to this thread, reopening it if necessary."
  (interactive)
  (let* ((thread (copy-sequence (valsi-comments--thread)))
         (entries (plist-get thread :messages))
         (text (read-string "Reply: ")))
    (setf (plist-get thread :messages) (vconcat entries (vector (valsi-comments--entry text)))
          (plist-get thread :state) "open")
    (with-current-buffer (valsi-comments--panel-source)
      (valsi-comments--commit (plist-get thread :id) thread))))

(defun valsi-comment-edit (&optional index)
  "Edit message INDEX, the message at point or the last in this thread."
  (interactive)
  (let* ((thread (copy-sequence (valsi-comments--thread)))
         (entries (copy-sequence (plist-get thread :messages)))
         (index (or index (get-text-property (point) 'valsi-entry-index)
                    (1- (length entries))))
         (entry (copy-sequence (aref entries index)))
         (text (read-string "Edit: " (plist-get entry :text))))
    (when (string-blank-p text) (user-error "Comment cannot be empty"))
    (setf (plist-get entry :text) (substring-no-properties text)
          (aref entries index) entry
          (plist-get thread :messages) entries)
    (with-current-buffer (valsi-comments--panel-source)
      (valsi-comments--commit (plist-get thread :id) thread))))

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
         (location (valsi-comments--location thread t)))
    (unless location (user-error "Reattach comment #%d before handing it off" id))
    (format "Comment #%d on %s:%s, quote %S. Discussion: %s"
            id (valsi-comments--file) location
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
    (valsi-comments--select-source)
    (valsi-terminal-agent-insert text)))

(defun valsi-comments-activate ()
  "Activate the button at point, or visit the current discussion."
  (interactive)
  (if (button-at (point)) (push-button) (valsi-comments-visit)))

(defvar valsi-comments-panel-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "H") #'valsi-help)
    (dolist (binding '(("n" . valsi-comments-next) ("p" . valsi-comments-previous)
                       ("RET" . valsi-comments-activate) ("r" . valsi-comment-reply)
                       ("TAB" . forward-button) ("<backtab>" . backward-button)
                       ("+" . valsi-comments-new) ("R" . valsi-comments-reattach)
                       ("e" . valsi-comment-edit) ("d" . valsi-comment-resolve)
                       ("D" . valsi-comment-delete) ("a" . valsi-comments-toggle-all)
                       ("v" . valsi-comment-play) ("@" . valsi-comment-handoff)
                       ("g" . valsi-comments-refresh) ("q" . quit-window)))
      (define-key map (kbd (car binding)) (cdr binding)))
    map)
  "Commands for the comment panel.")

(define-derived-mode valsi-comments-panel-mode special-mode "Valsi-Comments"
  "Review and discuss selections in a source file."
  (valsi-view-setup-panel "Comments")
  (setq-local word-wrap t truncate-lines nil truncate-partial-width-windows nil)
  (setq-local emulation-mode-map-alists
              (cons `((t . ,valsi-comments-panel-mode-map)) emulation-mode-map-alists))
  (hl-line-mode 1))

(defvar valsi-comments-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c n h") #'valsi-help)
    (define-key map (kbd "C-c n ;") #'valsi-comment-add)
    (define-key map (kbd "C-c n C") #'valsi-comments)
    (define-key map (kbd "C-c n v") #'valsi-comment-voice)
    (define-key map [C-S-mouse-1] #'valsi-comment-mouse)
    (define-key map [C-S-drag-mouse-1] #'valsi-comment-mouse)
    map)
  "Source commands for local comments.")

(defun valsi-comments--detach ()
  "Remove overlays and release the panel belonging to this source."
  (run-hooks 'valsi-comments-detach-hook)
  (valsi-comment-media-clear)
  (valsi-comments--clear)
  (setq valsi-comments--document nil)
  (when-let* ((panel (get-buffer valsi-comments--panel))
              ((eq (current-buffer) (buffer-local-value 'valsi-comments--source panel))))
    ;; Global mode iterates an existing list of buffers.  Killing the panel
    ;; here would leave a dead buffer in that list and interrupt shutdown.
    (quit-windows-on panel)
    (with-current-buffer panel
      (let ((inhibit-read-only t))
        (erase-buffer)
        (set-buffer-modified-p nil))
      (setq valsi-comments--source nil valsi-comments--origin nil
            valsi-comments--source-file nil valsi-comments--rows nil))))

;;;###autoload
(define-minor-mode valsi-comments-mode
  "Annotate local text, pages and images without editing the source."
  :keymap valsi-comments-mode-map
  :lighter (:eval (when (length> (valsi-comments--threads) 0) " Notes"))
  (if valsi-comments-mode
      (progn
        (add-hook 'after-save-hook #'valsi-comments--auto-load nil t)
        (add-hook 'after-revert-hook #'valsi-comments--auto-load nil t)
        (add-hook 'window-buffer-change-functions #'valsi-comments--follow nil t)
        (add-hook 'after-set-visited-file-name-hook #'valsi-comments--auto-load nil t)
        (add-hook 'kill-buffer-hook #'valsi-comments--detach nil t)
        (add-hook 'change-major-mode-hook #'valsi-comments--detach nil t)
        (valsi-comments--auto-load))
    (remove-hook 'after-save-hook #'valsi-comments--auto-load t)
    (remove-hook 'after-revert-hook #'valsi-comments--auto-load t)
    (remove-hook 'window-buffer-change-functions #'valsi-comments--follow t)
    (remove-hook 'after-set-visited-file-name-hook #'valsi-comments--auto-load t)
    (remove-hook 'kill-buffer-hook #'valsi-comments--detach t)
    (remove-hook 'change-major-mode-hook #'valsi-comments--detach t)
    (valsi-comments--detach)))

(defun valsi-comments--maybe-enable ()
  "Enable comments for local text, code, document and image buffers."
  (when (and buffer-file-name (not (file-remote-p buffer-file-name))
             (or (derived-mode-p 'text-mode 'prog-mode 'conf-mode)
                 (valsi-comment-media-kind)
                 (string-match-p "\\.\\(md\\|mdc\\|markdown\\|org\\)\\'" buffer-file-name)))
    (valsi-comments-mode 1)))

;;;###autoload
(define-globalized-minor-mode valsi-global-comments-mode
  valsi-comments-mode valsi-comments--maybe-enable
  :group 'valsi-comments
  (unless valsi-global-comments-mode
    (when-let* ((panel (get-buffer valsi-comments--panel))
                ((eq (buffer-local-value 'major-mode panel) 'valsi-comments-panel-mode)))
      (kill-buffer panel))))

(provide 'valsi-comments)
;;; valsi-comments.el ends here
