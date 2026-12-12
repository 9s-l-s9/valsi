;;; valsi-status-test.el --- Terminal status tests -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Exercise framing, dialog priority and the real Eat process boundary.

;;; Code:

(require 'ert)
(require 'valsi-test-terminal)

(ert-deftest valsi-status-split-frames-and-query ()
  "Recognize both terminators at every split and ignore echoed replies."
  (let ((data (concat "working, blocked\e[31mhello\e[0m\e]7501;?\e\\"
                      valsi-status--reply "\e]7501;app=codex:state=working\a"
                      "\e]7501;state=blocked:id=startup/trust:kind=permission\e\\"
                      "\e]7501;state=clear:id=startup\a\e]133;A\a"
                      "\e]7501;state=done\a\ec")))
    (dotimes (index (1+ (length data)))
      (let ((reader (valsi-status--make)) statuses (probes 0))
        (dolist (part (list (substring data 0 index) (substring data index)))
          (valsi-status--scan reader part
                              (lambda (event) (push (valsi-status--update reader event) statuses))
                              (lambda () (cl-incf probes))))
        (should (= probes 1))
        (should (equal (nreverse statuses)
                       '((working nil) (blocked "Permission requested")
                         (working nil) nil (done nil) nil)))))))

(ert-deftest valsi-status-bounds-and-privacy ()
  "Keep arbitrary text out of the roster and reject invalid records."
  (should (equal (valsi-status--parse "state=idle:state=blocked:msg=aGVsbG8:kind=auth")
                 '("" blocked "Sign-in required")))
  (dolist (body (list "state=done:id=bad//path" "state=idle:id=bad space"
                      "state=unknown" "state=WORKING" "id=only"
                      "state=done:msg=YQo=" "state=idle:title=%%"
                      "state=done:msg=/w==" "state=working:msg=a"
                      (concat "state=idle:app=" (make-string 33 ?a))))
    (should-not (valsi-status--parse body)))
  (let ((reader (valsi-status--make)) events)
    (valsi-status--scan reader (concat "\e]7501;state=done:msg=" (make-string 4200 ?a))
                        #'ignore #'ignore)
    (should (string-empty-p (valsi-status--reader-tail reader)))
    (valsi-status--scan reader "\a\e]7501;state=error\e\\" (lambda (e) (push e events)) #'ignore)
    (should (equal events '(("" error nil))))
    (dotimes (i 80)
      (valsi-status--update reader (list (number-to-string i) 'working nil)))
    (should (= 64 (length (valsi-status--reader-records reader))))
    (should-not (assoc "0" (valsi-status--reader-records reader)))))

(ert-deftest valsi-status-process-isolation-and-failed-turns ()
  "Only the reporting process changes state, without losing output."
  (valsi-terminal-agent-test--with-root
    (save-window-excursion
      (let* ((a (valsi-terminal-agent--start root "one" 'codex))
             (b (valsi-terminal-agent--start root "two" 'claude))
             (buffer (valsi-terminal-agent-instance-buffer a))
             (proc (get-buffer-process buffer))
             (raw "hello\e]7501;state=error\aworld"))
        (funcall (process-filter proc) proc raw)
        (should (equal (with-current-buffer buffer (buffer-string)) raw))
        (should (eq (valsi-terminal-agent-instance-status a) 'error))
        (should-not (valsi-terminal-agent-instance-status b))
        (should (valsi-terminal-agent-attention-p a))
        (valsi-terminal-agent-show a)
        (funcall (process-filter proc) proc raw)
        (should-not (valsi-terminal-agent-attention-p a))
        (funcall (process-filter proc) proc "\e]7501;state=working\a\e]7501;state=error\a")
        (should (valsi-terminal-agent-attention-p a))
        (remhash (cons root "one") valsi-terminal-agent--instances)
        (funcall (process-filter proc) proc "\e]7501;state=blocked\a")
        (should (eq (valsi-terminal-agent-instance-status a) 'error))))))

(ert-deftest valsi-status-real-eat-probe ()
  "A real PTY receives only the capability reply, with the original content intact."
  (skip-unless (and (require 'eat nil t) (file-executable-p "/usr/bin/env")
                    (seq-every-p #'executable-find '("sh" "cat" "stty"))))
  (let* ((root (file-name-as-directory (make-temp-file "valsi-status-" t)))
         (default-directory root)
         (valsi-project--roots nil)
         (valsi-project-change-hook nil)
         (valsi-terminal-agent-change-hook nil)
         (valsi-terminal-agent--instances (make-hash-table :test #'equal))
         (valsi-agent-terminal-custom-command
          '("sh" "-c" "stty raw -echo; printf 'before\\033]7501;?\\007\\033]7501;state=blocked:kind=question\\033\\\\after'; exec cat > capture"))
         buffer)
    (unwind-protect
        (let* ((agent (valsi-terminal-agent--start root "cli" 'custom))
               (deadline (+ 4 (float-time))))
          (setq buffer (valsi-terminal-agent-instance-buffer agent))
          (while (and (< (float-time) deadline)
                      (not (and (file-exists-p "capture")
                                (> (file-attribute-size (file-attributes "capture")) 0)
                                (with-current-buffer buffer (string-search "beforeafter" (buffer-string))))))
            (accept-process-output nil 0.02))
          (should (eq 'blocked (valsi-terminal-agent-instance-status agent)))
          (should (with-current-buffer buffer (string-search "beforeafter" (buffer-string))))
          (should (equal valsi-status--reply
                         (with-temp-buffer (insert-file-contents-literally "capture") (buffer-string)))))
      (when (buffer-live-p buffer)
        (when-let* ((process (get-buffer-process buffer))) (delete-process process))
        (kill-buffer buffer))
      (delete-directory root t))))

(provide 'valsi-status-test)
;;; valsi-status-test.el ends here
