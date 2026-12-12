;;; valsi-test-terminal.el --- Mock terminal fixture -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Shared named terminals backed by local pipes.

;;; Code:

(require 'valsi-terminal-agent)

(defmacro valsi-terminal-agent-test--with-root (&rest body)
  "Run BODY with ROOT bound to a temporary project and fake terminals."
  (declare (indent 0))
  `(let* ((root (file-name-as-directory
                 (file-truename (make-temp-file "valsi-agent-test-" t))))
          (default-directory root)
          (visits (frame-parameter nil 'valsi-agent-visits))
          (before (buffer-list))
          (valsi-project-root nil)
          (valsi-project-file nil)
          (valsi-project--loaded t)
          (valsi-project--roots nil)
          (valsi-project--saved-roots nil)
          (valsi-project-change-hook nil)
          (valsi-terminal-agent-change-hook nil)
          (valsi-terminal-agent--instances (make-hash-table :test #'equal)))
     (unwind-protect
         (cl-letf (((symbol-function 'valsi-terminal-agent--eat) #'ignore)
                   ((symbol-function 'valsi-terminal-agent--ensure-program)
                    (lambda (program _backend) program))
                   ((symbol-function 'project-current) #'ignore)
                   ((symbol-function 'eat-make)
                    (lambda (name &rest _)
                      (let ((buffer (generate-new-buffer name)))
                        (make-pipe-process :name name :buffer buffer :noquery t)
                        buffer))))
           (set-frame-parameter nil 'valsi-agent-visits nil)
           ,@body)
       (set-frame-parameter nil 'valsi-agent-visits visits)
       (dolist (buffer (seq-difference (buffer-list) before))
         (when (buffer-live-p buffer)
           (when-let* ((process (get-buffer-process buffer)))
             (delete-process process))
           (let ((kill-buffer-query-functions nil))
             (kill-buffer buffer))))
       (delete-directory root t))))

(provide 'valsi-test-terminal)
;;; valsi-test-terminal.el ends here
