;;; valsi-agents-test.el --- Agent management and terminal input -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Exercise both the native UI and a real Eat PTY without an agent service.

;;; Code:

(require 'ert)
(require 'valsi-test-terminal)
(require 'valsi-agents)
(require 'valsi)

(ert-deftest valsi-agents-remote-list-and-focus-stay-offline ()
  "Stored hosts and terminal navigation never require a new connection."
  (valsi-terminal-agent-test--with-root
    (save-window-excursion
      (let* ((remote "/ssh:offline:/work/demo/")
             (valsi-project--saved-roots (list remote))
             (buffer (generate-new-buffer " *remote tests*"))
             (agent (valsi-terminal-agent-instance-create
                     :name "tests" :root remote :backend 'pi :buffer buffer)))
        (make-pipe-process :name "tests" :buffer buffer :noquery t)
        (puthash (cons remote "tests") agent valsi-terminal-agent--instances)
        (cl-letf (((symbol-function 'file-truename)
                   (lambda (path &rest _) (should-not (file-remote-p path)) path))
                  ((symbol-function 'file-directory-p)
                   (lambda (path) (should-not (file-remote-p path)) t)))
          (valsi-agents root)
          (should (string-search "offline/demo" (buffer-string)))
          (should (eq agent (valsi-terminal-agent-get remote "tests")))
          (valsi-terminal-agent-report-status agent 'blocked)
          (valsi-agents-next-attention)
          (should (eq buffer (current-buffer)))
          (should (valsi-terminal-agent-attention-p agent)))))))

(ert-deftest valsi-agents-remote-start-uses-target-host ()
  "Resolve executables remotely and never refer to a local Pi extension."
  (let ((root "/ssh:example:/srv/project/")
        (valsi-terminal-agent-change-hook nil)
        (valsi-project-change-hook nil)
        (valsi-project--roots nil)
        (valsi-terminal-agent--instances (make-hash-table :test #'equal))
        (buffer (generate-new-buffer " *remote start*"))
        (real-truename (symbol-function 'file-truename))
        program args)
    (unwind-protect
        (cl-letf (((symbol-function 'file-truename)
                   (lambda (file &rest rest)
                     (if (equal root file) file (apply real-truename file rest))))
                  ((symbol-function 'valsi-terminal-agent--eat) #'ignore)
                  ((symbol-function 'valsi-terminal-agent--pi-extension)
                   (lambda () (ert-fail "Attempt to load a local extension")))
                  ((symbol-function 'executable-find)
                   (lambda (cmd &optional remote)
                     (should (equal default-directory root))
                     (should remote)
                     (should (equal cmd "pi"))
                     "/ssh:example:/usr/local/bin/pi"))
                  ((symbol-function 'eat-make)
                   (lambda (_name cmd _start &rest switches)
                     (should (equal default-directory root))
                     (setq program cmd args switches)
                     buffer)))
          (let ((agent (valsi-terminal-agent--start root "tests" 'pi)))
            (should (equal program "/usr/local/bin/pi"))
            (should (member "--session-id" args))
            (should-not (member "--extension" args))
            (should (eq 'terminal (valsi-terminal-agent-instance-capability agent)))
            (should (equal root (buffer-local-value 'default-directory buffer))))
          (let ((default-directory root))
            (cl-letf (((symbol-function 'file-executable-p)
                       (lambda (file) (equal file "/ssh:example:/opt/tools/cli"))))
              (should (equal "/opt/tools/cli"
                             (valsi-terminal-agent--ensure-program "/opt/tools/cli" 'custom)))
              (should-error (valsi-terminal-agent--ensure-program "/missing" 'custom)
                            :type 'user-error))))
      (kill-buffer buffer))))

(ert-deftest valsi-agents-project-labels-disambiguate ()
  "Prefer short names except for roots with the same basename."
  (let ((roots '("/a/code/" "/b/code/" "/a/notes/")))
    (should (equal "notes" (valsi-agents--label (nth 2 roots) roots)))
    (should (equal "/a/code" (valsi-agents--label (car roots) roots)))
    (should (equal "/b/code" (valsi-agents--label (cadr roots) roots)))
    (let ((valsi-show-metadata t))
      (should (equal "/a/notes" (valsi-agents--label (nth 2 roots) roots))))))

(ert-deftest valsi-agents-global-navigation-and-back ()
  "From plain text, answer a request and restore the original point and split."
  (valsi-terminal-agent-test--with-root
    (save-window-excursion
      (delete-other-windows)
      (switch-to-buffer (generate-new-buffer " *work*"))
      (insert "Unsaved text")
      (goto-char 4)
      (split-window-below)
      (let* ((valsi-global-mode t)
             (source (current-buffer))
             (finished (valsi-terminal-agent--start root "docs" 'pi))
             (waiting (valsi-terminal-agent--start root "review" 'pi)))
        (valsi-terminal-agent-report-status finished 'done)
        (valsi-terminal-agent-report-status waiting 'blocked)
        (should (eq (key-binding (kbd "C-c n j")) #'valsi-agents-jump))
        (execute-kbd-macro (kbd "C-c n !"))
        (should (eq waiting (valsi-terminal-agent-current)))
        (should (valsi-terminal-agent-attention-p waiting))
        (valsi-terminal-agent-report-status waiting 'working)
        (execute-kbd-macro (kbd "C-c n b"))
        (should (eq source (current-buffer)))
        (should (= (point) 4))
        (should (= (length (window-list)) 2))
        (should (equal "Unsaved text" (buffer-string)))
        (should (buffer-modified-p))
        (execute-kbd-macro (kbd "C-c n !"))
        (should (eq finished (valsi-terminal-agent-current)))
        (should-not (valsi-terminal-agent-attention-p finished))
        (should (eq 'done (valsi-terminal-agent-instance-status finished)))
        (should (equal "seen" (valsi-terminal-agent-status-label finished)))
        (valsi-terminal-agent-report-status finished 'done)
        (should-not (valsi-terminal-agent-attention-p finished))
        (valsi-terminal-agent-report-status finished 'working)
        (valsi-terminal-agent-report-status finished 'done)
        (should (valsi-terminal-agent-attention-p finished))))))

(ert-deftest valsi-agents-hidden-mode-line ()
  "Expose pending work in Valsi headers when the mode line is blank."
  (valsi-terminal-agent-test--with-root
    (let* ((valsi-terminal-agent-change-hook '(valsi-agents--notify))
           (global-mode-string nil)
           (valsi-agents--indicator nil)
           (a (valsi-terminal-agent--start root "review" 'pi)))
      (valsi-terminal-agent-report-status a 'blocked)
      (let ((mode-line-format '("" global-mode-string)))
        (should-not (valsi-agents-header-indicator)))
      (dolist (mode-line-format '(nil " "))
        (let ((header (valsi--header-line)))
          (should (string-prefix-p " Valsi !1 " header))
          (should (eq (lookup-key (get-text-property 0 'local-map header)
                                  [header-line mouse-1])
                      #'valsi-agents-next-attention))))
      (valsi-terminal-agent-report-status a 'working)
      (let ((mode-line-format " "))
        (should-not (valsi-agents-header-indicator))
        (should (string-prefix-p " Valsi · " (valsi--header-line)))))))

(ert-deftest valsi-agents-live-queue-and-click ()
  "Keep questions ahead of results, including when names collide across roots."
  (valsi-terminal-agent-test--with-root
    (save-window-excursion
      (let* ((other (expand-file-name "other/" root))
             (_ (make-directory other))
             (valsi-terminal-agent-change-hook '(valsi-agents-refresh valsi-agents--notify))
             (global-mode-string '("" "other"))
             (valsi-agents--indicator nil)
             (done (valsi-terminal-agent--start root "same" 'pi))
             (blocked (valsi-terminal-agent--start other "same" 'pi))
             (working (valsi-terminal-agent--start other "third" 'codex)))
        (valsi-terminal-agent-report-status done 'done)
        (valsi-terminal-agent-report-status blocked 'blocked)
        (valsi-terminal-agent-report-status working 'working)
        (should (string-search "!2" valsi-agents--indicator))
        (should (memq valsi-agents--indicator global-mode-string))
        (should (eq (lookup-key (get-text-property 0 'local-map valsi-agents--indicator)
                                [mode-line mouse-1])
                    #'valsi-agents-next-attention))
        (valsi-agents root)
        (execute-kbd-macro (kbd "f"))
        (should (equal valsi-agents--rows (list blocked done)))
        (should-not (string-search "third" (buffer-string)))
        (let ((panel (current-buffer)))
          (goto-char (point-min))
          (search-forward "same")
          (push-button (1- (point)))
          (should (eq blocked (valsi-terminal-agent-current)))
          (should (equal (valsi-terminal-agent-instance-root blocked)
                         (valsi-terminal-agent-project-root)))
          (valsi-terminal-agent-report-status blocked 'working)
          (should (eq blocked (valsi-terminal-agent-current)))
          (should (equal (list done) (buffer-local-value 'valsi-agents--rows panel)))
          (valsi-agents-next-attention)
          (should (eq done (valsi-terminal-agent-current)))
          (should-not valsi-agents--indicator)
          (should (equal global-mode-string '("" "other")))
          (with-current-buffer panel
            (should (string-search "Nothing waiting" (buffer-string)))
            (valsi-agents-toggle-attention)
            (should (= 3 (length valsi-agents--rows)))))))))

(ert-deftest valsi-agents-jump-validates-completion ()
  "Find a task across projects and never switch to a stale replacement."
  (valsi-terminal-agent-test--with-root
    (save-window-excursion
      (let* ((other (expand-file-name "other/" root))
             (_ (make-directory other))
             (a (valsi-agent "primary" 'pi))
             (b (valsi-terminal-agent--start other "primary" 'claude)))
        (setf (valsi-terminal-agent-instance-task b) "T101")
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (_ choices &rest _)
                     (should (= 2 (length choices)))
                     (let ((label (car (rassq b choices))))
                       (should (string-search "T101" label))
                       (should (string-search "claude" label))
                       (should (string-search "other" label))
                       label))))
          (valsi-agents-jump))
        (should (eq b (valsi-terminal-agent-current)))
        (valsi-agents-back)
        (should (eq a (valsi-terminal-agent-current)))
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (_ choices &rest _)
                     (delete-process (get-buffer-process
                                      (valsi-terminal-agent-instance-buffer b)))
                     (valsi-terminal-agent--start other "primary" 'codex)
                     (car (rassq b choices)))))
          (should-error (valsi-agents-jump) :type 'user-error)
          (should (eq a (valsi-terminal-agent-current)))
          (should-error (valsi-agents-back) :type 'user-error))))))

(ert-deftest valsi-agents-tile-live-and-return ()
  "Tile the actual live terminals and restore an unrelated editing buffer."
  (valsi-terminal-agent-test--with-root
    (save-window-excursion
      (delete-other-windows)
      (switch-to-buffer (generate-new-buffer " *original*"))
      (let* ((original (current-buffer))
             (a (valsi-terminal-agent--start root "a" 'pi))
             (b (valsi-terminal-agent--start root "b" 'codex))
             (stopped (valsi-terminal-agent--start root "gone" 'claude)))
        (delete-process (get-buffer-process (valsi-terminal-agent-instance-buffer stopped)))
        (valsi-terminal-agent-report-status b 'done)
        (valsi-agents root)
        (execute-kbd-macro (kbd "v"))
        (should (eq a (valsi-terminal-agent-current)))
        (should (get-buffer-window (valsi-terminal-agent-instance-buffer b)))
        (should-not (get-buffer-window (valsi-terminal-agent-instance-buffer stopped)))
        (should (valsi-terminal-agent-attention-p b))
        (execute-kbd-macro (kbd "C-c n b"))
        (should (eq original (current-buffer)))
        (should-not (get-buffer-window (valsi-terminal-agent-instance-buffer b)))
        (should (valsi-terminal-agent--live-p a))
        (should (valsi-terminal-agent--live-p b))
        (cl-letf (((symbol-function 'split-window)
                   (lambda (&rest _) (user-error "Too small"))))
          (should-error (valsi-agents-tile) :type 'user-error))
        (should (eq original (current-buffer)))))))

(ert-deftest valsi-agents-handoff-never-answers-a-question ()
  "An agent can switch to a dialog while the paste waits for its terminal."
  (valsi-terminal-agent-test--with-root
    (save-window-excursion
      (let ((a (valsi-agent "primary" 'pi)))
        (setq-local eat-terminal 'mock)
        (cl-letf (((symbol-function 'valsi-terminal-agent--prepare-paste)
                   (lambda () (valsi-terminal-agent--receive-status a "blocked")))
                  ((symbol-function 'eat-term-send-string-as-yank)
                   (lambda (&rest _) (ert-fail "Pasted into a question"))))
          (should-error (valsi-terminal-agent-insert "handoff" "primary" "T2")
                        :type 'user-error)
          (should (valsi-terminal-agent-attention-p a))
          (should-not (valsi-terminal-agent-instance-task a)))))))

(ert-deftest valsi-agents-switch-split-and-preserve-selection ()
  "Re-enter an already visible sidebar and select the intended terminal."
  (valsi-terminal-agent-test--with-root
    (save-window-excursion
      (delete-other-windows)
      (let* ((valsi-terminal-agent-change-hook '(valsi-agents-refresh))
             (primary (valsi-agent "primary" 'pi))
             (reviewer (valsi-agent "reviewer" 'claude))
             (left (valsi-terminal-agent-instance-buffer primary))
             (right (valsi-terminal-agent-instance-buffer reviewer)))
        (valsi-agents)
        (should (eq reviewer (valsi-agents--selected)))
        (should-not (string-match-p "Attention 0" (buffer-string)))
        (should (string-match-p "shared working directory" (buffer-string)))
        (execute-kbd-macro (kbd "p o"))
        (should (eq left (current-buffer)))
        (should (get-buffer-window right))
        (should (= 3 (length (window-list nil 'nomini))))
        (valsi-terminal-agent-report-status primary 'blocked "Choose a file")
        (should (eq left (current-buffer)))
        (execute-kbd-macro (kbd "C-c n A"))
        (should (eq primary (valsi-agents--selected)))
        (should (string-match-p "Attention 1" (buffer-string)))
        (should (string-match-p "Choose a file" (buffer-string)))
        (execute-kbd-macro (kbd "n RET"))
        (should (eq right (current-buffer)))
        (execute-kbd-macro (kbd "C-c n !"))
        (should (eq left (current-buffer)))
        (should (= 3 (length (window-list nil 'nomini))))
        (execute-kbd-macro (kbd "C-c n A q"))
        (should (eq left (current-buffer)))
        (should-not (get-buffer-window valsi-agents--buffer-name))
        (execute-kbd-macro (kbd "C-c n A n"))
        (valsi-terminal-agent-report-status primary 'idle)
        (should (eq reviewer (valsi-agents--selected)))
        (should-error (valsi-agents-next-attention) :type 'user-error)
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
          (valsi-agents-stop))
        (should-not (valsi-terminal-agent-get root "reviewer"))
        (should (eq primary (valsi-terminal-agent-get root)))
        (should-not (string-match-p "shared working directory" (buffer-string)))))))

(ert-deftest valsi-agents-empty-panel-keeps-actions ()
  "Offer the new-agent action immediately when there is nothing to report."
  (valsi-terminal-agent-test--with-root
    (save-window-excursion
      (valsi-agents root)
      (should (equal root (valsi-agents--root)))
      (should-not truncate-partial-width-windows)
      (should word-wrap)
      (should-not (string-search "Running 0" (buffer-string)))
      (should (string-search "Start an agent" (buffer-string)))
      (should (string-search "n/p move" (buffer-string)))
      (let ((valsi-show-metadata t))
        (valsi-agents-refresh)
        (should (string-search "Running 0 · Attention 0" (buffer-string)))))))

(ert-deftest valsi-agents-attention-crosses-projects-and-skips-stopped ()
  "Cycle explicit attention across projects with identical agent names."
  (valsi-terminal-agent-test--with-root
    (save-window-excursion
      (let* ((other (file-name-as-directory (expand-file-name "other" root)))
             (_ (make-directory other))
             (a (valsi-terminal-agent--start root "same" 'pi))
             (b (valsi-terminal-agent--start other "same" 'codex)))
        (valsi-terminal-agent-report-status a 'blocked)
        (valsi-terminal-agent-report-status b 'done)
        (valsi-agents root)
        (should (eq a (valsi-agents--selected)))
        (valsi-agents-next-attention)
        (should (eq b (valsi-terminal-agent-current)))
        (valsi-agents-next-attention)
        (should (eq a (valsi-terminal-agent-current)))
        (delete-process (get-buffer-process (valsi-terminal-agent-instance-buffer b)))
        (valsi-agents-next-attention)
        (should (eq a (valsi-terminal-agent-current)))
        (valsi-agents other)
        (should (eq b (valsi-agents--selected)))
        (should-error (valsi-agents-split) :type 'user-error)
        (valsi-agents-open)
        (should (eq 'codex (valsi-terminal-agent-instance-backend
                            (valsi-terminal-agent-current))))
        (should (equal other (valsi-terminal-agent-project-root)))))))

(ert-deftest valsi-agents-create-from-empty-project ()
  "Start an agent in the selected empty project alongside another project."
  (valsi-terminal-agent-test--with-root
    (save-window-excursion
      (let ((other (file-name-as-directory (expand-file-name "other" root))))
        (make-directory other)
        (valsi-agent "primary" 'pi)
        (valsi-agents other)
        (should-not (valsi-agents--selected))
        (cl-letf (((symbol-function 'valsi-terminal-agent--read-name)
                   (lambda (directory &rest _)
                     (should (equal other directory))
                     "primary"))
                  ((symbol-function 'valsi-terminal-agent--read-backend)
                   (lambda () 'claude)))
          (execute-kbd-macro (kbd "N")))
        (should (eq (valsi-terminal-agent-get other "primary")
                    (valsi-terminal-agent-current)))
        (should (eq 'pi (valsi-terminal-agent-instance-backend
                         (valsi-terminal-agent-get root "primary"))))))))

(ert-deftest valsi-agents-prompt-chooses-even-with-primary ()
  "Choose the recipient explicitly and record a task only after pasting."
  (valsi-terminal-agent-test--with-root
    (save-window-excursion
      (let ((a (valsi-terminal-agent--start root "primary" 'pi))
            (b (valsi-terminal-agent--start root "docs" 'codex))
            sent)
        (with-current-buffer (valsi-terminal-agent-instance-buffer b)
          (setq-local eat-terminal 'docs))
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (_ choices &rest _)
                     (should (assoc "primary" choices))
                     "docs"))
                  ((symbol-function 'eat-term-send-string-as-yank)
                   (lambda (term args) (push (cons term args) sent))))
          (valsi-terminal-agent-insert "A\r\nB\tC\e[201~" nil "@task:T01")
          (should (equal sent '((docs "A  B  C  [201~"))))
          (should (eq b (valsi-terminal-agent-current)))
          (should (equal "@task:T01" (valsi-terminal-agent-instance-task b)))
          (should-not (valsi-terminal-agent-instance-task a)))))))

(ert-deftest valsi-agents-lost-target-never-redirects ()
  "Losing the chosen instance during completion cannot launch another agent."
  (valsi-terminal-agent-test--with-root
    (let ((a (valsi-terminal-agent--start root "primary" 'pi))
          (b (valsi-terminal-agent--start root "docs" 'codex)))
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (&rest _)
                   (delete-process (get-buffer-process
                                    (valsi-terminal-agent-instance-buffer b)))
                   "docs")))
        (should-error (valsi-terminal-agent--target) :type 'user-error)
        (should (eq a (valsi-terminal-agent--target)))))))

(ert-deftest valsi-agents-replacement-during-confirmation ()
  "A stop confirmation cannot dismiss a replacement with the same name."
  (valsi-terminal-agent-test--with-root
    (let ((original (valsi-terminal-agent--start root "docs" 'pi)))
      (cl-letf (((symbol-function 'yes-or-no-p)
                 (lambda (_)
                   (delete-process (get-buffer-process
                                    (valsi-terminal-agent-instance-buffer original)))
                   (valsi-terminal-agent--start root "docs" 'codex))))
        (should-error (valsi-terminal-agent-stop "docs" root) :type 'user-error)
        (should (eq 'codex (valsi-terminal-agent-instance-backend
                            (valsi-terminal-agent-get root "docs"))))))))

(ert-deftest valsi-agents-status-is-local-and-advisory ()
  "Accept fixed Pi states and ignore malformed or misdirected reports."
  (valsi-terminal-agent-test--with-root
    (let ((a (valsi-terminal-agent--start root "primary" 'pi))
          (b (valsi-terminal-agent--start root "other" 'pi)))
      (with-current-buffer (valsi-terminal-agent-instance-buffer a)
        (valsi-terminal-agent--receive-status a "working")
        (should (eq 'working (valsi-terminal-agent-instance-status a)))
        (valsi-terminal-agent--receive-status b "done")
        (valsi-terminal-agent--receive-status a "done" "extra")
        (valsi-terminal-agent--receive-status a "unknown")
        (should (eq 'working (valsi-terminal-agent-instance-status a)))
        (should-not (valsi-terminal-agent-instance-status b))
        (valsi-terminal-agent--receive-status a "done")
        (should (valsi-terminal-agent-attention-p a))
        (delete-process (get-buffer-process (current-buffer)))
        (valsi-terminal-agent--receive-status a "idle")
        (should (eq 'done (valsi-terminal-agent-instance-status a)))))))

(defmacro valsi-agents-test--pty (&rest body)
  "Run BODY in a real agent terminal with a delayed local input recorder."
  (declare (indent 0))
  `(progn
     (skip-unless (and (require 'eat nil t)
                       (file-executable-p "/usr/bin/env")
                       (seq-every-p #'executable-find '("sh" "cat" "sleep" "stty"))))
     (let* ((root (file-name-as-directory (make-temp-file "valsi-input-" t)))
            (capture (expand-file-name "capture" root))
            (default-directory root)
            (valsi-project-root root)
            (valsi-project--roots nil)
            (valsi-project-change-hook nil)
            (valsi-terminal-agent-change-hook nil)
            (valsi-terminal-agent--instances (make-hash-table :test #'equal))
            ;; The delay reproduces the startup window in which the PTY
            ;; still echoes and truncates long lines before the TUI starts.
            (script (concat "sleep 0.15; stty raw -echo; "
                            "printf '\\033[?2004h\\033]51;e;M;dmFsc2ktc3RhdHVz;aWRsZQ==\\007'; "
                            "exec cat > capture"))
            (valsi-agent-terminal-backends
             `((pi :program "sh" :arguments ("-c" ,script) :capability full)))
            (valsi-agent-pi-extension-file (make-temp-file "valsi-ext-"))
            agent)
       (unwind-protect
           (save-window-excursion
             (setq agent (valsi-agent "input" 'pi))
             ,@body)
         (when agent
           (let ((buffer (valsi-terminal-agent-instance-buffer agent))
                 (kill-buffer-query-functions nil))
             (when (buffer-live-p buffer)
               (when-let* ((process (get-buffer-process buffer)))
                 (delete-process process))
               (kill-buffer buffer))))
         (delete-file valsi-agent-pi-extension-file)
         (delete-directory root t)))))

(defun valsi-agents-test--capture (file expected)
  "Check FILE contains exactly EXPECTED bytes after the PTY drains."
  (let ((deadline (+ (float-time) 3))
        (bytes (encode-coding-string expected 'utf-8-unix)))
    (while (and (< (float-time) deadline)
                (or (not (file-exists-p file))
                    (< (file-attribute-size (file-attributes file)) (length bytes))))
      (accept-process-output nil 0.02))
    (with-temp-buffer
      (set-buffer-multibyte nil)
      (insert-file-contents-literally file)
      (should (= (length bytes) (buffer-size)))
      (should (equal bytes (buffer-string))))))

(ert-deftest valsi-agents-eat-cold-paste-and-status ()
  "A paste over 4095 bytes reaches a real PTY once, bracketed and complete."
  (valsi-agents-test--pty
    (let ((long (concat "START " (make-string 5500 ?x) " END")))
      (valsi-terminal-agent-insert long)
      (should (eq 'idle (valsi-terminal-agent-instance-status agent)))
      (valsi-agents-test--capture capture (concat "\e[200~" long "\e[201~")))))

(ert-deftest valsi-agents-eat-typing-yank-and-return-to-input ()
  "Exercise actual keys, clipboard and terminal paste after scrollback."
  (valsi-agents-test--pty
    (let ((kill-ring nil) (kill-ring-yank-pointer nil)
          (interprogram-paste-function nil)
          (interprogram-cut-function nil))
      (kill-new "Grüße")
      (execute-kbd-macro (kbd "C-y"))
      (eat-emacs-mode)
      (should buffer-read-only)
      (valsi-agent "input")
      (should-not buffer-read-only)
      (execute-kbd-macro (kbd "a b DEL <left> <right> RET C-c n e"))
      (valsi-terminal-agent-paste '(xterm-paste "Test\n2"))
      (valsi-agents-test--capture
       capture "\e[200~Grüße\e[201~ab\177\e[D\e[C\r\e\e[200~Test\n2\e[201~"))))

(ert-deftest valsi-agents-eat-modal-focus ()
  "Enter Insert on explicit focus unless the user opts out."
  (valsi-agents-test--pty
    (eat-emacs-mode)
    (setq-local meow-mode t meow-insert-mode nil)
    (let ((calls 0))
      (cl-letf (((symbol-function 'meow-insert)
                 (lambda () (cl-incf calls) (setq-local meow-insert-mode t))))
        (let ((valsi-terminal-agent-auto-input nil))
          (valsi-terminal-agent-show agent)
          (should buffer-read-only)
          (should (zerop calls)))
        (valsi-terminal-agent-show agent)
        (valsi-terminal-agent-show agent)
        (should (= calls 1))
        (should-not buffer-read-only)
        (should (eq (key-binding "a") 'eat-self-input))))))

(ert-deftest valsi-agents-eat-not-ready-never-sends-later ()
  "A timeout leaves the PTY untouched, including after a later ready event."
  (valsi-agents-test--pty
    (let ((valsi-terminal-agent-paste-timeout 0))
      (should-error (valsi-terminal-agent-insert "too soon" nil "T001") :type 'user-error))
    (should-not (valsi-terminal-agent-instance-task agent))
    (valsi-terminal-agent-insert "explicit retry")
    (valsi-agents-test--capture capture "\e[200~explicit retry\e[201~")))

(provide 'valsi-agents-test)
;;; valsi-agents-test.el ends here
