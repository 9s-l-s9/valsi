;;; valsi-comment-media.el --- Locate reviews on pages and pictures -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Samuel Schmidt
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The viewers own their images, zoom, page transitions and selection.
;; Keep only the page, relative coordinates and any selected text.  Never
;; run text search or attach text markers to an image's binary data.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(declare-function image-display-size "image-mode" (spec &optional pixels frame))
(declare-function image-get-display-property "image-mode" ())
(declare-function image-mode-window-get "image-mode" (prop &optional winprops))
(declare-function image-set-window-vscroll "image-mode" (vscroll))
(declare-function image-set-window-hscroll "image-mode" (ncol))
(declare-function doc-view-goto-page "doc-view" (page))
(declare-function pdf-view-goto-page "pdf-view" (page &optional window))
(declare-function pdf-view-active-region-text "pdf-view" ())
(declare-function pdf-view-display-region "pdf-view" (&optional region rectangle-p style))
(declare-function pdf-view-deactivate-region "pdf-view" ())
(declare-function svg-create "svg" (width height &rest args))
(declare-function svg-embed "svg" (svg image image-type datap &rest args))
(declare-function svg-rectangle "svg" (svg x y width height &rest args))
(declare-function svg-image "svg" (svg &rest props))
(defvar pdf-view-active-region)
(defvar pdf-view--have-rectangle-region)
(defvar-local valsi-comment-media--revision nil "Cached buffer tick and source digest.")
(defvar-local valsi-comment-media--highlight nil "Transient picture highlight.")

(defun valsi-comment-media-kind ()
  "Return the current viewer's anchor kind, or nil for text."
  (cond ((derived-mode-p 'pdf-view-mode) "pdf")
        ((derived-mode-p 'doc-view-mode)
         (if (equal (downcase (or (file-name-extension buffer-file-name) "")) "pdf")
             "pdf" "document"))
        ((derived-mode-p 'image-mode) "image")))

(defun valsi-comment-media--hash ()
  "Fingerprint the source bytes once per revision, independently of zoom."
  (let ((tick (buffer-chars-modified-tick)))
    (unless (eq tick (car valsi-comment-media--revision))
      (setq valsi-comment-media--revision
            (cons tick (save-restriction
                         (widen)
                         (secure-hash 'sha256 (current-buffer))))))
    (cdr valsi-comment-media--revision)))

(defun valsi-comment-media-current-p (anchor)
  "Return non-nil when visual ANCHOR matches this viewer and file revision."
  (and (plist-get anchor :kind)
       (equal (valsi-comment-media-kind) (plist-get anchor :kind))
       (equal (valsi-comment-media--hash) (plist-get anchor :hash))))

(defun valsi-comment-media--page ()
  "Return the displayed page in the selected viewer window."
  ;; Both pdf-tools and DocView define their page macros in terms of
  ;; this window property.  Neither library is needed at compile time.
  (if (equal (valsi-comment-media-kind) "image") 1
    (or (image-mode-window-get 'page)
        (user-error "Wait for the document page to load"))))

(defun valsi-comment-media--fraction (value)
  "Clamp VALUE to a relative image coordinate."
  (max 0.0 (min 1.0 (float value))))

(defun valsi-comment-media--box (start end size)
  "Convert pixel START and END pairs to a relative box for image SIZE.
A click leaves a small target around the selected point."
  (let* ((x (/ (float (car start)) (car size)))
         (y (/ (float (cdr start)) (cdr size)))
         (u (/ (float (car end)) (car size)))
         (v (/ (float (cdr end)) (cdr size)))
         (dx (if (= x u) (/ 8.0 (car size)) 0))
         (dy (if (= y v) (/ 8.0 (cdr size)) 0)))
    (vconcat (mapcar #'valsi-comment-media--fraction
                     (list (- (min x u) dx) (- (min y v) dy)
                           (+ (max x u) dx) (+ (max y v) dy))))))

(defun valsi-comment-media--mouse-box (event)
  "Read the box indicated by mouse EVENT in the selected window."
  (let* ((start (event-start event))
         (end (event-end event))
         (image (posn-image start)))
    (unless (and image (equal image (posn-image end))
                 (eq (posn-window start) (posn-window end)))
      (user-error "Choose a point or drag within a single page or image"))
    (when (or (bound-and-true-p pdf-view-roll-minor-mode)
              (image-mode-window-get 'slice)
              (not (zerop (or (plist-get (cdr image) :rotation) 0))))
      (user-error "Use a single page or image without cropping or rotation"))
    (valsi-comment-media--box (posn-object-x-y start) (posn-object-x-y end)
                              (image-display-size image t))))

(defun valsi-comment-media-capture (&optional event)
  "Capture a page, native PDF selection or area indicated by EVENT."
  (let* ((kind (valsi-comment-media-kind))
         (region (and (not event) (derived-mode-p 'pdf-view-mode)
                      (bound-and-true-p pdf-view-active-region)))
         (page (or (car region) (valsi-comment-media--page)))
         (areas (cond (event (vector (valsi-comment-media--mouse-box event)))
                      (region (vconcat
                               (mapcar (lambda (edges)
                                         (vconcat (mapcar #'valsi-comment-media--fraction edges)))
                                       (cdr region))))
                      (t [])))
         (style (cond ((zerop (length areas)) "page")
                      ((or event (bound-and-true-p pdf-view--have-rectangle-region))
                       "rectangle")
                      (t "text")))
         (text (if (and region (equal style "text"))
                   (string-trim (string-join (pdf-view-active-region-text) "\n"))
                 "")))
    (list :kind kind :page page :areas areas :style style :quote text
          :hash (valsi-comment-media--hash))))

(defun valsi-comment-media-label (anchor &optional detailed)
  "Describe ANCHOR compactly or include all coordinates when DETAILED."
  (let ((place (if (equal (plist-get anchor :kind) "image")
                   "Image" (format "Page %d" (plist-get anchor :page))))
        (areas (plist-get anchor :areas)))
    (cond
     ((zerop (length areas)) place)
     ((not detailed)
      (if (equal (plist-get anchor :style) "text") place
        (let ((box (aref areas 0)))
          (format "%s · %.0f%%, %.0f%%" place
                  (* 50 (+ (aref box 0) (aref box 2)))
                  (* 50 (+ (aref box 1) (aref box 3)))))))
     (t
      (concat place " · "
              (mapconcat (lambda (area)
                           (apply #'format "%.1f%%,%.1f%%–%.1f%%,%.1f%%"
                                  (mapcar (lambda (v) (* 100 v)) area)))
                         areas " / "))))))

(defun valsi-comment-media-clear ()
  "Restore the underlying image before the next viewer command."
  (when (overlayp valsi-comment-media--highlight)
    (delete-overlay valsi-comment-media--highlight)
    (setq valsi-comment-media--highlight nil))
  (remove-hook 'pre-command-hook #'valsi-comment-media-clear t))

(defun valsi-comment-media--outline (spec size box)
  "Show a temporary outline over raster SPEC of SIZE at pixel BOX."
  (let* ((type (plist-get (cdr spec) :type))
         (data (plist-get (cdr spec) :data))
         (file (plist-get (cdr spec) :file)))
    (when (and (eq (car spec) 'image) (memq type '(png jpeg))
               (or data file) (image-type-available-p 'svg) (require 'svg nil t))
      (let ((svg (svg-create (car size) (cdr size))))
        (svg-embed svg (or data file) (format "image/%s" type) data
                   :width (car size) :height (cdr size))
        (svg-rectangle svg (nth 0 box) (nth 1 box)
                       (max 2 (- (nth 2 box) (nth 0 box)))
                       (max 2 (- (nth 3 box) (nth 1 box)))
                       :fill "#ffbf00" :fill-opacity 0.22
                       :stroke "#e36a00" :stroke-width 3)
        (let ((image (svg-image svg :scale 1))
              (ov (make-overlay (point-min) (point-max))))
          (setq valsi-comment-media--highlight ov)
          (overlay-put ov 'priority 100)
          (overlay-put ov 'window (selected-window))
          (overlay-put ov 'display image)
          (add-hook 'pre-command-hook #'valsi-comment-media-clear nil t))))))

(defun valsi-comment-media--focus-box (area outline)
  "Scroll to the center of relative AREA and optionally show an OUTLINE."
  (when-let* ((spec (image-get-display-property))
              ((consp spec))
              ((not (image-mode-window-get 'slice)))
              (size (image-display-size spec t)))
    (unless (zerop (or (plist-get (cdr spec) :rotation) 0))
      (user-error "Reset image rotation to visit this area"))
    (let* ((width (window-body-width nil t))
           (height (window-body-height nil t))
           (box (cl-mapcar (lambda (p n) (round (* p n))) (append area nil)
                           (list (car size) (cdr size) (car size) (cdr size))))
           (x (/ (+ (nth 0 box) (nth 2 box) (- width)) 2))
           (y (/ (+ (nth 1 box) (nth 3 box) (- height)) 2)))
      (image-set-window-hscroll
       (/ (max 0 (min x (- (car size) width))) (frame-char-width)))
      (image-set-window-vscroll (max 0 (min y (- (cdr size) height))))
      (when outline
        (valsi-comment-media--outline spec size box)))))

(defun valsi-comment-media-visit (anchor)
  "Visit visual ANCHOR in the selected window without editing its file."
  (unless (valsi-comment-media-current-p anchor)
    (user-error "The document changed.  Reattach the comment first"))
  (valsi-comment-media-clear)
  (let ((page (plist-get anchor :page))
        (areas (plist-get anchor :areas)))
    (cond
     ((derived-mode-p 'pdf-view-mode)
      (pdf-view-deactivate-region)
      (pdf-view-goto-page page (selected-window))
      (when (length> areas 0)
        (pdf-view-display-region
         (cons page (mapcar (lambda (edges) (append edges nil)) areas))
         (equal (plist-get anchor :style) "rectangle"))))
     ((derived-mode-p 'doc-view-mode)
      (doc-view-goto-page page)
      (unless (equal (valsi-comment-media--page) page)
        (user-error "The page is not available yet"))))
    (when (and (length> areas 0) (not (bound-and-true-p pdf-view-roll-minor-mode)))
      (valsi-comment-media--focus-box
       (aref areas 0) (and (not (derived-mode-p 'pdf-view-mode))
                           (equal (plist-get anchor :style) "rectangle"))))))

(provide 'valsi-comment-media)
;;; valsi-comment-media.el ends here
