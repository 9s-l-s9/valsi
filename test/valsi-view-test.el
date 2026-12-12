;;; valsi-view-test.el --- Dashboard interaction regressions -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Exercise refresh and navigation from the displayed dashboard, with multiple
;; artifacts open and without relying on the most recently visited buffer.

;;; Code:

(require 'ert)
(require 'valsi)

(ert-deftest valsi-view-icons-keep-readable-text-and-fallbacks ()
  "Do not insert font-specific characters into panel text."
  (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) nil))
            ((symbol-function 'char-displayable-p) (lambda (_) t)))
    (let* ((valsi-icon-style 'auto)
           (marker (valsi-view-icon "missing" "?" "!" 'valsi-attention-face)))
      (should (equal "!" (substring-no-properties marker)))
      (should (equal "?" (get-text-property 0 'display marker)))
      (should-not (get-text-property 0 'display
                                     (valsi-view-icon "missing" "wide" "!" 'default)))
      (let ((valsi-icon-style nil))
        (should-not (get-text-property 0 'display
                                       (valsi-view-icon "missing" "?" "!" 'default))))))
  (let ((valsi-icon-style 'unicode))
    (cl-letf (((symbol-function 'char-displayable-p) (lambda (_) nil)))
      (should-not (get-text-property 0 'display
                                     (valsi-view-icon "missing" "✓" "!" 'default))))))

(ert-deftest valsi-view-icons-confine-private-glyphs-to-graphical-frames ()
  "Retain the icon font and restrict its replacement to graphical display."
  (let ((glyph (propertize "x" 'face 'fixed-pitch)))
    (cl-letf (((symbol-function 'valsi-view--nerd-icon) (lambda (_) glyph)))
      (let* ((marker (valsi-view-icon "icon" "?" "!" 'valsi-attention-face))
             (spec (get-text-property 0 'display marker)))
        (should (equal spec '(when (display-graphic-p) . "x")))
        (should (equal (car (get-text-property 0 'face (cddr spec))) '(:weight normal)))
        (should (memq 'valsi-attention-face (get-text-property 0 'face (cddr spec))))
        (should (eq (get-text-property 0 'face glyph) 'fixed-pitch))))))

(ert-deftest valsi-view-fold-markers-preserve-heading-text ()
  "Open chevrons keep the same text and section identity as plain headings."
  (cl-letf (((symbol-function 'char-displayable-p) (lambda (_) t)))
    (dolist (valsi-icon-style '(unicode nil))
      (with-temp-buffer
        (valsi-view-insert-section 'open "Open" #'ignore nil t)
        (valsi-view-insert-section 'closed "Closed" #'ignore)
        (should (equal (buffer-string) "▾ Open\n▸ Closed\n"))
        (goto-char (point-min))
        (should (eq (get-text-property (point) 'valsi-section-id) 'open))
        (should (equal (get-text-property (point) 'display) (and valsi-icon-style "⌄")))
        (forward-line)
        (should (eq (get-text-property (point) 'valsi-section-id) 'closed))
        (should (equal (get-text-property (point) 'display) (and valsi-icon-style "›")))))))

(ert-deftest valsi-view-panel-style-is-local ()
  "Panels share typography without changing buttons in ordinary buffers."
  (let ((base (default-value 'face-remapping-alist)))
    (dolist (mode '(valsi-agents-mode valsi-comments-panel-mode valsi-app-mode
                    valsi-app-command-rail-mode valsi-outline-mode
                    valsi-plan-review-mode valsi-projects-mode))
      (with-temp-buffer
        (funcall mode)
        (should (eq (key-binding (kbd "H")) #'valsi-help))
        (should (eq (get-text-property 0 'face header-line-format) 'valsi-title-face))
        (should (equal (alist-get 'button face-remapping-alist) '(valsi-action-face)))
        (should (equal (alist-get 'highlight face-remapping-alist) '(valsi-hover-face)))
        (should (local-variable-p 'line-spacing))
        (fundamental-mode)
        (should (equal face-remapping-alist base))))))

(ert-deftest valsi-view-panel-icons-keep-the-view-name ()
  "Only the repeated label changes, even on a narrow panel."
  (cl-letf (((symbol-function 'char-displayable-p) (lambda (_) t)))
    (dolist (style '(unicode nil))
      (let ((valsi-icon-style style))
        (with-temp-buffer
          (valsi-comments-panel-mode)
          (should (equal (substring-no-properties header-line-format)
                         " Valsi   Comments"))
          (should (equal (get-text-property 1 'display header-line-format)
                         (and style "✎")))
          (should-not (get-text-property 9 'display header-line-format)))))))

(ert-deftest valsi-view-keys-respect-local-maps-and-context ()
  "Describe effective actions, including different hub and sidebar keys."
  (with-temp-buffer
    (valsi-app-mode)
    (let ((bindings (valsi-view--key-bindings)))
      (should (eq (cdr (assoc "n" bindings)) #'forward-button))
      (should-not (assoc "l" bindings))
      (should (eq (cdr (assoc "M-n" bindings)) #'valsi-app-menu)))
    (setq valsi-app--compact t)
    (let ((overriding-local-map (make-sparse-keymap)))
      (define-key overriding-local-map (kbd "n") #'ignore)
      (should-not (assoc "n" (valsi-view--key-bindings))))
    (should (eq (cdr (assoc "l" (valsi-view--key-bindings))) #'valsi-lint))))

(ert-deftest valsi-view-keys-preserve-printable-input ()
  "Reserve H for direct navigation and leave ordinary input intact."
  (dolist (mode '(valsi-comments-mode valsi-terminal-agent-mode))
    (with-temp-buffer
      (funcall mode 1)
      (should (eq (key-binding (kbd "H")) #'self-insert-command))
      (let ((bindings (valsi-view--key-bindings)))
        (should (eq (cdr (assoc "C-c n h" bindings)) #'valsi-help))
        (should-not (assoc "H" bindings)))))
  (with-temp-buffer
    (insert "# Plan\n\n- [ ] T001 Check\n")
    (valsi-artifact-minor-mode 1)
    (should (eq (key-binding (kbd "H")) #'valsi-help))
    (valsi-enter-insert)
    (should (eq (key-binding (kbd "H")) #'self-insert-command))
    (should (eq (key-binding (kbd "C-c n h")) #'valsi-help))))

(ert-deftest valsi-view-legends-can-change-without-rebuilding-panels ()
  "Toggle only the footer, leaving the selected row and its action intact."
  (let ((valsi-show-key-hints t))
    (with-temp-buffer
      (valsi-agents-mode)
      (let ((inhibit-read-only t))
        (insert (propertize "H keys\n" 'valsi-agent 'session))
        (valsi-view-insert-legend '("H" "keys" "q" "close"))
        (goto-char 3)
        (set-buffer-modified-p nil))
      (let ((before (buffer-string)))
        (valsi-toggle-key-hints)
        (should-not valsi-show-key-hints)
        (should (equal "H keys\n" (buffer-string)))
        (should (eq (key-binding (kbd "H")) #'valsi-help))
        (valsi-toggle-key-hints)
        (should (= (point) 3))
        (should (eq (get-text-property (point) 'valsi-agent) 'session))
        (should (equal before (buffer-string)))
        (should-not (buffer-modified-p))
        (should (button-at (1+ (search-forward "\n\n"))))))))

(ert-deftest valsi-view-help-opens-documentation-from-the-selected-row ()
  "Expose documentation without running a command on behalf of the user."
  (save-window-excursion
    (with-temp-buffer
      (valsi-comments-panel-mode)
      (let ((source (current-buffer)) described)
        (unwind-protect
            (progn
              (valsi-help)
              (should (derived-mode-p 'valsi-keys-mode))
              (should (eq (key-binding (kbd "H")) #'quit-window))
              (should (eq (key-binding (kbd "L")) #'valsi-toggle-key-hints))
              (goto-char (point-min))
              (re-search-forward "^  D +comment delete")
              (beginning-of-line)
              (should (eq (get-text-property (point) 'face) 'valsi-key-face))
              (cl-letf (((symbol-function 'describe-function)
                         (lambda (command) (setq described command))))
                (push-button))
              (should (eq described #'valsi-comment-delete))
              (should (buffer-live-p source)))
          (when (derived-mode-p 'valsi-keys-mode) (kill-buffer)))))))

(ert-deftest valsi-view-panel-keeps-sortable-columns ()
  "Leave column headings in charge of the dashboard header."
  (with-temp-buffer
    (valsi-view-list-mode)
    (setq-local tabulated-list-use-header-line t
                tabulated-list-format [("Task" 12 t)])
    (tabulated-list-init-header)
    (should (string-match-p "Task" (format "%s" header-line-format)))
    (should (equal (alist-get 'hl-line face-remapping-alist) '(valsi-current-row-face)))))

(ert-deftest valsi-view-refresh-uses-edited-source ()
  "Refreshing an instruction map reads edits from its original artifact."
  (valsi-init)
  (let ((source (generate-new-buffer " *valsi-view-source*")) table)
    (unwind-protect
        (save-window-excursion
          (with-current-buffer source
            (insert "# Rules\n- MUST keep this\n")
            (setq buffer-file-name "/tmp/valsi-view/AGENTS.md")
            (valsi-instruction-dashboard)
            (setq table (current-buffer)))
          (with-current-buffer source
            (goto-char (point-max))
            (insert "## More\n- Another rule\n")
            (narrow-to-region (point-min) 8))
          (with-current-buffer table
            (revert-buffer)
            (should (equal '("Rules" "More")
                           (mapcar (lambda (entry) (aref (cadr entry) 1))
                                   tabulated-list-entries)))
            (should-not (bound-and-true-p valsi--tree)))
          (with-current-buffer source (should (buffer-narrowed-p)))
          (kill-buffer source)
          (with-current-buffer table
            (should-error (revert-buffer) :type 'user-error)
            (should (= 2 (length tabulated-list-entries)))))
      (when (buffer-live-p source) (kill-buffer source))
      (when (buffer-live-p table) (kill-buffer table))
      (valsi--request 'artifact/didClose (list :uri "/tmp/valsi-view/AGENTS.md")))))

(ert-deftest valsi-view-reopen-preserves-selection-and-sorting ()
  "Returning to the same table keeps its selected row and chosen sorting."
  (let ((source (generate-new-buffer " *valsi-view-source*")) table)
    (unwind-protect
        (save-window-excursion
          (with-current-buffer source
            (setq table (valsi-view-tabulated
                         " *valsi-view-test*" [("Name" 30 t)]
                         '((1 ["First"]) (2 ["Second"])) nil '("Name"))))
          (with-current-buffer table
            (setq tabulated-list-sort-key '("Name" . t))
            (tabulated-list-print)
            (goto-char (point-min))
            (should (= 2 (tabulated-list-get-id))))
          (with-current-buffer source
            (valsi-view-tabulated
             " *valsi-view-test*" [("Name" 30 t)]
             '((1 ["First"]) (2 ["Second"]) (3 ["Third"])) nil '("Name")))
          (with-current-buffer table
            (should (equal '("Name" . t) tabulated-list-sort-key))
            (should (= 2 (tabulated-list-get-id)))))
      (kill-buffer source)
      (when (buffer-live-p table) (kill-buffer table)))))

(ert-deftest valsi-view-navigation-is-local-and-remembers-source ()
  "A graph cannot change outline keys or redirect it to another artifact."
  (valsi-init)
  (let ((source (generate-new-buffer " *valsi-view-original*"))
        (other (generate-new-buffer " *valsi-view-other*"))
        (base-binding (lookup-key valsi-view-list-mode-map (kbd "RET")))
        outline graph)
    (unwind-protect
        (save-window-excursion
          (with-current-buffer source
            (insert "# Original\n## Target\n")
            (setq buffer-file-name "/tmp/valsi-view/README.md")
            (valsi-overview-dashboard)
            (setq outline (current-buffer)))
          (with-current-buffer other
            (insert "# Distractor\n")
            (setq-local valsi-artifact-minor-mode t)
            (cl-letf (((symbol-function 'valsi-graph--entries) (lambda () nil)))
              (valsi-graph)
              (setq graph (current-buffer))))
          (should (eq (lookup-key valsi-view-list-mode-map (kbd "RET"))
                      base-binding))
          (with-current-buffer graph
            (should (eq #'valsi-graph-visit (key-binding (kbd "RET")))))
          (switch-to-buffer outline)
          (goto-char (point-min))
          (forward-line 1)
          (should (eq #'valsi-overview--visit (key-binding (kbd "RET"))))
          (call-interactively (key-binding (kbd "RET")))
          (should (eq source (current-buffer)))
          (should (looking-at "## Target")))
      (kill-buffer source)
      (kill-buffer other)
      (when (buffer-live-p outline) (kill-buffer outline))
      (when (buffer-live-p graph) (kill-buffer graph))
      (valsi--request 'artifact/didClose (list :uri "/tmp/valsi-view/README.md")))))

(provide 'valsi-view-test)
;;; valsi-view-test.el ends here
