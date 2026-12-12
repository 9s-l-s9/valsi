;;; valsi-comments-test.el --- Source-independent review threads -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Use isolated source and comment directories.

;;; Code:

(require 'ert)
(require 'valsi)

(defmacro valsi-comments-test--with-file (text &rest body)
  "Visit a temporary local Markdown file containing TEXT and run BODY."
  (declare (indent 1))
  `(let* ((dir (make-temp-file "valsi-notes-" t))
          (file (expand-file-name "Review.md" dir))
          (valsi-comments-directory (expand-file-name "notes/" dir))
          (valsi-app-auto-sidebar nil)
          (valsi-app-auto-command-rail nil)
          (valsi-comments--panel (generate-new-buffer-name "*Review test*"))
          (global-mode-string nil)
          (source nil))
     (unwind-protect
         (save-window-excursion
           (with-temp-file file (insert ,text))
           (setq source (find-file-noselect file))
           (switch-to-buffer source)
           (goto-char (point-min))
           ,@body)
       (when (buffer-live-p source)
         (with-current-buffer source (set-buffer-modified-p nil))
         (kill-buffer source))
       (when (get-buffer valsi-comments--panel) (kill-buffer valsi-comments--panel))
       (delete-directory dir t))))

(defun valsi-comments-test--input (text command)
  "Run COMMAND with TEXT as its minibuffer reply."
  (cl-letf (((symbol-function 'read-string) (lambda (&rest _) text)))
    (call-interactively command)))

(ert-deftest valsi-comments-plain-markdown-global-mode ()
  "Ordinary Markdown gets comment keys without entering Browse."
  (valsi-comments-test--with-file "Ordinary notes, no artifact grammar.\n"
    (let ((global valsi-global-mode))
      (unwind-protect
          (progn
            (valsi-global-mode 1)
            (should valsi-comments-mode)
            (should-not valsi-artifact-minor-mode)
            (should (eq (key-binding (kbd "C-c n ;")) #'valsi-comment-add))
            (should (eq (key-binding (kbd "C-c n C")) #'valsi-comments))
            (should-not (file-exists-p valsi-comments-directory))
            (valsi-global-mode -1)
            (should-not valsi-comments-mode))
        (valsi-global-mode (if global 1 -1))))))

(ert-deftest valsi-comments-browse-preserves-bytes-and-discussion ()
  "Annotate in Browse, reload a file, edit a reply and reopen a thread."
  (valsi-comments-test--with-file "# Plan\n\n- [ ] T001 Frage klären\n"
    (valsi-artifact-minor-mode 1)
    (let ((original (buffer-string))
          (tick (buffer-chars-modified-tick)))
      (forward-line 2)
      (should buffer-read-only)
      (valsi-comments-test--input "Warum? Äß 🐈" #'valsi-comment-add)
      (should (= tick (buffer-chars-modified-tick)))
      (should (eq source (current-buffer)))
      (should (= (point) (valsi-comments--position 1)))
      (valsi-comments)
      (should (string-search "Warum? Äß 🐈" (buffer-string)))
      (valsi-comments-test--input "Erste Antwort" #'valsi-comment-reply)
      (valsi-comments-test--input "Andere Antwort\nmit Details" #'valsi-comment-edit)
      (should-not (string-match-p "Erste Antwort" (buffer-string)))
      (valsi-comment-resolve)
      (should-not valsi-comments--rows)
      (valsi-comments-toggle-all)
      (should (equal '(1) valsi-comments--rows))
      (valsi-comment-resolve)
      (valsi-comments-visit)
      (should (eq source (current-buffer)))
      (should (= 3 (line-number-at-pos)))
      (should buffer-read-only)
      (should-not (buffer-modified-p))
      (valsi-comments-mode -1)
      (should-not (seq-some (lambda (ov) (overlay-get ov 'valsi-comment))
                            (overlays-in (point-min) (point-max))))
      (valsi-artifact-minor-mode -1)
      (should (equal original (buffer-string)))
      (should (equal original (with-temp-buffer (insert-file-contents file) (buffer-string))))
      (kill-buffer source)
      (setq source (find-file-noselect file))
      (switch-to-buffer source)
      (valsi-comments)
      (should (string-match-p "Andere Antwort" (buffer-string)))
      (should (string-match-p "mit Details" (buffer-string)))
      (should (string-match-p "1 open" (buffer-string))))))

(ert-deftest valsi-comments-region-moves-and-unplaced-reattaches ()
  "Anchor a region and never visit or hand off a changed passage blindly."
  (valsi-comments-test--with-file "Before\nFirst phrase to discuss.\nAfter\n"
    (let ((transient-mark-mode t))
      (search-forward "First ")
      (push-mark (point) nil t)
      (search-forward "phrase")
      (valsi-comments-test--input "Needs work" #'valsi-comment-add))
    (goto-char (point-min))
    (insert "New line\n")
    (valsi-comments)
    (should (string-match-p "L3" (buffer-string)))
    (valsi-comments-visit)
    (should (looking-at "phrase"))
    (delete-char 6)
    (insert "different wording")
    (valsi-comments)
    (should (string-match-p "Unplaced" (buffer-string)))
    (should-error (valsi-comments-visit) :type 'user-error)
    (should-error (valsi-comment-handoff) :type 'user-error)
    (pop-to-buffer source)
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_ choices &rest _) (caar choices))))
      (valsi-comment-add t))
    (valsi-comments)
    (should (string-match-p "different wording" (buffer-string)))
    (should-not (string-match-p "Unplaced" (buffer-string)))
    (should (string-match-p "Needs work" (buffer-string)))))

(ert-deftest valsi-comments-duplicate-quote-needs-context ()
  "Disambiguate by surrounding text and refuse a surviving unrelated copy."
  (valsi-comments-test--with-file "First\nRepeated\nSecond\nRepeated\nLast\n"
    (forward-line 3)
    (valsi-comments-test--input "Second occurrence" #'valsi-comment-add)
    (goto-char (point-min))
    (insert "New heading\n")
    (valsi-comments--paint)
    (should (= 5 (line-number-at-pos (valsi-comments--position 1))))
    (goto-char (valsi-comments--position 1))
    (delete-region (point) (line-end-position))
    (valsi-comments--paint)
    (should-not (valsi-comments--position 1))))

(ert-deftest valsi-comments-click-selects-exact-thread ()
  "Clicking a numbered overlay chooses that thread even on a shared quote."
  (valsi-comments-test--with-file "Several comments on one line.\n"
    (valsi-comments-test--input "First" #'valsi-comment-add)
    (valsi-comments-test--input "Second" #'valsi-comment-add)
    (let* ((ov (alist-get 1 valsi-comments--overlays))
           (marker (overlay-get ov 'after-string))
           (map (get-text-property 1 'keymap marker))
           (pos (list (selected-window) (overlay-end ov) '(0 . 0) 0 (cons marker 1))))
      (funcall (lookup-key map [mouse-1]) (list 'mouse-1 pos))
      (should (derived-mode-p 'valsi-comments-panel-mode))
      (should (= 1 (valsi-comments--selected))))))

(ert-deftest valsi-comments-narrowing-preserves-hidden-content ()
  "Anchors refer to the full source and leave restrictions intact."
  (valsi-comments-test--with-file "Invisible\nVisible\nHidden\n"
    (forward-line 1)
    (narrow-to-region (point) (line-end-position))
    (valsi-comments-test--input "Review" #'valsi-comment-add)
    (should (buffer-narrowed-p))
    (should (equal "Visible" (buffer-string)))
    (valsi-comments)
    (should (string-match-p "L2" (buffer-string)))
    (valsi-comments-visit)
    (should (buffer-narrowed-p))
    (widen)
    (should (equal "Invisible\nVisible\nHidden\n" (buffer-string)))))

(ert-deftest valsi-comments-reject-stale-or-broken-storage ()
  "An old snapshot or invalid JSON cannot cause an overwrite."
  (valsi-comments-test--with-file "Test\n"
    (valsi-comments-mode 1)
    (let ((old valsi-comments--document)
          (path (valsi-comment-store-file (file-truename file))))
      (valsi-comments-test--input "First" #'valsi-comment-add)
      (let ((current valsi-comments--document))
        (should-error (valsi-comment-store-update old nil (aref (valsi-comments--threads) 0))
                      :type 'user-error)
        (should (equal current (valsi-comment-store-read (file-truename file)))))
      (with-temp-file path (insert "{invalid"))
      (should-error (valsi-comments-test--input "Second" #'valsi-comment-add) :type 'user-error)
      (should (equal "{invalid" (with-temp-buffer (insert-file-contents path) (buffer-string))))
      (should-not (buffer-modified-p)))))

(ert-deftest valsi-comments-plain-text-handoff ()
  "Include quotes and open replies from the source, excluding closed threads."
  (valsi-comments-test--with-file "Quote one\nQuote two\n"
    (valsi-comments-test--input "First" #'valsi-comment-add)
    (forward-line 1)
    (valsi-comments-test--input "Second" #'valsi-comment-add)
    (valsi-comments)
    (should (= 2 (valsi-comments--selected)))
    (valsi-comment-resolve)
    (valsi-comments-test--input "Follow-up" #'valsi-comment-reply)
    (let (captured)
      (cl-letf (((symbol-function 'valsi-terminal-agent-insert)
                 (lambda (text &rest _)
                   (should (eq source (current-buffer)))
                   (push text captured))))
        (valsi-comment-handoff t)
        (should (= 1 (length captured)))
        (should (string-match-p "Review.md:1" (car captured)))
        (should (string-match-p "Quote one" (car captured)))
        (should (string-match-p "First / Follow-up" (car captured)))
        (should-not (string-match-p "Second" (car captured)))))))

(provide 'valsi-comments-test)
;;; valsi-comments-test.el ends here
