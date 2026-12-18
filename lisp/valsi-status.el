;;; valsi-status.el --- Read terminal program status reports -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Samuel Schmidt
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Observe OSC 7501 in one process's output before Eat handles the same
;; bytes.  Keep only the state and kind for each id.  Messages, titles,
;; program names and ids never become Emacs commands or display strings.
;; https://www.superlogical.com/rex/docs/build/program-status

;;; Code:

(require 'cl-lib)
(require 'subr-x)

(cl-defstruct (valsi-status--reader (:constructor valsi-status--make))
  "One terminal's incomplete sequence and most recently updated records."
  (tail "") records)

(defconst valsi-status--reply
  "\e]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth\e\\"
  "Fixed capability reply.  Distinct from the query even on an echoing PTY.")

(defun valsi-status--valid-text-p (value limit)
  "Check untrusted base64 VALUE against the protocol's decoded byte LIMIT."
  (and (<= (length value) (* 4 (/ (+ limit 2) 3)))
       (string-match-p "\\`[A-Za-z0-9+/]*=\\{0,2\\}\\'" value)
       (ignore-errors
         (let* ((padding (mod (- (length value)) 4))
                (bytes (base64-decode-string (concat value (make-string padding ?=))))
                (text (decode-coding-string bytes 'utf-8-unix)))
           (and (<= (length bytes) limit)
                (not (string-match-p "[\0-\37\177-\237]" text))
                (not (memq 'eight-bit (find-charset-string text))))))))

(defun valsi-status--parse (body)
  "Return (ID STATE DETAIL) for a valid OSC 7501 BODY, or nil."
  (let ((case-fold-search nil) (id "") state kind)
    (catch 'invalid
      (dolist (pair (split-string body ":"))
        (when (string-match "\\`[ \t]*\\([a-z]+\\)[ \t]*=[ \t]*\\(.*?\\)[ \t]*\\'" pair)
          (let ((key (match-string 1 pair)) (value (match-string 2 pair)))
            (when (> (length key) 16) (throw 'invalid nil))
            (pcase key
              ("state"
               (when (string-match-p "\\`[A-Za-z0-9_.,+/=-]*\\'" value)
                 (setq state (cl-find value '(idle working blocked done error clear)
                                       :key #'symbol-name :test #'equal))))
              ("id"
               (unless (and (<= (length value) 128)
                            (string-match-p
                             (rx bos (repeat 1 32 (any "a-zA-Z0-9_.+-"))
                                 (repeat 0 7 "/" (repeat 1 32 (any "a-zA-Z0-9_.+-"))) eos)
                             value))
                 (throw 'invalid nil))
               (setq id value))
              ("kind" (setq kind value))
              ("app" (when (> (length value) 32) (throw 'invalid nil)))
              ((or "msg" "title")
               (unless (valsi-status--valid-text-p value (if (equal key "msg") 2048 192))
                 (throw 'invalid nil)))))))
      (when state
        (list id state (when (eq state 'blocked)
                         (pcase kind
                           ("permission" "Permission requested")
                           ("auth" "Sign-in required"))))))))

(defun valsi-status--update (reader report)
  "Update READER with REPORT and return the most urgent (STATE DETAIL).
A shell prompt drops transient records.  Clearing an id restores any
other outstanding state, including the root behind a startup dialog."
  (let ((records (valsi-status--reader-records reader)))
    (pcase report
      ('prompt
       (setq records (cl-remove-if (lambda (item) (memq (cadr item) '(working blocked)))
                                   records)))
      (`(,id clear ,_)
       (setq records (and (not (string-empty-p id))
                          (cl-remove-if (lambda (item)
                                          (or (equal (car item) id)
                                              (string-prefix-p (concat id "/") (car item))))
                                        records))))
      (`(,id ,_ ,_)
       (setq records (cons report (assoc-delete-all id records)))
       (when (> (length records) 64) (setcdr (nthcdr 63 records) nil))))
    (setf (valsi-status--reader-records reader) records)
    (cl-loop for state in '(blocked error working done idle)
             for match = (cl-find state records :key #'cadr)
             when match return (cdr match))))

(defun valsi-status--scan (reader chunk emit reply)
  "Observe CHUNK for READER.  Call EMIT with states and REPLY for probes.
Retain only a possible partial escape, never ordinary scrollback."
  (let ((tail (valsi-status--reader-tail reader)))
    (when (or (not (string-empty-p tail))
              (string-search "\e]" chunk)
              (string-search "\ec" chunk)
              (and (> (length chunk) 0)
                   (= (aref chunk (1- (length chunk))) ?\e)))
      (let* ((case-fold-search nil)
             (data (if (string-empty-p tail) chunk
                     (concat tail chunk)))
             (len (length data))
             (pos 0))
        (setf (valsi-status--reader-tail reader) "")
        (while (and (< pos len) (setq pos (string-match "\e\\(?:c\\|]\\|\\'\\)" data pos)))
          (let ((start pos))
            (setq pos (match-end 0))
            (cond
             ((= pos (1+ start))
              (setf (valsi-status--reader-tail reader) "\e"))
             ((= (aref data (1+ start)) ?c)
              (when (valsi-status--reader-records reader)
                (funcall emit '("" clear nil))))
             (t
              (let* ((end (string-match "[\a\e]" data pos))
                     (complete (and end (or (= (aref data end) ?\a)
                                            (and (< (1+ end) len) (= (aref data (1+ end)) ?\\))))))
                (cond
                 (complete
                  (let ((next (+ end (if (= (aref data end) ?\a) 1 2))))
                    (when (<= (- next start) 4096)
                      (let ((code (substring data pos end)))
                        (cond
                         ((equal code "7501;?") (funcall reply))
                         ((string-prefix-p "7501;" code)
                          (when-let* ((report (valsi-status--parse (substring code 5))))
                            (funcall emit report)))
                         ((and (valsi-status--reader-records reader)
                               (string-match-p "\\`133;A\\(?:;\\|\\'\\)" code))
                          (funcall emit 'prompt)))))
                    (setq pos next)))
                 ((and end (< (1+ end) len)) (setq pos end))
                 (t
                  (when (< (- len start) 4096)
                    (setf (valsi-status--reader-tail reader) (substring data start)))
                  (setq pos len))))))))))))

(defun valsi-status-watch (process report)
  "Observe PROCESS without consuming output and call REPORT with state and detail."
  (let ((reader (valsi-status--make)))
    (add-function
     :before (process-filter process)
     (lambda (proc chunk)
       ;; Never let an advisory report suppress or duplicate terminal output.
       (when (and (process-live-p proc) (buffer-live-p (process-buffer proc)))
         (save-match-data
           (condition-case err
               (valsi-status--scan
                reader chunk
                (lambda (event)
                  (let ((result (valsi-status--update reader event)))
                    (funcall report (car result) (cadr result))))
                (lambda () (process-send-string proc valsi-status--reply)))
             (error (message "Valsi status: %s" (error-message-string err))))))))))

(provide 'valsi-status)
;;; valsi-status.el ends here
