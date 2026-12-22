;;; agent-panel-test.el --- Tests of agent-panel -*- lexical-binding: t; -*-

;;; Commentary:

;; Run: emacs -Q --batch -L .. -L <vui> -L <tmuxel> ... -l agent-panel-test.el
;;      -f ert-run-tests-batch-and-exit
;; No tmux: the panel is drawn from made-up data.

;;; Code:

(require 'ert)
(require 'agent-panel)

(defconst agent-panel-test--data
  (list :id "%5" :name "Sidebar refinements" :agent "claude" :state "working"
        :at (- (float-time) 120) :model "Opus 5.5" :effort "medium" :cost "126.68" :ctx "47"
        :note "watch the CI" :summary "Pushed all three repos"
        :path "/tmp/repo/" :transcript "/tmp/t.jsonl"
        :prompt "Push and release all three."
        :edited '(("/tmp/repo/a.el" . "2 errors") ("/tmp/repo/b.el"))
        :tasks `((:id "t1" :kind "bash" :cmd "make test" :status "running"
                  :at ,(- (float-time) 30)))
        :totals '(:turn (13 2 1) :session (1068 40 9))
        :unreviewed '(:root "/tmp/repo/" :lines 7 :hunks 2 :files 1)
        :chats '("/tmp/kept/2026-12-21-push.org"))
  "An agent, as `agent-panel--data' describes one.")

(defmacro agent-panel-test--with-panel (data &rest body)
  "Mount a panel of DATA and run BODY in its buffer."
  (declare (indent 1))
  `(let ((instance (vui-mount (vui-component 'agent-panel-view :data ,data) "*agent-panel-test*")))
     (unwind-protect
         (with-current-buffer "*agent-panel-test*"
           (ignore instance)
           ,@body)
       (kill-buffer "*agent-panel-test*"))))

(ert-deftest agent-panel-test-edited ()
  "The files a transcript edited, the latest first, each once."
  (let ((entries
         (list (list :message (list :content (vector (list :type "tool_use" :name "Edit"
                                                           :input (list :file_path "/a")))))
               (list :message (list :content "just text"))
               (list :message (list :content (vector (list :type "tool_use" :name "Bash"
                                                           :input (list :command "ls"))
                                                     (list :type "tool_use" :name "Write"
                                                           :input (list :file_path "/b")))))
               (list :message (list :content (vector (list :type "tool_use" :name "MultiEdit"
                                                           :input (list :file_path "/a"))))))))
    (should (equal (agent-panel--edited entries) '("/a" "/b")))))

(ert-deftest agent-panel-test-kept-chats ()
  "The kept chats of a transcript are the ones that name it."
  (let* ((dir (make-temp-file "agent-panel-kept" t))
         (tmuxel-org-keep-directory dir))
    (unwind-protect
        (progn
          (with-temp-file (expand-file-name "2026-12-20-old.org" dir)
            (insert "#+title: Old\n#+tmuxel_transcript: /t/one.jsonl\n"))
          (with-temp-file (expand-file-name "2026-12-21-new.org" dir)
            (insert "#+title: New\n#+tmuxel_transcript: /t/one.jsonl\n"))
          (with-temp-file (expand-file-name "2026-12-21-other.org" dir)
            (insert "#+title: Other\n#+tmuxel_transcript: /t/two.jsonl\n"))
          (should (equal (mapcar #'file-name-nondirectory (agent-panel--kept-chats "/t/one.jsonl"))
                         '("2026-12-21-new.org" "2026-12-20-old.org"))))
      (delete-directory dir t))))

(ert-deftest agent-panel-test-view ()
  "The panel shows the agent, and keeps its folds across new data."
  (agent-panel-test--with-panel agent-panel-test--data
    (let ((text (buffer-string)))
      (should (string-prefix-p "Sidebar refinements\nworking 2m · Opus 5.5 · medium · $126.68 · context 47%" text))
      (should (string-match-p "↳ Pushed all three repos" text))
      (should (string-match-p "\\[Terminal\\] \\[Org\\] \\[Keep chat\\] \\[Diff\\]" text))
      (should (string-match-p "▾ Note\nwatch the CI" text))
      (should (string-match-p "▾ Your last prompt\nPush and release all three\\." text))
      (should (string-match-p "this turn \\+13 -2 in 1 file · this session \\+1068 -40 in 9 files" text))
      (should (string-match-p "7 lines in the repository not reviewed" text))
      (should (string-match-p "/tmp/repo/a\\.el 2 errors\n/tmp/repo/b\\.el\n" text))
      (should (string-match-p "◐ \\$ make test" text))
      (should (string-match-p "▾ Kept chats\n2026-12-21-push" text)))
    ;; Fold the changes.
    (goto-char (point-min))
    (search-forward "▾ Changes")
    (push-button (match-beginning 0))
    ;; vui draws a state change on its next tick.
    (vui-flush-sync)
    (should (string-match-p "▸ Changes\n\n▾ Subagents" (buffer-string)))
    (should-not (string-match-p "a\\.el" (buffer-string)))
    ;; New data: shown, and the fold stays.
    (vui-update (vui-get-instance) (list :data (plist-put (copy-sequence agent-panel-test--data)
                                                       :summary "Released 0.2.15")))
    (should (string-match-p "↳ Released 0\\.2\\.15" (buffer-string)))
    (should (string-match-p "▸ Changes" (buffer-string)))
    (should-not (string-match-p "a\\.el" (buffer-string)))))

(ert-deftest agent-panel-test-tasks ()
  "Tasks: running first, then the latest; none without a name."
  (let ((file (make-temp-file "agent-panel-tasks" nil ".jsonl")))
    (unwind-protect
        (progn
          (with-temp-file file
            (insert "{\"id\":\"a\",\"kind\":\"bash\",\"cmd\":\"old\",\"status\":\"done\",\"at\":1,\"end\":2}\n"
                    "{\"id\":\"b\",\"kind\":\"bash\",\"status\":\"done\",\"at\":5,\"end\":6}\n"
                    "{\"id\":\"c\",\"kind\":\"agent\",\"desc\":\"look\",\"status\":\"running\",\"at\":3}\n"
                    "{\"id\":\"d\",\"kind\":\"bash\",\"cmd\":\"new\",\"status\":\"done\",\"at\":7,\"end\":8}\n"))
          (should (equal (mapcar (lambda (task) (plist-get task :id)) (agent-panel--tasks file))
                         '("c" "d" "a"))))
      (delete-file file))))

(ert-deftest agent-panel-test-gone ()
  "A panel whose pane is gone says so."
  (agent-panel-test--with-panel nil
    (should (equal (buffer-string) "This agent's pane is gone."))))

(ert-deftest agent-panel-test-quiet ()
  "An agent with little to show shows only what it has."
  (agent-panel-test--with-panel (list :id "%1" :name "new" :state "idle")
    (let ((text (buffer-string)))
      (should (string-prefix-p "new\nidle" text))
      (should-not (string-match-p "Changes\\|Subagents\\|last prompt\\|\\[Diff\\]" text))
      (should (string-match-p "None yet: Keep chat makes one\\." text)))))

(provide 'agent-panel-test)
;;; agent-panel-test.el ends here
