;;; valsi-terminal-agent-test.el --- Terminal agent naming and lookup tests -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Regression tests for named terminal agents.  Pipe processes stand in for
;; the Eat terminal and the agent CLI.

;;; Code:

(require 'ert)
(require 'valsi-test-terminal)

(defvar eat-term-name)

(ert-deftest valsi-terminal-agent-test-get-canonicalizes-root ()
  "Lookups without a trailing slash or through a symlink find the agent (#43)."
  (valsi-terminal-agent-test--with-root
    (let ((alias (concat (directory-file-name root) "-alias")))
      (unwind-protect
          (progn
            (make-symbolic-link (directory-file-name root) alias)
            (save-window-excursion (valsi-agent "primary" 'pi))
            (should (valsi-terminal-agent-get root "primary"))
            (should (valsi-terminal-agent-get (directory-file-name root) "primary"))
            (should (valsi-terminal-agent-get alias "primary"))
            (should (valsi-terminal-agent-get (file-name-as-directory alias) "primary")))
        (when (file-symlink-p alias) (delete-file alias))))))

(ert-deftest valsi-terminal-agent-test-pi-sessions-survive-restart-independently ()
  "Named Pi terminals select independent sessions, also after restart (#96)."
  (valsi-terminal-agent-test--with-root
    (let ((make-terminal (symbol-function 'eat-make)) calls)
      (cl-letf (((symbol-function 'eat-make)
                 (lambda (name program startfile &rest arguments)
                   (push arguments calls)
                   (apply make-terminal name program startfile arguments))))
        (dolist (name '("primary" "reviewer" "writer"))
          (valsi-terminal-agent--start root name 'pi))
        (let ((first (copy-sequence calls)))
          (should (= 3 (length (delete-dups
                                (mapcar (lambda (args)
                                          (cadr (member "--session-id" args)))
                                        first)))))
          (dolist (args first)
            (should (string-match-p "\\`valsi-[0-9a-f]\\{64\\}\\'"
                                    (cadr (member "--session-id" args))))
            (should-not (member "--continue" args))
            (should-not (member "--provider" args))
            (should-not (member "--model" args)))
          ;; Terminate all processes and lose the in-memory registry, as on
          ;; Emacs restart. No transcript or session file is read by Valsi.
          (dolist (instance (valsi-terminal-agent-list root))
            (delete-process (get-buffer-process
                             (valsi-terminal-agent-instance-buffer instance))))
          (clrhash valsi-terminal-agent--instances)
          (setq calls nil)
          (dolist (name '("primary" "reviewer" "writer"))
            (valsi-terminal-agent--start root name 'pi))
          (should (equal first calls)))))))

(ert-deftest valsi-terminal-agent-test-pi-session-identity-is-project-scoped ()
  "Canonical roots share identities; projects and arbitrary names differ."
  (valsi-terminal-agent-test--with-root
    (let ((alias (concat (directory-file-name root) "-alias"))
          (other (expand-file-name "other" root)))
      (unwind-protect
          (progn
            (make-symbolic-link root alias)
            (make-directory other)
            (let ((primary (valsi-terminal-agent--pi-session-arguments
                            root "primary" nil)))
              (should (equal primary (valsi-terminal-agent--pi-session-arguments
                                      alias "primary" nil)))
              (should-not (equal primary (valsi-terminal-agent--pi-session-arguments
                                          other "primary" nil)))
              (should-not (equal primary (valsi-terminal-agent--pi-session-arguments
                                          root "../Prüfer / 🐈" nil)))))
        (delete-file alias)))))

(ert-deftest valsi-terminal-agent-test-pi-explicit-session-selection-wins ()
  "Custom Pi session arguments are authoritative; other options stay intact."
  (valsi-terminal-agent-test--with-root
    (cl-letf (((symbol-function 'valsi-terminal-agent--pi-extension) #'ignore))
      (dolist (args '(("--continue") ("-c") ("--resume") ("-r")
                      ("--session" "saved.jsonl") ("--session-id" "chosen")
                      ("--session-id=chosen") ("--no-session")
                      ("--fork" "saved.jsonl")))
        (should (equal args (valsi-terminal-agent--command-arguments
                             'pi args root "reviewer"))))
      (let* ((options '("--provider" "configured" "--model" "chosen"
                        "--session-dir" "/session storage"))
             (args (valsi-terminal-agent--command-arguments
                    'pi options root "reviewer")))
        (should (equal options (seq-take args (length options))))
        (should (member "--session-id" args)))
      (should (equal '("custom-option")
                     (valsi-terminal-agent--command-arguments
                      'claude '("custom-option") root "reviewer"))))))

(ert-deftest valsi-terminal-agent-test-target-respects-explicit-name ()
  "An explicitly named target that is not running is an error (#40)."
  (valsi-terminal-agent-test--with-root
    (let ((primary (save-window-excursion (valsi-agent "primary" 'pi))))
      (should-error (valsi-terminal-agent--target "docs") :type 'user-error)
      (should (eq primary (valsi-terminal-agent--target)))
      (should (eq primary (valsi-terminal-agent--target "primary")))
      (let ((docs (save-window-excursion (valsi-agent-new "docs" 'pi))))
        (should (eq docs (valsi-terminal-agent--target "docs"))))
      (should (= 2 (length (valsi-terminal-agent-list root)))))))

(ert-deftest valsi-terminal-agent-test-rejects-blank-names ()
  "Empty or whitespace-only agent names are rejected, others trimmed (#41)."
  (valsi-terminal-agent-test--with-root
    (should-error (valsi-agent-new "" 'pi) :type 'user-error)
    (should-error (valsi-agent-new "   " 'pi) :type 'user-error)
    (should-error (valsi-agent " \t" 'pi) :type 'user-error)
    (should-not (valsi-terminal-agent-list root))
    (let ((docs (save-window-excursion (valsi-agent-new " docs " 'pi))))
      (should (equal "docs" (valsi-terminal-agent-instance-name docs))))
    (save-window-excursion (valsi-agent "primary" 'pi))
    ;; RET at the New prompt neither proposes the running primary nor
    ;; accepts an empty name.
    (let (default)
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt _collection &optional _pred _req _init _hist def &rest _)
                   (setq default def)
                   (or def ""))))
        (should-error (valsi-terminal-agent--read-name root "New agent name: " t)
                      :type 'user-error)
        (should-not default)))))

(ert-deftest valsi-terminal-agent-test-header-escapes-percent ()
  "A % in the project path is shown literally in the header line (#42)."
  (valsi-terminal-agent-test--with-root
    (let* ((dir (file-name-as-directory (expand-file-name "p%b" root)))
           (default-directory (progn (make-directory dir) dir))
           (label (valsi-project-label (valsi-project-canonical-root dir)))
           (instance (save-window-excursion (valsi-agent "primary" 'pi))))
      (with-current-buffer (valsi-terminal-agent-instance-buffer instance)
        ;; `format-mode-line' renders nothing in batch mode, so check the
        ;; construct: the label appears only with its % doubled.
        (should (equal "p%%b" valsi-terminal-agent--short-label))
        (should (equal (string-replace "%" "%%" label)
                       (cadr (assq 'valsi-show-metadata header-line-format))))))))

(ert-deftest valsi-terminal-agent-header-tracks-project-name-collisions ()
  "A newly added checkout must also disambiguate existing terminals."
  (valsi-terminal-agent-test--with-root
    (let* ((valsi-project-change-hook '(valsi-terminal-agent--refresh-labels))
           (first (expand-file-name "one/code/" root))
           (second (expand-file-name "two/code/" root))
           (_ (make-directory first t))
           (_ (make-directory second t))
           (default-directory first)
           (agent (save-window-excursion (valsi-agent "primary" 'pi))))
      (with-current-buffer (valsi-terminal-agent-instance-buffer agent)
        (should (equal valsi-terminal-agent--short-label "code"))
        (should (equal (get-text-property 0 'help-echo valsi-terminal-agent--short-label)
                       first))
        (valsi-project-register second)
        (should (equal valsi-terminal-agent--short-label "one/code"))
        (valsi-project-forget second)
        (should (equal valsi-terminal-agent--short-label "code"))))))

(ert-deftest valsi-terminal-agent-test-stop-reads-named-agent ()
  "Interactive stop targets the chosen named agent, stopped or live (#39)."
  (valsi-terminal-agent-test--with-root
    (let ((reviewer (save-window-excursion (valsi-agent "reviewer" 'pi)))
          candidates default)
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t))
                ((symbol-function 'completing-read)
                 (lambda (_prompt collection &optional _pred _req _init _hist def &rest _)
                   (setq candidates collection default def)
                   "reviewer")))
        ;; Inside the reviewer's terminal, it is the proposed default.
        (with-current-buffer (valsi-terminal-agent-instance-buffer reviewer)
          (call-interactively #'valsi-terminal-agent-stop))
        (should (equal '("reviewer") candidates))
        (should (equal "reviewer" default))
        (should-not (valsi-terminal-agent-list root))
        ;; A stopped agent is still offered and dismissed.
        (let ((again (save-window-excursion (valsi-agent "reviewer" 'pi))))
          (delete-process (get-buffer-process (valsi-terminal-agent-instance-buffer again))))
        (should (valsi-terminal-agent-list root))
        (call-interactively #'valsi-terminal-agent-stop)
        (should-not (valsi-terminal-agent-list root))
        (should-error (call-interactively #'valsi-terminal-agent-stop)
                      :type 'user-error)))))

(require 'valsi-projects-test)

(defun valsi-terminal-agent-test--agent-row (root name)
  "Move to agent NAME's row of project ROOT in the current overview."
  (goto-char (point-min))
  (let ((match (text-property-search-forward
                'valsi-row-id (format "agent:%s:%s" root name) #'equal)))
    (should match)
    (goto-char (prop-match-beginning match))))

(ert-deftest valsi-terminal-agent-test-projects-row-agent-keys ()
  "Projects a and k act on the agent row at point, not on primary (#39)."
  (valsi-projects-test--with-projects
    (cl-letf (((symbol-function 'valsi-terminal-agent--eat) #'ignore)
              ((symbol-function 'valsi-terminal-agent--ensure-program)
               (lambda (program _) program))
              ((symbol-function 'yes-or-no-p) (lambda (&rest _) t))
              ((symbol-function 'eat-make)
               (lambda (name &rest _)
                 (let ((buffer (generate-new-buffer name)))
                   (make-pipe-process :name name :buffer buffer :noquery t)
                   buffer))))
      (let ((reviewer (valsi-terminal-agent--start a "reviewer" 'claude)))
        (should (eq 'valsi-projects-stop-agent
                    (lookup-key valsi-projects-mode-map (kbd "k"))))
        (valsi-projects)
        (let ((kill-buffer-query-functions nil))
          (kill-buffer (valsi-terminal-agent-instance-buffer reviewer)))
        (valsi-terminal-agent-test--agent-row a "reviewer")
        ;; The stopped row explains how to act on it.
        (should-error (valsi-projects-activate) :type 'user-error)
        ;; a restarts this row's agent with its backend, not primary.
        (save-window-excursion (valsi-projects-open-agent))
        (should-not (valsi-terminal-agent-get a "primary"))
        (let ((restarted (valsi-terminal-agent-get a "reviewer")))
          (should restarted)
          (should (eq 'claude (valsi-terminal-agent-instance-backend restarted))))
        (with-current-buffer "*Valsi Projects*"
          (valsi-projects-test--row a)
          (should-error (valsi-projects-remove) :type 'user-error)
          (valsi-terminal-agent-test--agent-row a "reviewer")
          (valsi-projects-stop-agent)
          (should-not (valsi-terminal-agent-list a))
          (valsi-projects-test--row a)
          (valsi-projects-remove)
          (should-not (member a (valsi-project-roots))))))))

;; Hub agent rows behave like the Projects rows (#39 follow-up).

(defun valsi-terminal-agent-test--hub-row (name)
  "Move to agent NAME's row in the current project hub."
  (goto-char (point-min))
  (let ((match (text-property-search-forward
                'valsi-row-id (format "agent:%s" name) #'equal)))
    (should match)
    (goto-char (prop-match-beginning match))))

(ert-deftest valsi-terminal-agent-test-hub-row-agent-keys ()
  "Hub a and k act on the agent row at point, not on primary (#39)."
  (valsi-projects-test--with-projects
    (cl-letf (((symbol-function 'valsi-terminal-agent--eat) #'ignore)
              ((symbol-function 'valsi-terminal-agent--ensure-program)
               (lambda (program _) program))
              ((symbol-function 'yes-or-no-p) (lambda (&rest _) t))
              ((symbol-function 'eat-make)
               (lambda (name &rest _)
                 (let ((buffer (generate-new-buffer name)))
                   (make-pipe-process :name name :buffer buffer :noquery t)
                   buffer))))
      (should (eq 'valsi-app-open-agent (lookup-key valsi-app-mode-map (kbd "a"))))
      (should (eq 'valsi-app-stop-agent (lookup-key valsi-app-mode-map (kbd "k"))))
      (let ((reviewer (valsi-terminal-agent--start a "reviewer" 'claude))
            hub)
        (let ((default-directory a))
          (setq hub (valsi-app--open nil)))
        (should (eq 'valsi-app-mode (buffer-local-value 'major-mode hub)))
        (let ((kill-buffer-query-functions nil))
          (kill-buffer (valsi-terminal-agent-instance-buffer reviewer)))
        (with-current-buffer hub
          (valsi-app-refresh)
          (valsi-terminal-agent-test--hub-row "reviewer")
          ;; The stopped row names its agent and the keys acting on it.
          (should (string-match-p
                   "reviewer is stopped"
                   (cadr (should-error (valsi-app-activate) :type 'user-error))))
          ;; a restarts this row's agent with its backend, not primary.
          (save-window-excursion (valsi-app-open-agent)))
        (should-not (valsi-terminal-agent-get a "primary"))
        (let ((restarted (valsi-terminal-agent-get a "reviewer")))
          (should restarted)
          (should (eq 'claude (valsi-terminal-agent-instance-backend restarted))))
        (with-current-buffer hub
          (valsi-app-refresh)
          (valsi-terminal-agent-test--hub-row "reviewer")
          (valsi-app-stop-agent)
          (should-not (valsi-terminal-agent-list a)))))))

(ert-deftest valsi-terminal-agent-test-sync-output-framing ()
  "DEC mode 2026 tracking handles single, multiple, and split sequences."
  (with-temp-buffer
    (valsi-terminal-agent--update-sync-output "\e[?2026hpartial frame")
    (should valsi-terminal-agent--sync-output)
    (valsi-terminal-agent--update-sync-output "more output\e[?2026l")
    (should-not valsi-terminal-agent--sync-output)
    ;; Multiple toggles in one chunk take the last marker.
    (valsi-terminal-agent--update-sync-output "\e[?2026hfoo\e[?2026l\e[?2026hbar")
    (should valsi-terminal-agent--sync-output)
    ;; Closing sequence split across chunk boundary.
    (valsi-terminal-agent--update-sync-output "tail\e[?20")
    (should valsi-terminal-agent--sync-output)
    (valsi-terminal-agent--update-sync-output "26lrest")
    (should-not valsi-terminal-agent--sync-output)
    ;; Opening sequence split across chunk boundary.
    (valsi-terminal-agent--update-sync-output "pre\e[?202")
    (should-not valsi-terminal-agent--sync-output)
    (valsi-terminal-agent--update-sync-output "6hbody")
    (should valsi-terminal-agent--sync-output)))

(ert-deftest valsi-terminal-agent-test-line-offset-matches-how-many ()
  "Line offset matches `how-many' for newlines across line boundaries."
  (with-temp-buffer
    (insert "line0\nline1\n\nline3")
    (let ((beg (point-min)))
      (should (= 0 (valsi-terminal-agent--line-offset beg beg)))
      (should (= 0 (valsi-terminal-agent--line-offset (1+ beg) beg)))
      (dotimes (offset (1+ (- (point-max) beg)))
        (let ((pos (+ beg offset)))
          (should (= (how-many "\n" beg pos)
                     (valsi-terminal-agent--line-offset beg pos))))))))

(ert-deftest valsi-terminal-agent-test-pi-hardware-cursor-env ()
  "Pi receives PI_HARDWARE_CURSOR=1 by default, unless overridden or disabled."
  (valsi-terminal-agent-test--with-root
    (let ((make-terminal (symbol-function 'eat-make))
          seen-env)
      (cl-letf (((symbol-function 'eat-make)
                 (lambda (name program startfile &rest arguments)
                   (push (cons name (getenv "PI_HARDWARE_CURSOR")) seen-env)
                   (apply make-terminal name program startfile arguments))))
        ;; Default enabled for Pi.
        (let ((process-environment
               (cl-remove-if (lambda (e) (string-prefix-p "PI_HARDWARE_CURSOR=" e))
                             process-environment))
              (valsi-terminal-agent-pi-hardware-cursor t))
          (valsi-terminal-agent--start root "primary" 'pi)
          (should (equal "1" (cdar seen-env)))
          ;; Non-Pi backend does not receive it.
          (valsi-terminal-agent--start root "other" 'claude)
          (should-not (cdar seen-env)))
        ;; Explicit user environment value is preserved.
        (let ((process-environment (cons "PI_HARDWARE_CURSOR=0" process-environment))
              (valsi-terminal-agent-pi-hardware-cursor t))
          (valsi-terminal-agent--start root "env-off" 'pi)
          (should (equal "0" (cdar seen-env))))
        ;; Customization nil leaves it unset.
        (let ((process-environment
               (cl-remove-if (lambda (e) (string-prefix-p "PI_HARDWARE_CURSOR=" e))
                             process-environment))
              (valsi-terminal-agent-pi-hardware-cursor nil))
          (valsi-terminal-agent--start root "opt-off" 'pi)
          (should-not (cdar seen-env)))))))

(ert-deftest valsi-terminal-agent-test-truecolor-env ()
  "Agents in a truecolor Eat get COLORTERM=truecolor unless it is set."
  (valsi-terminal-agent-test--with-root
    (let ((make-terminal (symbol-function 'eat-make))
          (eat-term-name "eat-truecolor")
          seen)
      (cl-letf (((symbol-function 'eat-make)
                 (lambda (name program startfile &rest arguments)
                   (push (getenv "COLORTERM") seen)
                   (apply make-terminal name program startfile arguments))))
        (let ((process-environment
               (cl-remove-if (lambda (e) (string-prefix-p "COLORTERM=" e))
                             process-environment)))
          (valsi-terminal-agent--start root "pi" 'pi)
          (should (equal "truecolor" (car seen)))
          (valsi-terminal-agent--start root "codex" 'codex)
          (should (equal "truecolor" (car seen)))
          (let ((eat-term-name "eat-256color"))
            (valsi-terminal-agent--start root "palette" 'pi)
            (should-not (car seen))))
        (let ((process-environment (cons "COLORTERM=24bit" process-environment)))
          (valsi-terminal-agent--start root "explicit" 'pi)
          (should (equal "24bit" (car seen))))))))

(ert-deftest valsi-terminal-agent-test-tune-eat-and-incremental-output ()
  "Eat tuning keeps scrollback read-only, chunks large sends, and dedupes cursor."
  (skip-unless (require 'eat nil t))
  (let ((buf (generate-new-buffer " *valsi-eat-tune-test*"))
        proc)
    (unwind-protect
        (with-current-buffer buf
          (eat-mode)
          (setq proc (make-pipe-process :name "valsi-eat-tune-test"
                                        :buffer buf
                                        :noquery t))
          (setq eat-terminal (eat-term-make buf (point)))
          (eat-term-resize eat-terminal 40 6)
          (eat-term-set-parameter eat-terminal 'eat--process proc)
          (eat-term-set-parameter eat-terminal 'scrollback-size 200)
          (set-process-filter proc #'eat--filter)
          (valsi-terminal-agent--tune-eat)
          (should (equal valsi-terminal-agent-minimum-latency eat-minimum-latency))
          (should-not eat-enable-shell-prompt-annotation)
          (should bidi-inhibit-bpa)
          (should (eq #'valsi-terminal-agent--eat-filter (process-filter proc)))
          (should (eq #'valsi-terminal-agent--synchronize-scroll
                      eat--synchronize-scroll-function))
          ;; Push enough lines to trigger scrollback trimming and verify properties.
          (dotimes (i 25)
            (push (format "line-%02d-payload\r\n" i) eat--pending-output-chunks))
          (valsi-terminal-agent--process-output-queue buf)
          (push "tail-update" eat--pending-output-chunks)
          (valsi-terminal-agent--process-output-queue buf)
          (let ((beg (eat-term-beginning eat-terminal))
                (end (eat-term-end eat-terminal)))
            (should (< beg end))
            (should (get-text-property beg 'read-only))
            (should (eq 'eat-terminal (get-text-property beg 'field)))
            (should (get-text-property (1- end) 'read-only))
            (should (eq 'eat-terminal (get-text-property (1- end) 'field))))
          ;; Send-input avoids polling on short chunks and splits long chunks.
          (let ((sent nil)
                (polls 0)
                (eat-input-chunk-size 4))
            (cl-letf (((symbol-function 'process-send-string)
                       (lambda (_p s) (push s sent)))
                      ((symbol-function 'accept-process-output)
                       (lambda (&rest _) (setq polls (1+ polls)))))
              (valsi-terminal-agent--send-input eat-terminal "a")
              (should (equal '("a") sent))
              (should (= 0 polls))
              (setq sent nil)
              (valsi-terminal-agent--send-input eat-terminal "abcdefghi")
              (should (equal '("abcd" "efgh" "i") (nreverse sent)))
              (should (= 2 polls))))
          ;; Set-cursor skips redundant calls when state and cursor-type match.
          (let ((calls 0))
            (cl-letf (((symbol-function 'eat--set-cursor)
                       (lambda (_term _state)
                         (setq calls (1+ calls)
                               cursor-type 'box
                               eat--cursor-blink-type '(box . nil)))))
              (setq valsi-terminal-agent--cursor-state nil)
              (valsi-terminal-agent--set-cursor eat-terminal 'default)
              (valsi-terminal-agent--set-cursor eat-terminal 'default)
              (should (= 1 calls))
              ;; Changing cursor-type externally (e.g. Meow) reapplies Eat's cursor.
              (setq cursor-type '(bar . 2))
              (valsi-terminal-agent--set-cursor eat-terminal 'default)
              (should (= 2 calls)))))
      (when (process-live-p proc) (delete-process proc))
      (when (buffer-live-p buf)
        (let ((kill-buffer-query-functions nil))
          (kill-buffer buf))))))

(provide 'valsi-terminal-agent-test)
;;; valsi-terminal-agent-test.el ends here
