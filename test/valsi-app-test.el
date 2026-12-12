;;; valsi-app-test.el --- Responsive application tests -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'ert)
(require 'cl-lib)
(require 'valsi-app)

(ert-deftest valsi-app-responsive-layout-breakpoints ()
  "Hub layout deliberately drops metadata as its window narrows."
  (should (eq (valsi-app--layout 80) 'narrow))
  (should (eq (valsi-app--layout 100) 'medium))
  (should (eq (valsi-app--layout 140) 'wide)))

(ert-deftest valsi-app-mode-uses-direct-magit-like-keys ()
  "Application buffers expose direct keys while editable files retain a prefix."
  (should (eq (lookup-key valsi-app-mode-map (kbd "n"))
              #'valsi-app-context-command))
  (should (eq (lookup-key valsi-app-mode-map (kbd "t"))
              #'valsi-app-context-command))
  (should (eq (lookup-key valsi-app-mode-map (kbd "g"))
              #'valsi-app-refresh))
  (should (eq (lookup-key valsi-app-mode-map (kbd "?"))
              #'valsi-app-menu))
  (should (eq (lookup-key valsi-app-mode-map (kbd "s"))
              #'valsi-app-hide-sidebar)))

(ert-deftest valsi-app-sidebar-protects-source-width ()
  "Automatic and explicit sidebars never make the source unusably narrow."
  (let ((valsi-app-minimum-source-width 68)
        (valsi-app-sidebar-minimum-frame-width 100)
        (valsi-app-sidebar-width 34))
    (should-not (valsi-app--sidebar-width-for-frame 80))
    (should (= 31 (valsi-app--sidebar-width-for-frame 100)))
    (should (= 34 (valsi-app--sidebar-width-for-frame 140)))
    (should-not (valsi-app--sidebar-width-for-frame 90 t))
    (should (= 24 (valsi-app--sidebar-width-for-frame 93 t)))
    (let ((valsi-app-sidebar-width 0.25))
      (should (= 50 (valsi-app--sidebar-width-for-frame 200)))
      (should (= 25 (valsi-app--sidebar-width-for-frame 100))))))

(ert-deftest valsi-app-sidebar-leaves-room-for-workspace ()
  "Do not keep reopening a sidebar which resize handling must close."
  (let ((valsi-app-sidebar-side 'right)
        (valsi-app-auto-sidebar t)
        (valsi-app-minimum-source-width 68)
        (valsi-app-sidebar-minimum-frame-width 100)
        (workspace (generate-new-buffer " *valsi-workspace*"))
        (keys (generate-new-buffer " *valsi-keys*")))
    (unwind-protect
        (save-window-excursion
          (delete-other-windows)
          (with-temp-buffer
            (switch-to-buffer (current-buffer))
            (setq-local valsi-artifact-minor-mode t)
            (let* ((panel (display-buffer-in-side-window
                           workspace '((side . left) (slot . -1) (window-width . 25))))
                   (width (window-total-width panel)))
              (display-buffer-in-side-window keys '((side . left) (slot . 2)))
              (cl-letf (((symbol-function 'frame-width) (lambda (&optional _) (+ width 95)))
                        ((symbol-function 'window-body-width) (lambda (&rest _) 95)))
                (should (= (valsi-app--sidebar-columns (selected-frame)) 95))
                (should-not (valsi-app--sync-chrome (selected-frame)))
                (should (eq (alist-get 'side (cdr (valsi-view--help-display))) 'bottom))))))
      (kill-buffer keys)
      (kill-buffer workspace))))

(ert-deftest valsi-app-section-fold-and-refresh-preserve-point ()
  "Fold state and semantic point survive a native buffer redraw."
  (with-temp-buffer
    (valsi-app-mode)
    (setq valsi-app--root default-directory
          valsi-app--entries nil
          valsi-app--compact nil)
    (cl-letf (((symbol-function 'valsi-terminal-agent-list)
               (lambda (&optional _root) nil)))
      (valsi-app--render)
      (goto-char (point-min))
      (re-search-forward "^[▾▸] Artifacts")
      (beginning-of-line)
      (let ((row (get-text-property (point) 'valsi-row-id)))
        (should (equal row "section:artifacts"))
        (valsi-view-toggle-section)
        (should-not (valsi-view-section-expanded-p 'artifacts t))
        (should (equal (get-text-property (line-beginning-position)
                                          'valsi-row-id)
                       "section:artifacts"))
        (valsi-app--render)
        (should-not (valsi-view-section-expanded-p 'artifacts t))
        (should (equal (get-text-property (line-beginning-position)
                                          'valsi-row-id)
                       "section:artifacts"))))))

(ert-deftest valsi-app-first-tab-opens-collapsed-sections ()
  "Toggle each initially folded heading on the first keystroke."
  (with-temp-buffer
    (valsi-app-mode)
    (setq valsi-app--root default-directory
          valsi-app--entries (list (list :file (expand-file-name "PLAN.md")
                                         :grammar 'plan :state "clean")))
    (valsi-app--render)
    (dolist (id '("family:plan" project))
      (goto-char (point-min))
      (let ((row (text-property-search-forward 'valsi-section-id id #'equal)))
        (goto-char (prop-match-beginning row)))
      (should-not (valsi-view-section-expanded-p id nil))
      (call-interactively (key-binding (kbd "TAB")))
      (should (valsi-view-section-expanded-p id nil))
      (should (equal (get-text-property (line-beginning-position) 'valsi-section-id) id))
      (call-interactively (key-binding (kbd "TAB")))
      (should-not (valsi-view-section-expanded-p id nil)))))

(ert-deftest valsi-app-overview-opens-folded-artifacts ()
  "A family jump reveals its destination and puts point on the heading."
  (with-temp-buffer
    (valsi-app-mode)
    (setq valsi-app--root default-directory
          valsi-app--entries (list (list :file (expand-file-name "PLAN.md")
                                         :grammar 'plan :state "clean")))
    (valsi-app--render)
    (puthash 'artifacts nil valsi-view-section-state)
    (valsi-app--render)
    (goto-char (point-min))
    (search-forward "Plan")
    (valsi-app-activate)
    (should (equal (get-text-property (point) 'valsi-section-id) "family:plan"))
    (should (search-forward "PLAN.md" nil t))))

(ert-deftest valsi-app-hub-keeps-task-counts-distinct-from-file-state ()
  "An open plan shows its task summary.  Folded headings retain counts."
  (with-temp-buffer
    (valsi-app-mode)
    (setq valsi-app--root default-directory
          valsi-app--entries (list (list :file (expand-file-name "PLAN.md")
                                         :grammar 'plan :state "open" :summary "2 open")))
    (valsi-app--render)
    (should (string-search "PLAN.md  2 open" (buffer-string)))
    (should-not (string-search "Artifacts  1 file" (buffer-string)))
    (puthash 'artifacts nil valsi-view-section-state)
    (valsi-app--render)
    (should (string-search "Artifacts  1 file\n" (buffer-string)))
    (let ((valsi-show-metadata t))
      (valsi-app--render)
      (should (string-search "Overview  1 family\n" (buffer-string)))
      (should (string-search "PLAN.md  open  2 open" (buffer-string))))))

(ert-deftest valsi-app-hub-orders-and-hides-empty-sections ()
  "The project hub uses the planned hierarchy without empty noise."
  (with-temp-buffer
    (valsi-app-mode)
    (setq valsi-app--root default-directory
          valsi-app--entries nil
          valsi-app--compact nil)
    (cl-letf (((symbol-function 'valsi-terminal-agent-list)
               (lambda (&optional _root) nil)))
      (valsi-app--render)
      (goto-char (point-min))
      (let ((overview (search-forward "Overview"))
            (artifacts (search-forward "Artifacts"))
            (project (search-forward "Project")))
        (should (< overview artifacts project)))
      (goto-char (point-min))
      (let ((case-fold-search nil))
        (should-not (re-search-forward "^[▾▸] Attention" nil t))
        (should-not (re-search-forward "^[▾▸] Agents" nil t)))
      (should-not (search-forward "Relevant artifacts" nil t)))))

(provide 'valsi-app-test)
;;; valsi-app-test.el ends here
