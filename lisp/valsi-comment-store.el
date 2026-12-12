;;; valsi-comment-store.el --- Local review threads and text anchors -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Samuel Schmidt
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; One local JSON document per canonical source file.  Comments refer to
;; quoted text or a specific revision of a page or image.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(defgroup valsi-comments nil
  "Local annotations on source files, documents and images."
  :group 'valsi)

(defcustom valsi-comments-directory (locate-user-emacs-file "valsi/comments/")
  "Local directory for review threads and voice notes.
Source files and their repositories need no additional files."
  :type 'directory
  :group 'valsi-comments)

(defun valsi-comment-store-file (source)
  "Return the local JSON path for canonical SOURCE."
  (expand-file-name
   (concat (secure-hash 'sha256 (encode-coding-string source 'utf-8)) ".json")
   valsi-comments-directory))

(defun valsi-comment-store-directory ()
  "Ensure the local comments directory exists and return its absolute path."
  (let ((dir (file-name-as-directory (expand-file-name valsi-comments-directory))))
    (when (file-remote-p dir) (user-error "Choose a local comments directory"))
    (with-file-modes #o700 (make-directory dir t))
    dir))

(defun valsi-comment-store--positive-p (value)
  "Return non-nil for a positive integer VALUE."
  (and (natnump value) (> value 0)))

(defun valsi-comment-store--anchor-p (anchor)
  "Check text or visual ANCHOR before saving or displaying it."
  (and (stringp (plist-get anchor :hash))
       (stringp (plist-get anchor :quote))
       (if (plist-member anchor :kind)
           (let ((areas (plist-get anchor :areas)))
             (and (member (plist-get anchor :kind) '("image" "pdf" "document"))
                  (valsi-comment-store--positive-p (plist-get anchor :page))
                  (member (plist-get anchor :style) '("page" "text" "rectangle"))
                  (vectorp areas)
                  (eq (zerop (length areas)) (equal (plist-get anchor :style) "page"))
                  (seq-every-p
                   (lambda (area)
                     (and (vectorp area) (= (length area) 4)
                          (seq-every-p (lambda (n) (and (numberp n) (<= 0 n 1))) area)))
                   areas)))
         ;; Existing text anchors have no kind field.
         (and (valsi-comment-store--positive-p (plist-get anchor :start))
              (valsi-comment-store--positive-p (plist-get anchor :line))
              (stringp (plist-get anchor :before))
              (stringp (plist-get anchor :after))
              (not (string-empty-p (plist-get anchor :quote)))
              (memq (plist-get anchor :unique) '(0 1))))))

(defun valsi-comment-store--thread-p (thread)
  "Check the anchor and discussion in THREAD for validity."
  (let ((messages (plist-get thread :messages))
        (audio (plist-get thread :audio)))
    (and (natnump (plist-get thread :id))
         (member (plist-get thread :state) '("open" "resolved"))
         (valsi-comment-store--anchor-p (plist-get thread :anchor))
         (or (null audio)
             (and (stringp audio)
                  (string-match-p "\\`voice-[a-zA-Z0-9_-]+\\.wav\\'" audio)))
         (vectorp messages) (> (length messages) 0)
         (seq-every-p (lambda (entry)
                        (and (stringp (plist-get entry :text))
                             (stringp (plist-get entry :date))))
                      messages))))

(defun valsi-comment-store-read (source)
  "Read the comments for SOURCE, rejecting broken or mismatched documents."
  (let ((path (valsi-comment-store-file source)))
    (if (not (file-exists-p path))
        (list :version 1 :source source :next 1 :threads [])
      (condition-case err
          (let* ((data (with-temp-buffer
                         (let ((coding-system-for-read 'utf-8-unix))
                           (insert-file-contents path))
                         (json-parse-string (buffer-string) :object-type 'plist)))
                 (threads (plist-get data :threads))
                 (next (plist-get data :next))
                 (ids (make-hash-table)))
            (unless (and (eq (plist-get data :version) 1)
                         (equal source (plist-get data :source))
                         (valsi-comment-store--positive-p next)
                         (vectorp threads)
                         (seq-every-p
                          (lambda (thread)
                            (let ((id (plist-get thread :id)))
                              (and (valsi-comment-store--thread-p thread)
                                   (< id next) (not (gethash id ids))
                                   (puthash id t ids))))
                          threads))
              (error "Invalid comment data"))
            data)
        (error (user-error "Cannot read %s: %s" path (error-message-string err)))))))

(defun valsi-comment-store-update (document id thread)
  "Replace ID with THREAD in DOCUMENT and return the new document.
A nil ID appends a new thread.  A nil THREAD removes the identified thread.
Refuse to overwrite changes made by another buffer or Emacs session."
  (unless (and (fboundp 'json-serialize) (fboundp 'json-parse-string))
    (user-error "Saving comments requires native JSON support in Emacs"))
  (let* ((source (plist-get document :source))
         (target (valsi-comment-store-file source))
         (next (plist-get document :next))
         (threads (plist-get document :threads))
         (updated (copy-sequence document))
         (create-lockfiles t)
         temporary)
    (when (and id (not (seq-find (lambda (item) (eq id (plist-get item :id))) threads)))
      (user-error "No such comment"))
    (when (and thread
               (not (and (eq (or id next) (plist-get thread :id))
                         (valsi-comment-store--thread-p thread))))
      (user-error "Invalid comment"))
    (setf (plist-get updated :threads)
          (cond ((null id)
                 (setf (plist-get updated :next) (1+ next))
                 (vconcat threads (vector thread)))
                ((null thread)
                 (vconcat (seq-remove (lambda (item) (eq id (plist-get item :id))) threads)))
                (t (cl-substitute thread id threads
                                  :key (lambda (item) (plist-get item :id))))))
    (valsi-comment-store-directory)
    (lock-file target)
    (unwind-protect
        (progn
          (unless (equal document (valsi-comment-store-read source))
            (user-error "Comments changed on disk.  Refresh with g before editing"))
          (setq temporary (make-temp-file (concat target "-")))
          (let ((coding-system-for-write 'utf-8-unix))
            (write-region (concat (json-serialize updated) "\n") nil temporary nil 'silent))
          (rename-file temporary target t))
      (unlock-file target)
      (when (and temporary (file-exists-p temporary)) (delete-file temporary)))
    updated))

(defun valsi-comment-store--unique-match (text)
  "Return the start of the only occurrence of TEXT, or nil."
  (save-excursion
    (goto-char (point-min))
    (let ((case-fold-search nil))
      (when (search-forward text nil t)
        (let ((start (- (point) (length text))))
          (goto-char (1+ start))
          (unless (search-forward text nil t) start))))))

(defun valsi-comment-store-anchor (&optional bounds)
  "Capture text at BOUNDS, the selected region or the current line.
Explicit BOUNDS is a pair of buffer positions."
  (let* ((region (use-region-p))
         (beg (cond (bounds (car bounds)) (region (region-beginning))
                    (t (line-beginning-position))))
         (end (cond (bounds (cdr bounds)) (region (region-end))
                    (t (line-end-position))))
         (quote (buffer-substring-no-properties beg end)))
    (when (string-blank-p quote) (user-error "Select some text to comment on"))
    (save-restriction
      (widen)
      (list :quote quote :start beg :line (line-number-at-pos beg)
            :hash (secure-hash 'sha256 (current-buffer))
            :before (buffer-substring-no-properties (max (point-min) (- beg 40)) beg)
            :after (buffer-substring-no-properties end (min (point-max) (+ end 40)))
            :unique (if (valsi-comment-store--unique-match quote) 1 0)))))

(defun valsi-comment-store-locate (anchor hash)
  "Locate ANCHOR in the widened current buffer with content HASH.
Return (BEG . END) or nil.  Never guess a line when the quote changed
or is ambiguous.  An originally repeated quote requires its context."
  (let* ((quote (plist-get anchor :quote))
         (before (plist-get anchor :before))
         (after (plist-get anchor :after))
         (position (plist-get anchor :start))
         (start
          (or (and (equal hash (plist-get anchor :hash))
                   (<= (+ position (length quote)) (point-max))
                   (equal quote (buffer-substring-no-properties
                                 position (+ position (length quote))))
                   position)
              (when-let* ((match (valsi-comment-store--unique-match
                                  (concat before quote after))))
                (+ match (length before)))
              (and (= 1 (plist-get anchor :unique))
                   (valsi-comment-store--unique-match quote)))))
    (and start (cons start (+ start (length quote))))))

(provide 'valsi-comment-store)
;;; valsi-comment-store.el ends here
