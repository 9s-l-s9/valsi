;;; valsi-view.el --- View drivers (font-lock + tabulated-list) for Valsi -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Samuel Schmidt
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The client-side view driver.  Renders server/model output (a node tree)
;; into Emacs surfaces: font-lock keyword lists and `tabulated-list' agendas.
;; Faces live here so every grammar shares one visual vocabulary.

;;; Code:

(require 'tabulated-list)
(require 'cl-lib)
(require 'face-remap)
(require 'button)
(require 'subr-x)
(require 'transient)
(require 'valsi-node)
(require 'valsi-project)

(declare-function valsi--call-browse-editable "valsi" (fn))
(declare-function nerd-icons-codicon "nerd-icons" (icon-name &rest args))
(declare-function nerd-icons-mdicon "nerd-icons" (icon-name &rest args))
(defvar nerd-icons-font-family)
(defvar valsi-app-minimum-source-width)

;;;; Applying reviewed text

(defun valsi-view-apply-text (text &optional save)
  "Replace the accessible part of the current artifact with TEXT atomically.
Keep markers in unchanged text and respect preexisting read-only state.
When SAVE is non-nil, save the buffer as part of the same change group."
  (let ((edit (lambda ()
                (atomic-change-group
                  (replace-region-contents
                   (point-min) (point-max)
                   ;; Before Emacs 31 the replacement is a producer.
                   (if (>= emacs-major-version 31) text (lambda () text)))
                  (when save (save-buffer))))))
    (if (fboundp 'valsi--call-browse-editable)
        (valsi--call-browse-editable edit)
      (funcall edit))))

;;;; Faces

(defgroup valsi nil
  "Grammar-aware views for agent artifacts."
  :group 'text
  :prefix "valsi-")

(defcustom valsi-show-metadata nil
  "Show extra details such as timestamps, coordinates and summary counts.
By default Valsi keeps these out of the way.  Navigation, actions and
warnings remain visible.  Reopen a view after changing this setting."
  :type 'boolean
  :group 'valsi)

(defgroup valsi-faces nil
  "Faces for Valsi artifact views."
  :group 'valsi)

(defface valsi-title-face
  '((t :weight normal))
  "Compact label identifying a Valsi window."
  :group 'valsi-faces)

(defface valsi-section-face
  '((t :weight bold))
  "Headings and primary identifiers."
  :group 'valsi-faces)

(defface valsi-state-face
  '((((class color) (min-colors 89) (background light)) :foreground "#565656")
    (((class color) (min-colors 89) (background dark)) :foreground "#a9a69f")
    (t :inherit shadow))
  "Secondary labels, counts and excerpts."
  :group 'valsi-faces)

(defface valsi-attention-face
  '((((class color) (min-colors 89) (background light)) :foreground "#7a3a2e" :weight bold)
    (((class color) (min-colors 89) (background dark)) :foreground "#d98a78" :weight bold)
    (t :inherit warning :weight bold))
  "State requiring attention, also indicated by text or a marker."
  :group 'valsi-faces)

(defface valsi-action-face
  '((t :underline nil))
  "Links and mouse actions in Valsi."
  :group 'valsi-faces)

(defface valsi-hover-face
  '((t :underline t))
  "Action under the pointer in a Valsi panel."
  :group 'valsi-faces)

(defface valsi-key-face
  '((t :weight normal))
  "Key sequences in command lists and legends."
  :group 'valsi-faces)

(defface valsi-current-row-face
  '((((class color) (min-colors 89) (background light)) :background "#ededed" :extend t)
    (((class color) (min-colors 89) (background dark)) :background "#303030" :extend t)
    (t :inherit highlight))
  "Current row in a read-only Valsi panel."
  :group 'valsi-faces)

(defface valsi-open-face
  '((t :inherit valsi-state-face))
  "Face for an open task's checkbox."
  :group 'valsi-faces)

(defface valsi-in-progress-face
  '((t :inherit valsi-section-face :underline t))
  "Face for an in-progress task's checkbox."
  :group 'valsi-faces)

(defface valsi-done-face
  '((t :inherit valsi-state-face :strike-through nil))
  "Face for a completed task line (dimmed)."
  :group 'valsi-faces)

(defface valsi-done-box-face
  '((t :inherit valsi-state-face))
  "Face for a done checkbox marker."
  :group 'valsi-faces)

(defface valsi-cancelled-face
  '((t :inherit valsi-state-face :strike-through t))
  "Face for a cancelled task."
  :group 'valsi-faces)

(defface valsi-unknown-face
  '((t :inherit error :weight bold))
  "Face for an unknown checkbox state char (surfaced, not fixed)."
  :group 'valsi-faces)

(defface valsi-id-face
  '((t :inherit valsi-state-face))
  "Face for a task id."
  :group 'valsi-faces)

(defface valsi-tag-face
  '((t :inherit valsi-state-face))
  "Face for a bracketed tag."
  :group 'valsi-faces)

(defface valsi-story-face
  '((t :inherit valsi-state-face))
  "Face for a user-story tag."
  :group 'valsi-faces)

(defface valsi-dep-face
  '((t :inherit valsi-state-face :slant italic))
  "Face for an inline dependency clause."
  :group 'valsi-faces)

(defface valsi-trace-face
  '((t :inherit valsi-action-face :underline t))
  "Face for a trace / requirement / path reference."
  :group 'valsi-faces)

(defface valsi-meta-face
  '((t :inherit valsi-state-face))
  "Face for a group/task meta field label."
  :group 'valsi-faces)

(defface valsi-emphasis-face
  '((t :inherit valsi-section-face))
  "Face for imperative emphasis markers (IMPORTANT / YOU MUST)."
  :group 'valsi-faces)

(defface valsi-link-face
  '((t :inherit valsi-action-face :underline t))
  "Face for a wiki-style [[link]] or @import."
  :group 'valsi-faces)

(defface valsi-frontmatter-key-face
  '((t :inherit valsi-section-face))
  "Face for a frontmatter key."
  :group 'valsi-faces)

;;;; Icons

(defcustom valsi-icon-style 'auto
  "How to display small markers in Valsi views.
Auto uses the optional `nerd-icons' package and its font on graphical
frames.  Fall back to single-column Unicode signs where available.
Nil keeps the original text markers.  Reopen views after changing this."
  :type '(choice (const :tag "Automatic" auto)
                 (const :tag "Unicode only" unicode)
                 (const :tag "Plain text" nil))
  :group 'valsi)

(defvar valsi-view--checked-icons nil
  "Whether Valsi already looked for the optional icon library.")

(defun valsi-view--nerd-icon (name)
  "Return the optional Nerd Font glyph for NAME when usable here."
  ;; Installed versions can lack individual icons.  Missing fonts and
  ;; unsupported glyphs must never prevent an agent list from opening.
  (when (and (eq valsi-icon-style 'auto) (display-graphic-p))
    (ignore-errors
      ;; Do not search the load path on every agent status update.
      (unless valsi-view--checked-icons
        (setq valsi-view--checked-icons t)
        (require 'nerd-icons nil t))
      (when-let* (((featurep 'nerd-icons))
                  (font (find-font (font-spec :family nerd-icons-font-family)))
                  (glyph (cond
                          ;; Match the one-space indent of headings without a toggle.
                          ((string-prefix-p "nf-cod-chevron_" name)
                           (nerd-icons-codicon name :height 0.65))
                          ((string-prefix-p "nf-cod-" name)
                           (nerd-icons-codicon name :height 0.9))
                          (t (nerd-icons-mdicon name :height 0.9))))
                  ((font-has-char-p font (aref glyph 0))))
        glyph))))

(defun valsi-view-icon (name unicode text face)
  "Display NAME or single-column UNICODE over TEXT using FACE.
Keep TEXT for copying, searching and plain display.  UNICODE may be nil
when no standard character suggests the same action."
  (let* ((icon (valsi-view--nerd-icon name))
         (glyph (or icon (and valsi-icon-style unicode
                              (= (string-width unicode) 1)
                              (char-displayable-p (aref unicode 0))
                              unicode)))
         (marker (propertize text 'face face)))
    (when glyph
      (setq glyph (copy-sequence glyph))
      (add-face-text-property 0 (length glyph) face t glyph)
      ;; Keep the accent color without emboldening the icon's strokes.
      (add-face-text-property 0 (length glyph) '(:weight normal) nil glyph)
      ;; The same buffer can also be displayed on a terminal frame.
      (put-text-property 0 (length marker) 'display
                         (if icon `(when (display-graphic-p) . ,glyph) glyph)
                         marker))
    marker))

(defun valsi-view-fold-marker (expanded)
  "Return a disclosure mark for an EXPANDED or folded heading."
  (if expanded
      (valsi-view-icon "nf-cod-chevron_down" "⌄" "▾" 'valsi-state-face)
    (valsi-view-icon "nf-cod-chevron_right" "›" "▸" 'valsi-state-face)))

;;;; Read-only views

(defvar-local valsi-view--panel nil
  "Title of the current Valsi panel, if any.")

(defconst valsi-view--title
  (propertize " Valsi " 'face 'valsi-title-face)
  "Pre-propertized common label for Valsi headers.")

(defun valsi-view-title ()
  "Return the common label for Valsi headers."
  valsi-view--title)

(defconst valsi-view--panel-icons
  '((valsi-agents-mode           "nf-cod-source_control"  "⑂")
    (valsi-app-mode              "nf-cod-folder_opened"   "⌂")
    (valsi-projects-mode         "nf-cod-layers"          "◇")
    (valsi-comments-panel-mode   "nf-cod-edit"            "✎")
    (valsi-plan-review-mode      "nf-cod-check_all"       "✓")
    (valsi-outline-mode          "nf-cod-list_tree"       "⋔")
    (valsi-view-list-mode        "nf-cod-list_unordered"  "≡")
    (valsi-app-command-rail-mode "nf-cod-key"             "⌥")
    (valsi-keys-mode             "nf-cod-key"             "⌥")
    (special-mode                "nf-cod-search"          "⌕"))
  "Mode, Nerd Font icon and Unicode alternative for each Valsi panel.")

(defun valsi-view--panel-title ()
  "Use the panel icon in place of the repeated Valsi label."
  (if-let* ((icon (alist-get major-mode valsi-view--panel-icons)))
      (let ((pad (propertize " " 'face 'valsi-title-face)))
        (concat pad (propertize (valsi-view-icon (car icon) (cadr icon)
                                                "Valsi" 'valsi-title-face)
                                'help-echo "Valsi")
                pad))
    (valsi-view-title)))

(defun valsi-view-setup-panel (&optional title)
  "Style a Valsi-owned panel and optionally install its TITLE.
Keep table column headers, document fonts and terminal metrics intact."
  (face-remap-set-base 'button 'valsi-action-face)
  (face-remap-set-base 'highlight 'valsi-hover-face)
  (face-remap-set-base 'hl-line 'valsi-current-row-face)
  (face-remap-set-base 'tabulated-list-fake-header 'valsi-section-face)
  (setq-local line-spacing 0.18
              valsi-view--panel (or title "Dashboard"))
  (when title
    (setq-local header-line-format
                (concat (valsi-view--panel-title) "  "
                        (propertize title 'face 'valsi-section-face)))))

;;;; Short legends

(defvar-local valsi-view--legend nil
  "Key and label pairs grouped by row at the end of this panel.")

(defun valsi-view--draw-legend ()
  "Append this panel's short legend, with a link to the full reference."
  (let ((start (point)))
    (insert "\n")
    (dolist (row valsi-view--legend)
      (insert " ")
      (cl-loop for (key label . rest) on row by #'cddr do
               (let ((column (current-column)) (beg (point)))
                 (insert key " " label)
                 (when (equal key "H")
                   (make-text-button beg (point) 'follow-link t
                                     'help-echo "Show all keys"
                                     'action (lambda (_) (valsi-help))))
                 (put-text-property beg (+ beg (length key)) 'face 'valsi-key-face)
                 (put-text-property (+ beg (length key)) (point) 'face 'valsi-state-face)
                 (when rest
                   (insert (make-string (max 2 (- (+ column 14) (current-column))) ?\s)))))
      (insert "\n"))
    (put-text-property start (point) 'valsi-legend t)))

(defun valsi-view--set-key-hints (symbol enabled)
  "Set SYMBOL to ENABLED and update only the footers of open panels."
  (set-default symbol enabled)
  (dolist (buffer (buffer-list))
    (with-current-buffer buffer
      (when valsi-view--legend
        (save-excursion
          (save-restriction
            (widen)
            (let ((inhibit-read-only t)
                  (present (and (> (point-max) (point-min))
                                (get-text-property (1- (point-max)) 'valsi-legend))))
              (goto-char (point-max))
              (cond
               ((and enabled (not present)) (valsi-view--draw-legend))
               ((and present (not enabled))
                (delete-region (or (previous-single-property-change (point) 'valsi-legend)
                                   (point-min))
                               (point))))
              (set-buffer-modified-p nil)))))))
  (force-mode-line-update t))

(defcustom valsi-show-key-hints t
  "Display short key legends in panels and hints in Valsi headers.
Use Customize or `valsi-toggle-key-hints' to update open panels too.
The optional command rail has its own setting, `valsi-app-auto-command-rail'."
  :type 'boolean
  :set #'valsi-view--set-key-hints
  :group 'valsi)

(defun valsi-toggle-key-hints ()
  "Show or hide short key hints without changing the active bindings."
  (interactive)
  (valsi-view--set-key-hints 'valsi-show-key-hints (not valsi-show-key-hints))
  (message "Valsi key hints %s" (if valsi-show-key-hints "on" "off")))

(defun valsi-view-insert-legend (&rest rows)
  "Finish a panel with ROWS of alternating keys and labels."
  (setq valsi-view--legend rows)
  (when valsi-show-key-hints (valsi-view--draw-legend)))

;;;; Contextual key reference

(defvar-local valsi-view-help-source nil
  "Buffer whose bindings a command rail describes.")

(defvar-local valsi-view-key-command-function nil
  "Optional function mapping a key description and binding to its action.
Return nil to omit a binding that is unavailable in this context.")

(defun valsi-view--key-bindings ()
  "Return live Valsi bindings as pairs of key descriptions and commands.
Only inspect maps owned by Valsi.  Check each key in the current buffer
to account for modal editors, local overrides and remappings."
  (let ((maps (when valsi-view--panel (list (current-local-map))))
        bindings)
    (dolist (entry minor-mode-map-alist)
      (when (and (memq (car entry) '(valsi-global-mode valsi-artifact-minor-mode
                                    valsi-browse-mode valsi-comments-mode
                                    valsi-terminal-agent-mode))
                 (boundp (car entry)) (symbol-value (car entry)))
        (push (cdr entry) maps)))
    (dolist (map maps)
      (pcase-dolist (`(,prefix . ,submap) (accessible-keymaps map))
        ;; Skip the inherited special-mode and tabulated-list bindings.
        (unless (equal prefix [remap])
          (map-keymap-internal
           (lambda (event binding)
             (when (and (symbolp binding) (commandp binding)
                        (not (memq event '(tab wheel-down wheel-up mouse-4 mouse-5))))
               (let* ((keys (vconcat prefix (vector event)))
                      (key (key-description keys))
                      (action (if valsi-view-key-command-function
                                  (funcall valsi-view-key-command-function key binding)
                                binding)))
                 (when (and action (eq binding (key-binding keys)))
                   (cl-pushnew (cons key action) bindings :test #'equal)))))
           submap))))
    (sort bindings (lambda (a b) (string< (car a) (car b))))))

(defun valsi-view--key-row (key command)
  "Insert KEY and a compact link to the documentation of COMMAND."
  (let* ((name (symbol-name command))
         (label (replace-regexp-in-string
                 "\\`valsi-\\(?:agents-\\|comments-\\|app-\\|terminal-agent-\\|view-\\|plan-review-\\)?"
                 "" name))
         (start (point)))
    (insert (format "  %-8s  " key))
    (insert (replace-regexp-in-string "-" " " label))
    (make-text-button start (point) 'face nil 'follow-link t
                      'help-echo (concat "Describe " name)
                      'action (lambda (_) (describe-function command)))
    (put-text-property start (+ start 2 (length key)) 'face 'valsi-key-face)
    (insert "\n")))

(defun valsi-view--help-display ()
  "Choose a side for help without squeezing the editing window."
  (let ((windows (window-list nil 'nomini))
        (minimum (if (boundp 'valsi-app-minimum-source-width)
                     valsi-app-minimum-source-width 68)))
    (if (or (seq-some (lambda (w) (eq (window-parameter w 'window-side) 'right))
                      windows)
            (seq-every-p (lambda (w) (or (window-parameter w 'window-side)
                                         (>= (window-body-width w) (+ 42 minimum))))
                         windows))
        '((display-buffer-reuse-window display-buffer-in-side-window)
          (side . right) (slot . 2) (window-width . 40))
      '((display-buffer-reuse-window display-buffer-in-side-window)
        (side . bottom) (slot . 2) (window-height . 0.4)))))

(defvar valsi-keys-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "H") #'quit-window)
    (define-key map (kbd "L") #'valsi-toggle-key-hints)
    (define-key map (kbd "q") #'quit-window)
    (define-key map (kbd "n") #'forward-button)
    (define-key map (kbd "p") #'backward-button)
    map)
  "Keymap for the contextual key reference.")

(define-derived-mode valsi-keys-mode special-mode "Valsi-Keys"
  "Inspect the active Valsi keys and visit command documentation."
  (valsi-view-setup-panel "Keys")
  (setq-local word-wrap t truncate-lines nil truncate-partial-width-windows nil)
  (hl-line-mode 1))

;;;###autoload
(defun valsi-help ()
  "List available Valsi keys here.  Click a row or press RET for details."
  (interactive)
  (let* ((source (or valsi-view-help-source (current-buffer)))
         (bindings (and (buffer-live-p source)
                        (with-current-buffer source (valsi-view--key-bindings)))))
    (unless bindings (user-error "No Valsi bindings in this buffer"))
    (let ((buffer (get-buffer-create "*Valsi Keys*")))
      (with-current-buffer buffer
        (valsi-keys-mode)
        (let ((inhibit-read-only t))
          (erase-buffer)
          (insert (propertize "  RET details   " 'face 'valsi-state-face))
          (insert-text-button "L legend" 'follow-link t
                              'action (lambda (_) (valsi-toggle-key-hints)))
          (insert (propertize "   q back\n\n" 'face 'valsi-state-face))
          (let ((groups (seq-group-by (lambda (pair)
                                        (string-prefix-p "C-c n " (car pair)))
                                      bindings)))
            (dolist (prefix '(nil t))
              (when (and prefix (alist-get nil groups) (alist-get t groups))
                (insert "\n"))
              (pcase-dolist (`(,key . ,command) (alist-get prefix groups))
                (valsi-view--key-row key command))))
          (goto-char (point-min))
          (forward-line 2)
          (set-buffer-modified-p nil)))
      (pop-to-buffer buffer (valsi-view--help-display)))))

;;;; Native application sections

(defvar-local valsi-view-section-state nil
  "Hash table mapping stable section identifiers to expanded state.")

(defun valsi-view-section-expanded-p (id &optional default)
  "Return whether section ID is expanded, using DEFAULT when unseen."
  (unless (hash-table-p valsi-view-section-state)
    (setq valsi-view-section-state (make-hash-table :test #'equal)))
  (if (eq (gethash id valsi-view-section-state 'valsi-unseen) 'valsi-unseen)
      default
    (gethash id valsi-view-section-state)))

(defvar-local valsi-view-section-render-function nil
  "Function re-rendering the current sectioned buffer after a fold toggle.
Nil falls back to `revert-buffer'.")

(defun valsi-view-toggle-section ()
  "Toggle the native Valsi section at point."
  (interactive)
  (let* ((start (line-beginning-position))
         (id (get-text-property start 'valsi-section-id)))
    (unless id (user-error "No collapsible section at point"))
    ;; Before the first toggle, only the rendered heading knows its default.
    (puthash id (not (get-text-property start 'valsi-section-expanded))
             valsi-view-section-state)
    (if valsi-view-section-render-function
        (funcall valsi-view-section-render-function)
      (revert-buffer))))

(defun valsi-view-insert-section (id title body &optional summary default)
  "Insert collapsible section ID named TITLE, followed by BODY.
SUMMARY is quiet text placed on the heading row.  DEFAULT controls the initial
expanded state.  BODY is a function called with no arguments."
  (let ((expanded (valsi-view-section-expanded-p id default))
        (start (point)))
    (insert (valsi-view-fold-marker expanded) " ")
    (insert (propertize title 'face 'valsi-section-face))
    (when (and summary (not (string-empty-p summary)))
      (insert "  ")
      (let ((beg (point)))
        (insert summary)
        ;; A folded section can carry the only visible request for input.
        (add-face-text-property beg (point) 'valsi-state-face t)))
    (insert "\n")
    (add-text-properties
     start (point)
     `(valsi-section-id ,id valsi-section-expanded ,expanded
                       valsi-row-id ,(format "section:%s" id)
                       mouse-face highlight help-echo "TAB toggles section"))
    (when expanded (funcall body))))

;;;; Semantic outline: the one compressed view over artifact node trees
;;
;; The `valsi-node' tree is the single underlying data structure for every
;; compressed presentation of an artifact.  This renderer is its single
;; sectioned presentation, shared by the contextual sidebar (shallow) and
;; the full outline view (deep).  Family-specific tabulated dashboards are
;; not part of default navigation.

(defun valsi-view--outline-label (node)
  "Return the row label for NODE."
  (let ((id (or (valsi-node-prop node :id)
                (valsi-node-prop node :name)
                (valsi-node-prop node :title)))
        (state (valsi-node-prop node :state)))
    (concat (if id (format "%s" id)
              (capitalize (symbol-name (valsi-node-type node))))
            (if state (format " · %s" state) ""))))

(defun valsi-view--outline-jump (button)
  "Select the source artifact of BUTTON and move point to its node."
  (let ((source (button-get button 'valsi-source))
        (pos (button-get button 'valsi-pos)))
    (unless (buffer-live-p source)
      (user-error "The source artifact buffer is gone"))
    (if-let* ((window (get-buffer-window source t)))
        (select-window window)
      (switch-to-buffer source))
    (when pos
      (when (or (< pos (point-min)) (> pos (point-max)))
        (widen))
      (goto-char pos))))

(defun valsi-view--outline-entry-nodes (tree)
  "Return TREE's children, descending through singleton wrapper nodes.
A document usually has one top-level group; its children are the outline."
  (let ((children (valsi-node-children tree)))
    (while (and (= (length children) 1)
                (valsi-node-children (car children)))
      (setq children (valsi-node-children (car children))))
    children))

(defun valsi-view-insert-outline (tree source &optional depth row-limit)
  "Insert outline rows for TREE's children, jumping into artifact SOURCE.
DEPTH limits nesting (default 2); ROW-LIMIT truncates each level."
  (valsi-view--insert-outline-nodes
   (valsi-view--outline-entry-nodes tree) source (or depth 2) row-limit 0
   (make-hash-table :test #'equal)))

(defun valsi-view--outline-node-visible-p (node)
  "Return non-nil when NODE is a real outline entry.
Untitled, stateless leaves are structural noise, not outline entries."
  (or (valsi-node-prop node :id)
      (valsi-node-prop node :name)
      (valsi-node-prop node :title)
      (valsi-node-prop node :state)
      (valsi-node-children node)))

(defun valsi-view--insert-outline-nodes
    (nodes source depth row-limit indent seen)
  "Insert outline rows for NODES from SOURCE at INDENT.
See `valsi-view-insert-outline' for DEPTH and ROW-LIMIT.  SEEN counts
row ids already used, so repeated labels still get unique row ids."
  (let* ((nodes (seq-filter #'valsi-view--outline-node-visible-p nodes))
         (visible (if row-limit (seq-take nodes row-limit) nodes)))
    (dolist (node visible)
      (let* ((start (point))
             (label (valsi-view--outline-label node))
             (id (format "outline:%d:%s" indent label))
             (count (gethash id seen 0)))
        (puthash id (1+ count) seen)
        (insert (make-string (+ 2 (* 2 indent)) ?\s))
        (insert-text-button
         label
         'follow-link t
         'help-echo "RET jumps to this node in the artifact"
         'valsi-source source
         'valsi-pos (valsi-node-beg node)
         'action #'valsi-view--outline-jump)
        (insert "\n")
        (add-text-properties
         start (point)
         `(valsi-row-id ,(if (zerop count) id
                             (format "%s:%d" id count)))))
      (when (> depth 1)
        (valsi-view--insert-outline-nodes
         (valsi-node-children node) source (1- depth) row-limit (1+ indent)
         seen)))
    (when (and row-limit (> (length nodes) row-limit))
      (insert (propertize
               (format "%s… %d more\n"
                       (make-string (+ 2 (* 2 indent)) ?\s)
                       (- (length nodes) row-limit))
               'face 'valsi-state-face)))))

(defun valsi-view--row-anchor (position)
  "Return the semantic row, line, and column at POSITION."
  (save-excursion
    (goto-char position)
    (list (get-text-property (line-beginning-position) 'valsi-row-id)
          (line-number-at-pos)
          (current-column))))

(defun valsi-view--row-anchor-position (anchor)
  "Return the position matching ANCHOR from `valsi-view--row-anchor'."
  (pcase-let ((`(,row ,line ,column) anchor))
    (save-excursion
      (goto-char (point-min))
      (let ((match (and row
                        (text-property-search-forward
                         'valsi-row-id row #'equal))))
        (if match
            (goto-char (prop-match-beginning match))
          (forward-line (1- (min line (line-number-at-pos (point-max)))))))
      (move-to-column column)
      (point))))

(defun valsi-view-preserving-render (render)
  "Call RENDER while preserving semantic point, column, and window start.
Every window showing the buffer keeps its own window point."
  (let* ((anchor (valsi-view--row-anchor (point)))
         (windows (mapcar (lambda (window)
                            (list window (window-start window)
                                  (valsi-view--row-anchor
                                   (window-point window))))
                          (get-buffer-window-list (current-buffer) nil t)))
         (inhibit-read-only t))
    (funcall render)
    (goto-char (valsi-view--row-anchor-position anchor))
    (pcase-dolist (`(,window ,start ,window-anchor) windows)
      (when (window-live-p window)
        (set-window-point window
                          (valsi-view--row-anchor-position window-anchor))
        (set-window-start window (min start (point-max)) t)))))

;;;; Font-lock installation

(defun valsi-view-set-font-lock (keywords)
  "Install grammar KEYWORDS into the current buffer's font-lock."
  (when (bound-and-true-p valsi-view--installed-keywords)
    (font-lock-remove-keywords nil valsi-view--installed-keywords))
  (setq-local valsi-view--installed-keywords keywords)
  (when keywords
    (font-lock-add-keywords nil keywords 'append))
  (when font-lock-mode
    ;; Redisplay fontifies visible text; enabling a view should not eagerly
    ;; fontify an entire large artifact before the first frame can be drawn.
    (font-lock-flush)))

(defvar-local valsi-view--installed-keywords nil
  "The keyword list currently installed by Valsi, for clean removal.")

;;;; Source-scoped diagnostic views

(defmacro valsi-view-with-result-buffer (name &rest body)
  "Render BODY in a source-specific result buffer based on NAME.
Keep project navigation and directory context associated with the source."
  (declare (indent 1) (debug (form body)))
  (let ((source (make-symbol "source")))
    `(let ((,source (current-buffer)))
       (with-current-buffer
           (get-buffer-create
            (format "%s <%s>" ,name
                    (with-current-buffer ,source
                      (if buffer-file-name (abbreviate-file-name buffer-file-name)
                        (buffer-name)))))
         (let ((inhibit-read-only t)) ,@body)
         (setq valsi-view--source-buffer ,source
               default-directory (buffer-local-value 'default-directory ,source)
               valsi-project-root (with-current-buffer ,source (valsi-project-current-root)))
         (valsi-view-setup-panel "Results")
         (use-local-map (make-sparse-keymap))
         (set-keymap-parent (current-local-map) special-mode-map)
         (local-set-key (kbd "H") #'valsi-help)
         (local-set-key (kbd "P") #'valsi-projects)
         (local-set-key (kbd "w") #'valsi-project-switch)
         (local-set-key (kbd "M-n") #'valsi-project-menu)
         (local-set-key (kbd "?") #'valsi-project-menu)
         (set-buffer-modified-p nil)))))

;;;; Tabulated-list agenda factory

(defvar-local valsi-view--refresh-fn nil
  "Buffer-local function recomputing tabulated entries for refresh.")

(defvar-local valsi-view--source-buffer nil
  "Artifact buffer whose context produced this table.")

(defun valsi-view-visit-source ()
  "Visit the current row's position in the table's source artifact."
  (interactive)
  (let ((position (tabulated-list-get-id)))
    (unless (integer-or-marker-p position)
      (user-error "This row has no source position"))
    (unless (buffer-live-p valsi-view--source-buffer)
      (user-error "The table's source buffer has been closed"))
    (pop-to-buffer valsi-view--source-buffer)
    (when (or (< position (point-min)) (> position (point-max)))
      (widen))
    (goto-char position)
    (beginning-of-line)))

(defun valsi-view-fold-at-point ()
  "Fold the current section, or explain that the view has no foldable row."
  (interactive)
  (if (get-text-property (line-beginning-position) 'valsi-section-id)
      (valsi-view-toggle-section)
    (user-error "No foldable section at point")))

(transient-define-prefix valsi-view-menu ()
  "Valsi dashboard command menu."
  [["Navigate"
    ("n" "next row" valsi-view-list-next)
    ("p" "previous row" valsi-view-list-previous)
    ("TAB" "fold" valsi-view-fold-at-point)]
   ["View"
    ("P" "projects" valsi-projects)
    ("w" "switch project" valsi-project-switch)
    ("g" "refresh" revert-buffer)
    ("q" "back" quit-window)]])

(define-obsolete-function-alias 'valsi-view-list-help 'valsi-view-menu "1.1")

(defun valsi-view-list-next ()
  "Move to the next dashboard row."
  (interactive)
  (forward-line 1)
  (beginning-of-line))

(defun valsi-view-list-previous ()
  "Move to the previous dashboard row."
  (interactive)
  (forward-line -1)
  (beginning-of-line))

(defvar valsi-view-list-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map tabulated-list-mode-map)
    (define-key map (kbd "H") #'valsi-help)
    (define-key map (kbd "n") #'valsi-view-list-next)
    (define-key map (kbd "p") #'valsi-view-list-previous)
    (define-key map (kbd "TAB") #'valsi-view-fold-at-point)
    (define-key map (kbd "<tab>") #'valsi-view-fold-at-point)
    (define-key map (kbd "g") #'revert-buffer)
    (define-key map (kbd "?") #'valsi-view-menu)
    (define-key map (kbd "SPC") #'valsi-view-menu)
    (define-key map (kbd "M-n") #'valsi-view-menu)
    (define-key map (kbd "P") #'valsi-projects)
    (define-key map (kbd "w") #'valsi-project-switch)
    (define-key map (kbd "q") #'quit-window)
    map)
  "Universal Browse bindings inherited by tabulated Valsi views.")

(define-derived-mode valsi-view-list-mode tabulated-list-mode "Valsi-List"
  "Base mode for Valsi tabulated agenda/dashboard views."
  (valsi-view-setup-panel (unless tabulated-list-use-header-line "Dashboard"))
  (use-local-map (copy-keymap valsi-view-list-mode-map))
  (setq tabulated-list-padding 1)
  (add-hook 'tabulated-list-revert-hook #'valsi-view--revert nil t))

(defun valsi-view--revert ()
  "Recompute entries via the buffer-local refresh function."
  (when valsi-view--refresh-fn
    (unless (buffer-live-p valsi-view--source-buffer)
      (user-error "The table's source buffer has been closed"))
    (let ((refresh valsi-view--refresh-fn))
      (setq tabulated-list-entries
            (with-current-buffer valsi-view--source-buffer
              (save-excursion
                (save-restriction
                  (widen)
                  (funcall refresh))))))))

(defun valsi-view-tabulated (name columns entries &optional refresh-fn sort-key)
  "Pop up a tabulated-list buffer NAME with COLUMNS and ENTRIES.
COLUMNS is a vector of (HEADER WIDTH SORT).  ENTRIES is a
`tabulated-list-entries' value.  REFRESH-FN, if given, recomputes ENTRIES on
revert in the originating buffer.  SORT-KEY optionally sets the initial
sort column.  Reopening the same table preserves sorting and selection.
Returns the buffer."
  (let ((buf (get-buffer-create
              (if buffer-file-name
                  (format "%s <%s>" name (abbreviate-file-name buffer-file-name))
                name)))
        (source (current-buffer)))
    (with-current-buffer buf
      (unless (and (derived-mode-p 'valsi-view-list-mode)
                   (eq valsi-view--source-buffer source)
                   (equal tabulated-list-format columns))
        (valsi-view-list-mode)
        (setq tabulated-list-sort-key sort-key))
      (setq valsi-view--source-buffer source
            valsi-project-root (with-current-buffer source (valsi-project-current-root))
            default-directory (buffer-local-value 'default-directory source))
      (local-set-key (kbd "RET") #'valsi-view-visit-source)
      (setq tabulated-list-format columns)
      (setq valsi-view--refresh-fn refresh-fn)
      (setq tabulated-list-entries entries)
      (tabulated-list-init-header)
      (tabulated-list-print t))
    (switch-to-buffer buf)
    buf))

(provide 'valsi-view)
;;; valsi-view.el ends here
