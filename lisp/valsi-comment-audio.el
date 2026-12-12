;;; valsi-comment-audio.el --- Local voice notes for review threads -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Samuel Schmidt
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Load PipeWire tools only on explicit request.  Capture the selection
;; before recording.  No recording or transcript is sent to any service.

;;; Code:

(require 'valsi-comments)

(defcustom valsi-comment-record-command '("pw-record" "--channels" "1" "--rate" "24000")
  "Command to record a WAV file until interrupted.
The last argument is the absolute file name.  No shell is involved."
  :type '(repeat string)
  :group 'valsi-comments)

(defcustom valsi-comment-play-command '("pw-play")
  "Command for local playback, followed by the WAV file name."
  :type '(repeat string)
  :group 'valsi-comments)

(defvar valsi-comment-audio--recording nil "Current recording process.")
(defvar valsi-comment-audio--player nil "Current playback process.")
(defconst valsi-comment-audio--indicator
  (propertize " REC · C-c n v " 'face 'valsi-attention-face))

(defun valsi-comment-audio--command (command file)
  "Build COMMAND with FILE as a single argument for local execution."
  (unless (and (car command) (executable-find (car command)))
    (user-error "Voice command unavailable: %s" (car command)))
  (append command (list file)))

(defun valsi-comment-audio--finish (process _event)
  "Finish or discard PROCESS after its exit notification."
  (when (and (eq process valsi-comment-audio--recording)
             (memq (process-status process) '(exit signal)))
    (setq valsi-comment-audio--recording nil
          global-mode-string (delq valsi-comment-audio--indicator global-mode-string))
    (force-mode-line-update t)
    (let ((source (process-get process 'source))
          (file (process-get process 'file))
          (intent (process-get process 'intent)))
      (cond
       ((and (eq intent 'save)
             (or (and (eq (process-status process) 'exit)
                      (zerop (process-exit-status process)))
                 (and (eq (process-status process) 'signal)
                      (= (process-exit-status process) 2)))
             (file-regular-p file) (> (file-attribute-size (file-attributes file)) 44))
        (condition-case err
            (with-current-buffer source
              (unless (and (equal (valsi-comments--file) (process-get process 'path))
                           (file-equal-p (file-name-directory file) valsi-comments-directory))
                (user-error "The review source changed"))
              (valsi-comments--add (process-get process 'anchor) "Voice note"
                                   (file-name-nondirectory file)))
          (error (message "Voice note kept at %s.  %s" file (error-message-string err)))))
       (t
        (when (file-exists-p file) (delete-file file))
        (message (if (eq intent 'discard) "Voice note discarded"
                   "Recording failed or was empty.  Check your input device")))))))

(defun valsi-comment-audio--discard ()
  "Stop and discard a recording when its source is closed."
  (let ((process valsi-comment-audio--recording))
    (when (and process (eq (process-get process 'source) (current-buffer)))
      (process-put process 'intent 'discard)
      (delete-process process))))

(defun valsi-comment-audio--start ()
  "Start recording a local voice note anchored at the current selection."
  (valsi-comments--ensure)
  (let* ((anchor (valsi-comments--anchor))
         (source (current-buffer))
         (path (valsi-comments--file))
         (default-directory (valsi-comment-store-directory))
         (file (make-temp-file (expand-file-name "voice-" default-directory) nil ".wav"))
         process)
    (unwind-protect
        (progn
          (setq process
                (make-process :name "valsi-record" :connection-type 'pipe
                              :command (valsi-comment-audio--command
                                        valsi-comment-record-command file)
                              :buffer nil :noquery nil :sentinel #'valsi-comment-audio--finish))
          (process-put process 'file file)
          (process-put process 'path path)
          (process-put process 'source source)
          (process-put process 'anchor anchor)
          (setq valsi-comment-audio--recording process)
          (add-hook 'valsi-comments-detach-hook #'valsi-comment-audio--discard nil t)
          (unless global-mode-string (setq global-mode-string '("")))
          (add-to-list 'global-mode-string valsi-comment-audio--indicator t)
          (force-mode-line-update t)
          (message "Recording.  C-c n v saves, C-u C-c n v discards"))
      (unless process (delete-file file)))))

;;;###autoload
(defun valsi-comment-voice (&optional discard)
  "Start recording at the selection, or stop and save the current voice note.
With prefix DISCARD, stop and delete the current recording."
  (interactive "P")
  (let ((process valsi-comment-audio--recording))
    (cond
     ((and discard (not process)) (user-error "No active voice note"))
     ((not process) (valsi-comment-audio--start))
     (discard (process-put process 'intent 'discard) (delete-process process))
     ((process-get process 'intent) (message "Finishing voice note"))
     (t (process-put process 'intent 'save)
        (interrupt-process process)))))

;;;###autoload
(defun valsi-comment-play ()
  "Play the selected comment's local recording or stop current playback."
  (interactive)
  (if (process-live-p valsi-comment-audio--player)
      (delete-process valsi-comment-audio--player)
    (let* ((audio (or (plist-get (valsi-comments--thread) :audio)
                      (user-error "No recording on this comment")))
           (default-directory (valsi-comment-store-directory))
           (file (expand-file-name audio default-directory)))
      (unless (file-readable-p file) (user-error "Recording is missing"))
      (setq valsi-comment-audio--player
            (make-process :name "valsi-play" :buffer nil :noquery t
                          :command (valsi-comment-audio--command valsi-comment-play-command file)
                          :sentinel (lambda (process _)
                                      (when (and (eq (process-status process) 'exit)
                                                 (not (zerop (process-exit-status process))))
                                        (message "Voice playback failed"))))))))

(provide 'valsi-comment-audio)
;;; valsi-comment-audio.el ends here
