;;; agent-diff-test.el --- Tests for agent-diff -*- lexical-binding: t; -*-

;;; Commentary:

;; Each test works in a throwaway git repository.

;;; Code:

(require 'ert)
(require 'agent-diff)
(require 'cl-lib)

(defun agent-diff-test--git (&rest args)
  "Run git ARGS in `default-directory'; return its output."
  (with-temp-buffer
    (unless (zerop (apply #'call-process "git" nil t nil args))
      (error "git %S failed: %s" args (buffer-string)))
    (buffer-string)))

(defun agent-diff-test--write (file text)
  "Write TEXT to FILE under `default-directory'."
  (make-directory (file-name-directory (expand-file-name file)) t)
  (with-temp-file file (insert text)))

(defmacro agent-diff-test--with-repo (&rest body)
  "Run BODY in a fresh repository with one commit: a.txt and b.txt."
  (declare (indent 0))
  `(let* ((dir (file-name-as-directory (make-temp-file "agent-diff-test" t)))
          (default-directory dir)
          ;; Never the real logs and review marks.
          (agent-diff-log-directory (make-temp-file "agent-diff-state" t))
          (agent-diff--reviews nil)
          (process-environment (append '("GIT_CONFIG_NOSYSTEM=1" "HOME=/nonexistent"
                                         "GIT_AUTHOR_NAME=t" "GIT_AUTHOR_EMAIL=t@t"
                                         "GIT_COMMITTER_NAME=t" "GIT_COMMITTER_EMAIL=t@t")
                                       process-environment)))
     (unwind-protect
         (progn
           (agent-diff-test--git "init" "-q" "-b" "main")
           (agent-diff-test--write "a.txt" (mapconcat (lambda (i) (format "a%d\n" i))
                                                      (number-sequence 1 40) ""))
           (agent-diff-test--write "b.txt" (mapconcat (lambda (i) (format "b%d\n" i))
                                                      (number-sequence 1 40) ""))
           (agent-diff-test--git "add" "-A")
           (agent-diff-test--git "commit" "-q" "-m" "init")
           ,@body)
       (dolist (b (buffer-list))
         (when (equal (buffer-local-value 'agent-diff--root b) dir)
           (kill-buffer b)))
       (delete-directory dir t)
       (delete-directory agent-diff-log-directory t))))

(defun agent-diff-test--settle (buffer)
  "Refresh BUFFER and wait until it has rendered."
  (with-current-buffer buffer
    (agent-diff-refresh)
    (let ((deadline (+ (float-time) 10)))
      (while (and (or agent-diff--process agent-diff--again) (< (float-time) deadline))
        (accept-process-output nil 0.02)))
    (should-not agent-diff--process)
    (should-not agent-diff--error)))

(defun agent-diff-test--replace-line (file old new)
  "In FILE, replace the line OLD with NEW."
  (let ((text (with-temp-buffer (insert-file-contents file) (buffer-string))))
    (agent-diff-test--write file (replace-regexp-in-string
                                  (concat "^" (regexp-quote old) "$") new text t t))))

(ert-deftest agent-diff-test-parse ()
  (let ((files (agent-diff-parse
                (concat "diff --git a/x.el b/x.el\nindex 1..2 100644\n--- a/x.el\n+++ b/x.el\n"
                        "@@ -1,2 +1,2 @@\n-old\n+new\n+more\n ctx\n"
                        "diff --git a/gone.txt b/gone.txt\ndeleted file mode 100644\n"
                        "--- a/gone.txt\n+++ /dev/null\n@@ -1 +0,0 @@\n-bye\n"))))
    (should (equal (mapcar (lambda (f) (plist-get f :path)) files) '("x.el" "gone.txt")))
    (should (equal (mapcar (lambda (f) (list (plist-get f :added) (plist-get f :removed))) files)
                   '((2 1) (0 1))))
    (should (equal (agent-diff-totals files) '(2 2 2)))))

(ert-deftest agent-diff-test-live-diff ()
  (agent-diff-test--with-repo
    (let ((buffer (agent-diff-buffer dir)))
      (agent-diff-test--settle buffer)
      (with-current-buffer buffer
        (should (equal (buffer-string) "No changes against HEAD.\n"))
        (should (string-match-p "\\[HEAD \\+0 −0\\]  turn —  session —  main \\+0 −0 · 0 files" (agent-diff--header))))
      ;; A change, and a file git does not track yet.
      (agent-diff-test--replace-line "a.txt" "a3" "a3 changed")
      (agent-diff-test--write "new/c.txt" "hello\nworld\n")
      (agent-diff-test--settle buffer)
      (with-current-buffer buffer
        (should (equal (mapcar (lambda (f) (plist-get f :path)) agent-diff--files)
                       '("a.txt" "new/c.txt")))
        (should (equal (agent-diff-totals) '(3 1 2)))
        (should (string-search "+a3 changed" (buffer-string)))
        (should (string-search "+hello" (buffer-string))))
      ;; The real index is untouched: nothing staged, c.txt untracked.
      (should (equal (agent-diff-test--git "diff" "--cached" "--name-only") ""))
      (should (string-search "?? new/" (agent-diff-test--git "status" "--porcelain"))))))

(ert-deftest agent-diff-test-keeps-view ()
  (agent-diff-test--with-repo
    (agent-diff-test--replace-line "a.txt" "a20" "a20 changed")
    (agent-diff-test--replace-line "b.txt" "b20" "b20 changed")
    (let ((buffer (agent-diff-buffer dir)))
      (agent-diff-test--settle buffer)
      (with-current-buffer buffer
        ;; Point on b.txt's added line.
        (goto-char (point-min))
        (search-forward "+b20 changed")
        (beginning-of-line)
        (let ((line (buffer-substring (line-beginning-position) (line-end-position))))
          ;; A change in a.txt, above point, adds a hunk there.
          (agent-diff-test--replace-line "a.txt" "a2" "a2 changed")
          (agent-diff-test--settle buffer)
          (should (string-search "+a2 changed" (buffer-string)))
          (should (equal (buffer-substring (line-beginning-position) (line-end-position)) line))
          (should (bolp))
          ;; A change below point leaves it alone too.
          (agent-diff-test--replace-line "b.txt" "b38" "b38 changed")
          (agent-diff-test--settle buffer)
          (should (equal (buffer-substring (line-beginning-position) (line-end-position)) line)))))))

(ert-deftest agent-diff-test-keeps-window-start ()
  (agent-diff-test--with-repo
    (agent-diff-test--replace-line "a.txt" "a20" "a20 changed")
    (agent-diff-test--replace-line "b.txt" "b20" "b20 changed")
    (let ((buffer (agent-diff-buffer dir)))
      (agent-diff-test--settle buffer)
      (set-window-buffer (selected-window) buffer)
      (with-current-buffer buffer
        (agent-diff--goto-heading "b.txt")
        (set-window-start (selected-window) (point))
        (agent-diff-test--replace-line "a.txt" "a2" "a2 changed")
        (agent-diff-test--settle buffer)
        (should (string-search "+a2 changed" (buffer-string)))
        (should (equal (save-excursion
                         (goto-char (window-start))
                         (buffer-substring-no-properties (point) (line-end-position)))
                       "▼ b.txt  +1 −1"))))))

(ert-deftest agent-diff-test-unchanged-text-is-not-touched ()
  (agent-diff-test--with-repo
    (agent-diff-test--replace-line "a.txt" "a5" "a5 changed")
    (let ((buffer (agent-diff-buffer dir)))
      (agent-diff-test--settle buffer)
      (with-current-buffer buffer
        (let ((tick (buffer-modified-tick)) (updated agent-diff--updated))
          ;; Nothing changed in the tree: the buffer is left alone.
          (agent-diff-test--settle buffer)
          (should (= tick (buffer-modified-tick)))
          (should (equal updated agent-diff--updated)))))))

(ert-deftest agent-diff-test-folding ()
  (agent-diff-test--with-repo
    (agent-diff-test--write "big.txt" (mapconcat (lambda (i) (format "line %d\n" i))
                                                 (number-sequence 1 500) ""))
    (agent-diff-test--write "yarn.lock" "lock\n")
    (let ((buffer (agent-diff-buffer dir)))
      (agent-diff-test--settle buffer)
      (with-current-buffer buffer
        (should (string-search "▶ big.txt  +500 −0  new file   500 lines folded (over 400) · TAB"
                               (agent-diff-test--heading buffer "big.txt")))
        (should (string-search "1 line folded (a generated file)"
                               (agent-diff-test--heading buffer "yarn.lock")))
        (should (string-search "· 2 folded (501 lines, S-TAB)" (substring-no-properties (agent-diff--header))))
        (should-not (string-search "+line 250" (buffer-string)))
        ;; The totals count folded files all the same.
        (should (equal (agent-diff-totals) '(501 0 2)))
        (agent-diff--goto-heading "big.txt")
        (agent-diff-toggle-file)
        (should (string-search "+line 250" (buffer-string)))
        (should (string-search "· 1 folded (1 lines" (substring-no-properties (agent-diff--header))))
        ;; Unfolded stays unfolded while the file keeps changing.
        (agent-diff-test--write "big.txt" (mapconcat (lambda (i) (format "line %d\n" i))
                                                     (number-sequence 1 600) ""))
        (agent-diff-test--settle buffer)
        (should (string-search "+line 599" (buffer-string)))
        (agent-diff--goto-heading "big.txt")
        (agent-diff-toggle-file)
        (should-not (string-search "+line 250" (buffer-string)))
        ;; Level 3: everything, big files too; level 1: headings only.
        (agent-diff-show-level 3)
        (should (string-search "+line 250" (buffer-string)))
        (should-not (string-search "folded" (agent-diff-test--heading buffer "big.txt")))
        (should-not (string-search "folded (" (substring-no-properties (agent-diff--header))))
        (agent-diff-show-level 1)
        (should (string-search "· 2 folded" (substring-no-properties (agent-diff--header))))))))

(ert-deftest agent-diff-test-no-commit-yet ()
  (let* ((dir (file-name-as-directory (make-temp-file "agent-diff-test" t)))
         (default-directory dir))
    (unwind-protect
        (progn
          (agent-diff-test--git "init" "-q")
          (agent-diff-test--write "first.txt" "one\n")
          (let ((buffer (agent-diff-buffer dir)))
            (agent-diff-test--settle buffer)
            (with-current-buffer buffer
              (should (equal (agent-diff-totals) '(1 0 1))))
            (kill-buffer buffer)))
      (delete-directory dir t))))

(defun agent-diff-test--wait-for (buffer string &optional absent)
  "Wait until BUFFER shows STRING (with ABSENT, no longer shows it)."
  (let ((deadline (+ (float-time) 10)))
    (while (and (< (float-time) deadline)
                (let ((found (with-current-buffer buffer (string-search string (buffer-string)))))
                  (if absent found (not found))))
      (accept-process-output nil 0.05))
    (with-current-buffer buffer
      (if absent
          (should-not (string-search string (buffer-string)))
        (should (string-search string (buffer-string)))))))

(ert-deftest agent-diff-test-file-notes ()
  (agent-diff-test--with-repo
    (agent-diff-test--replace-line "a.txt" "a3" "A3")
    (agent-diff-test--replace-line "b.txt" "b3" "B3")
    (let* ((notes (make-hash-table :test #'equal))
           (agent-diff-file-notes-functions
            (list (lambda (file) (gethash file notes))
                  (lambda (_) (error "Broken"))))
           (buffer (agent-diff-buffer dir))
           (heading (lambda (path)
                      (with-current-buffer buffer
                        (let ((h (assoc path (agent-diff--headings))))
                          (buffer-substring-no-properties (nth 1 h) (save-excursion
                                                                      (goto-char (nth 1 h))
                                                                      (line-end-position))))))))
      (agent-diff-test--settle buffer)
      ;; Nothing to say, and a function that fails says nothing.
      (should-not (string-match-p "error" (funcall heading "a.txt")))
      (puthash (expand-file-name "a.txt" dir) "2 errors" notes)
      ;; Drawn again without git, and only a.txt's heading says it.
      (with-current-buffer buffer
        (let ((agent-diff-git-program "/nonexistent/git"))
          (agent-diff-redraw buffer))
        (should-not agent-diff--process))
      (should (string-match-p "+1 −1  2 errors\\'" (funcall heading "a.txt")))
      (should-not (string-match-p "errors" (funcall heading "b.txt")))
      (with-current-buffer buffer
        (let ((h (assoc "a.txt" (agent-diff--headings))))
          (goto-char (nth 1 h))
          (search-forward "2 errors")
          (should (memq 'agent-diff-note (ensure-list (get-text-property (1- (point)) 'face)))))))))

(ert-deftest agent-diff-test-ere-quote ()
  (should (equal (agent-diff--ere-quote "a.b/c+(d)") "a\\.b/c\\+\\(d\\)"))
  (should (equal (agent-diff--ere-quote "x\\y") "x\\\\y")))

(ert-deftest agent-diff-test-follows-the-edit-log ()
  ;; file-notify events need the command loop, which batch has not:
  ;; the log is watched with fswatch here, as it is on macOS.
  (skip-unless (executable-find "fswatch"))
  (agent-diff-test--with-repo
    (let* ((agent-diff-log-directory (make-temp-file "agent-diff-log" t))
           (buffer (cl-letf (((symbol-function 'agent-diff--watch) #'ignore))
                     ;; Nothing watches the files: only the log can refresh it.
                     (agent-diff-buffer dir))))
      (unwind-protect
          (progn
            (agent-diff-test--settle buffer)
            (set-window-buffer (selected-window) buffer)
            (should (process-live-p agent-diff--log-watch))
            (should-not (buffer-local-value 'agent-diff--watcher buffer))
            (sleep-for 0.5)
            ;; The first line creates the log; the second is appended to
            ;; it, which is what kqueue would miss.
            (dolist (line '("a7" "a8"))
              (agent-diff-test--replace-line "a.txt" line (concat line " by an agent"))
              (with-temp-buffer
                (insert "{\"at\":1,\"path\":\"a.txt\",\"tool\":\"Edit\"}\n")
                (let ((inhibit-message t))
                  (append-to-file (point-min) (point-max) (agent-diff-log-file dir))))
              (agent-diff-test--wait-for buffer (concat "+" line " by an agent"))))
        (kill-buffer buffer)
        (should-not agent-diff--log-watch)
        (delete-directory agent-diff-log-directory t)))))

(ert-deftest agent-diff-test-follows-the-files ()
  (skip-unless (executable-find "fswatch"))
  (agent-diff-test--with-repo
    (let* ((agent-diff-log-directory (make-temp-file "agent-diff-log" t))
           (buffer (agent-diff-buffer dir)))
      (unwind-protect
          (progn
            (agent-diff-test--settle buffer)
            (set-window-buffer (selected-window) buffer)
            (should (process-live-p (buffer-local-value 'agent-diff--watcher buffer)))
            ;; fswatch needs a moment to start listening.
            (sleep-for 0.5)
            (agent-diff-test--replace-line "b.txt" "b9" "b9 from a shell")
            (agent-diff-test--wait-for buffer "+b9 from a shell")
            ;; A commit moves HEAD: the change leaves the diff.
            (agent-diff-test--git "commit" "-q" "-am" "b9")
            (agent-diff-test--wait-for buffer "+b9 from a shell" t))
        (let ((watcher (buffer-local-value 'agent-diff--watcher buffer)))
          (kill-buffer buffer)
          (should-not (process-live-p watcher)))
        (delete-directory agent-diff-log-directory t)))))

(ert-deftest agent-diff-test-hidden-buffer-waits ()
  (agent-diff-test--with-repo
    (let* ((agent-diff-fswatch-program nil)
           (agent-diff-log-directory (make-temp-file "agent-diff-log" t))
           (buffer (agent-diff-buffer dir))
           (other (get-buffer-create "*agent-diff-test-other*")))
      (unwind-protect
          (progn
            (agent-diff-test--settle buffer)
            (set-window-buffer (selected-window) other)
            (agent-diff-test--replace-line "a.txt" "a11" "a11 unseen")
            (agent-diff--changed buffer)
            (should (buffer-local-value 'agent-diff--stale buffer))
            (should-not (buffer-local-value 'agent-diff--timer buffer))
            ;; Shown again: it catches up.
            (set-window-buffer (selected-window) buffer)
            (agent-diff--on-shown)
            (agent-diff-test--wait-for buffer "+a11 unseen"))
        (kill-buffer buffer)
        (kill-buffer other)
        (delete-directory agent-diff-log-directory t)))))

(defun agent-diff-test--snapshot ()
  "Snapshot the working tree as the hook does; return the tree id."
  (let* ((tmp (make-temp-file "agent-diff-index"))
         (process-environment (cons (concat "GIT_INDEX_FILE=" tmp) process-environment)))
    (unwind-protect
        (progn
          (copy-file (expand-file-name ".git/index") tmp t)
          (agent-diff-test--git "add" "-A")
          (string-trim (agent-diff-test--git "write-tree")))
      (delete-file tmp))))

(defun agent-diff-test--log (root &rest entry)
  "Append ENTRY, a plist, to ROOT's edit log."
  (with-temp-buffer
    (insert (json-serialize entry) "\n")
    (let ((inhibit-message t))
      (append-to-file (point-min) (point-max) (agent-diff-log-file root)))))

(ert-deftest agent-diff-test-agents-and-baselines ()
  (agent-diff-test--with-repo
    (let* ((agent-diff-fswatch-program nil)
           (agent-diff-log-directory (make-temp-file "agent-diff-log" t))
           (t0 (+ (truncate (float-time)) 5)))
      (unwind-protect
          (progn
            ;; alpha's session starts on a clean tree.
            (agent-diff-test--log dir :event "session" :session "s1" :agent "alpha"
                                  :at t0 :tree (agent-diff-test--snapshot))
            ;; beta edits a.txt, then alpha edits it too.
            (agent-diff-test--replace-line "a.txt" "a30" "a30 by beta")
            (agent-diff-test--log dir :event "edit" :session "s2" :agent "beta"
                                  :at (+ t0 1) :path "a.txt" :tool "Edit")
            (agent-diff-test--replace-line "a.txt" "a3" "a3 by alpha")
            (agent-diff-test--log dir :event "edit" :session "s1" :agent "alpha"
                                  :at (+ t0 2) :path "a.txt" :tool "Edit")
            ;; You prompt alpha again; then it edits b.txt.
            (agent-diff-test--log dir :event "turn" :session "s1" :agent "alpha"
                                  :at (+ t0 3) :tree (agent-diff-test--snapshot))
            (agent-diff-test--replace-line "b.txt" "b5" "b5 by alpha")
            (agent-diff-test--log dir :event "edit" :session "s1" :agent "alpha"
                                  :at (+ t0 4) :path "b.txt" :tool "Write")
            (let ((buffer (agent-diff-buffer dir)))
              (agent-diff-test--settle buffer)
              (with-current-buffer buffer
                ;; The totals against each baseline; alpha edited last.
                (should (equal (alist-get 'head agent-diff--stats) '(3 3 2)))
                (should (equal (alist-get 'turn agent-diff--stats) '(1 1 1)))
                (should (equal (alist-get 'session agent-diff--stats) '(3 3 2)))
                (should (equal (agent-diff--active) "s1"))
                (let ((header (substring-no-properties (agent-diff--header))))
                  (should (string-search "[HEAD +3 −3]  turn +1 −1  session +3 −3" header))
                  (should (string-search "· alpha" header)))
                ;; Who edited what, since HEAD.
                (should (equal (agent-diff--editors "a.txt") '("s1" "s2")))
                (should (equal (agent-diff--editors "b.txt") '("s1")))
                ;; The latest edits, newest first, at the top.
                (should (string-prefix-p "  " (buffer-string)))
                (let ((top (split-string (buffer-string) "\n")))
                  (should (string-match-p "Write  b.txt  alpha" (nth 0 top)))
                  (should (string-match-p "Edit   a.txt  alpha" (nth 1 top)))
                  (should (string-match-p "Edit   a.txt  beta" (nth 2 top))))
                ;; The turn: only what alpha did since your last prompt.
                (agent-diff-cycle-baseline)
                (agent-diff-test--settle buffer)
                (should (eq agent-diff--baseline 'turn))
                (should (equal (mapcar (lambda (f) (plist-get f :path)) agent-diff--files) '("b.txt")))
                (should (string-search "+b5 by alpha" (buffer-string)))
                (should-not (string-search "a30 by beta" (buffer-string)))
                (agent-diff-cycle-baseline)
                (agent-diff-test--settle buffer)
                (should (eq agent-diff--baseline 'session))
                (agent-diff-cycle-baseline)
                (agent-diff-test--settle buffer)
                (should (eq agent-diff--baseline 'main))
                (agent-diff-cycle-baseline)
                (agent-diff-test--settle buffer)
                (should (eq agent-diff--baseline 'head))
                ;; Only beta's files, once beta is picked.
                (setq agent-diff--pinned "s2")
                (agent-diff-test--settle buffer)
                (agent-diff-only-agent)
                (should (equal (mapcar (lambda (f) (plist-get f :path)) agent-diff--files) '("a.txt")))
                (should (string-search ", only its 1" (substring-no-properties (agent-diff--header))))
                ;; beta has no snapshots: its turn and session are unknown.
                (should-not (alist-get 'turn agent-diff--stats))
                (agent-diff-only-agent)
                (should (= (length agent-diff--files) 2)))
              (kill-buffer buffer)))
        (delete-directory agent-diff-log-directory t)))))

(defun agent-diff-test--at (buffer string)
  "Put point in BUFFER on the line holding STRING."
  (with-current-buffer buffer
    (goto-char (point-min))
    (should (search-forward string nil t))
    (beginning-of-line)))

(defun agent-diff-test--heading (buffer path)
  "Return what BUFFER's heading of PATH shows after it."
  (with-current-buffer buffer
    (save-excursion
      (should (agent-diff--goto-heading path))
      (buffer-substring-no-properties (point) (line-end-position)))))

(ert-deftest agent-diff-test-stage-unstage-revert ()
  (agent-diff-test--with-repo
    (let* ((agent-diff-fswatch-program nil)
           (agent-diff-log-directory (make-temp-file "agent-diff-log" t))
           (buffer (agent-diff-buffer dir)))
      (unwind-protect
          (progn
            ;; Two hunks in a.txt, and a new file.
            (agent-diff-test--replace-line "a.txt" "a3" "a3 one")
            (agent-diff-test--replace-line "a.txt" "a30" "a30 two")
            (agent-diff-test--write "c.txt" "new\n")
            (agent-diff-test--settle buffer)
            (with-current-buffer buffer
              ;; The second hunk only.
              (agent-diff-test--at buffer "+a30 two")
              (agent-diff-stage)
              (agent-diff-test--settle buffer)
              (should (equal (agent-diff-test--git "diff" "--cached" "--name-only") "a.txt\n"))
              (let ((staged (agent-diff-test--git "diff" "--cached")))
                (should (string-search "+a30 two" staged))
                (should-not (string-search "a3 one" staged)))
              (should (string-search "partly staged" (agent-diff-test--heading buffer "a.txt")))
              ;; Point stays on the hunk: nothing on screen changed but the note.
              (should (looking-at "\\+a30 two"))
              (agent-diff-unstage)
              (agent-diff-test--settle buffer)
              (should (equal (agent-diff-test--git "diff" "--cached" "--name-only") ""))
              ;; The whole file, then the new file's only hunk.
              (agent-diff-stage-file)
              (agent-diff-test--settle buffer)
              (should (string-search "  staged" (agent-diff-test--heading buffer "a.txt")))
              (should-not (string-search "partly" (agent-diff-test--heading buffer "a.txt")))
              (agent-diff-test--at buffer "+new")
              (agent-diff-stage)
              (agent-diff-test--settle buffer)
              (should (equal (agent-diff-test--git "diff" "--cached" "--name-only") "a.txt\nc.txt\n"))
              (agent-diff-test--at buffer "+a3 one")
              (agent-diff-unstage-file)
              (agent-diff-test--settle buffer)
              (should (equal (agent-diff-test--git "diff" "--cached" "--name-only") "c.txt\n"))
              ;; Commit what is staged (no Magit under -Q: it asks for a message).
              (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "add c")))
                (agent-diff-commit))
              (agent-diff-test--settle buffer)
              (should (equal (agent-diff-test--git "log" "-1" "--format=%s") "add c\n"))
              (should-not (string-search "c.txt" (buffer-string)))
              (should-error (agent-diff-commit) :type 'user-error)
              ;; Revert the first hunk; asked first, and no means no.
              (agent-diff-test--at buffer "+a3 one")
              (cl-letf (((symbol-function 'y-or-n-p) #'ignore)) (agent-diff-revert))
              (should (string-search "a3 one" (agent-diff-test--git "diff")))
              (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) t))) (agent-diff-revert))
              (agent-diff-test--settle buffer)
              (let ((left (agent-diff-test--git "diff")))
                (should-not (string-search "a3 one" left))
                (should (string-search "a30 two" left)))
              ;; Reverting a new file's hunk deletes it.
              (agent-diff-test--write "d.txt" "gone soon\n")
              (agent-diff-test--settle buffer)
              (agent-diff-test--at buffer "+gone soon")
              (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) t))) (agent-diff-revert))
              (should-not (file-exists-p (expand-file-name "d.txt" dir)))
              ;; Not on a hunk.
              (goto-char (point-min))
              (should-error (agent-diff-stage) :type 'user-error)))
        (kill-buffer buffer)
        (delete-directory agent-diff-log-directory t)))))

(defun agent-diff-test--fresh (buffer)
  "Return the texts BUFFER highlights as new."
  (with-current-buffer buffer
    (mapcar (lambda (ov) (buffer-substring-no-properties (overlay-start ov) (overlay-end ov)))
            (seq-filter (lambda (ov) (overlay-get ov 'agent-diff-fresh))
                        (overlays-in (point-min) (point-max))))))

(ert-deftest agent-diff-test-review-aids ()
  (agent-diff-test--with-repo
    (let* ((agent-diff-fswatch-program nil)
           (agent-diff-fade-seconds 0.3)
           (agent-diff-log-directory (make-temp-file "agent-diff-log" t))
           (buffer (agent-diff-buffer dir)))
      (unwind-protect
          (with-current-buffer buffer
            (set-window-buffer (selected-window) buffer)
            (agent-diff-test--replace-line "a.txt" "a3" "a3 one")
            (agent-diff-test--settle buffer)
            ;; The first render has nothing new: it is all new.
            (agent-diff-test--replace-line "b.txt" "b3" "b3 one")
            (agent-diff-test--settle buffer)
            (let ((fresh (agent-diff-test--fresh buffer)))
              (should (= (length fresh) 1))
              (should (string-search "+b3 one" (car fresh))))
            ;; A new file is one hunk: editing a line of it lights that
            ;; line alone, not the file.
            (agent-diff-test--write "new.txt" (mapconcat (lambda (i) (format "n%d\n" i))
                                                         (number-sequence 1 50) ""))
            (agent-diff-test--settle buffer)
            (let ((deadline (+ (float-time) 3)))
              (while (and (agent-diff-test--fresh buffer) (< (float-time) deadline))
                (accept-process-output nil 0.05)))
            (agent-diff-test--replace-line "new.txt" "n25" "n25 edited")
            (agent-diff-test--settle buffer)
            (should (equal (agent-diff-test--fresh buffer) '("+n25 edited\n")))
            (delete-file "new.txt")
            (agent-diff-test--settle buffer)
            ;; It fades away.
            (let ((deadline (+ (float-time) 3)))
              (while (and (agent-diff-test--fresh buffer) (< (float-time) deadline))
                (accept-process-output nil 0.05)))
            (should-not (agent-diff-test--fresh buffer))
            ;; Nobody logged that edit: it is listed as a change.
            (should (string-match-p "^  [0-9:]+  change b.txt" (buffer-string)))
            ;; Reviewed: dimmed, counted, and forgotten once it changes.
            (agent-diff-test--at buffer "+a3 one")
            (agent-diff-toggle-reviewed)
            (should (string-search "1/2 reviewed" (substring-no-properties (agent-diff--header))))
            (should (seq-find (lambda (ov) (eq (overlay-get ov 'face) 'agent-diff-reviewed))
                              (overlays-in (point-min) (point-max))))
            ;; Point went on to the next hunk.
            (should (looking-at "@@"))
            ;; Another hunk changing keeps it.
            (agent-diff-test--replace-line "b.txt" "b3 one" "b3 two")
            (agent-diff-test--settle buffer)
            (should (string-search "1/2 reviewed" (substring-no-properties (agent-diff--header))))
            (agent-diff-test--replace-line "a.txt" "a3 one" "a3 changed")
            (agent-diff-test--settle buffer)
            (should-not (string-search "reviewed" (substring-no-properties (agent-diff--header))))
            ;; A whole file, then not.
            (agent-diff-test--at buffer "+b3 two")
            (agent-diff-toggle-reviewed-file)
            (should (string-search "1/2 reviewed" (substring-no-properties (agent-diff--header))))
            (agent-diff-toggle-reviewed-file)
            (should-not (string-search "reviewed" (substring-no-properties (agent-diff--header))))
            ;; Follow: point stays put without it, goes to the change with it.
            (goto-char (point-min))
            (agent-diff-test--replace-line "b.txt" "b38" "b38 far")
            (agent-diff-test--settle buffer)
            (should (= (point) (point-min)))
            (agent-diff-follow-mode)
            (should (string-search "following" (agent-diff--header)))
            (agent-diff-test--replace-line "a.txt" "a35" "a35 far")
            (agent-diff-test--settle buffer)
            (should (looking-at "@@"))
            (should (string-search "a35 far" (buffer-substring (point) (save-excursion (forward-line 8) (point)))))
            (should (= (window-point) (point)))
            ;; A new baseline is a new diff, not new hunks.
            (let ((deadline (+ (float-time) 3)))
              (while (and (agent-diff-test--fresh buffer) (< (float-time) deadline))
                (accept-process-output nil 0.05)))
            (agent-diff-test--log dir :event "turn" :session "s1" :at 1
                                  :tree (agent-diff-test--snapshot))
            (agent-diff-test--log dir :event "edit" :session "s1" :at 2
                                  :path "a.txt" :tool "Edit")
            (agent-diff-test--settle buffer)
            (agent-diff-cycle-baseline)
            (should (eq agent-diff--baseline 'turn))
            (agent-diff-test--settle buffer)
            (should-not (agent-diff-test--fresh buffer)))
        (kill-buffer buffer)
        (delete-directory agent-diff-log-directory t)))))

(defun agent-diff-test--wait (pred)
  "Wait up to 10 seconds for PRED to return non-nil; return its value."
  (let ((deadline (+ (float-time) 10)) value)
    (while (and (not (setq value (funcall pred))) (< (float-time) deadline))
      (accept-process-output nil 0.05))
    value))

(ert-deftest agent-diff-test-unreviewed ()
  (skip-unless (executable-find "fswatch"))
  (agent-diff-test--with-repo
    (let ((now (truncate (float-time))))
      (unwind-protect
          (progn
            ;; Two hunks by an agent, one by hand.
            (agent-diff-test--log dir :event "turn" :session "s1" :agent "alpha" :at (- now 60)
                                  :tree (agent-diff-test--snapshot))
            (agent-diff-test--replace-line "a.txt" "a3" "a3 by alpha")
            (agent-diff-test--replace-line "a.txt" "a30" "a30 by alpha")
            (agent-diff-test--log dir :event "edit" :session "s1" :at (- now 50)
                                  :path "a.txt" :tool "Edit")
            (agent-diff-test--replace-line "b.txt" "b3" "b3 by hand")
            (agent-diff-track-mode 1)
            (should (agent-diff-test--wait
                     (lambda () (equal (cdr (car (agent-diff-unreviewed)))
                                       (list (file-truename dir) :hunks 2 :lines 4 :files 1)))))
            ;; Marked in the diff: counted again at once, and kept.
            (let ((buffer (agent-diff-buffer (file-truename dir))))
              (agent-diff-test--settle buffer)
              (with-current-buffer buffer
                (goto-char (point-min))
                (search-forward "+a3 by alpha")
                (agent-diff-toggle-reviewed)
                (should (equal (agent-diff--reviewed-count) '(1 . 3))))
              (should (equal (plist-get (car (agent-diff-unreviewed)) :hunks) 1))
              (agent-diff--write-reviews)
              (should (file-exists-p (agent-diff-reviews-file)))
              (kill-buffer buffer))
            ;; Read back by a new Emacs.
            (setq agent-diff--reviews nil)
            (let ((buffer (agent-diff-buffer (file-truename dir))))
              (agent-diff-test--settle buffer)
              (with-current-buffer buffer
                (should (equal (agent-diff--reviewed-count) '(1 . 3)))
                ;; Against the turn, the hunks are other ones: marks stay.
                (agent-diff-set-baseline 'turn)
                (agent-diff-test--settle buffer)
                (should (= (hash-table-count agent-diff--reviewed) 1)))
              ;; Staged: one hunk of alpha's not reviewed; b.txt is not alpha's.
              (agent-diff-test--git "add" "a.txt" "b.txt")
              (should (equal (agent-diff-unreviewed-staged dir) '(1 . 2)))
              ;; Committed, it is gone from the diff, and its mark too.
              (agent-diff-test--git "commit" "-q" "-m" "alpha")
              (with-current-buffer buffer
                (agent-diff-set-baseline 'head)
                (agent-diff-test--settle buffer)
                (should (= (hash-table-count agent-diff--reviewed) 0)))
              (kill-buffer buffer)))
        (agent-diff-track-mode -1)))))

(ert-deftest agent-diff-test-track-mode ()
  (skip-unless (executable-find "fswatch"))
  (agent-diff-test--with-repo
    (let* ((agent-diff-log-directory (make-temp-file "agent-diff-log" t))
           (changed 0)
           (agent-diff-totals-changed-hook (list (lambda () (cl-incf changed))))
           (now (truncate (float-time))))
      (unwind-protect
          (progn
            ;; alpha in pane %9: its session, a first edit, then a turn.
            (agent-diff-test--log dir :event "session" :session "s1" :agent "alpha" :pane "%9"
                                  :at (- now 60) :tree (agent-diff-test--snapshot))
            (agent-diff-test--replace-line "a.txt" "a3" "a3 early")
            (agent-diff-test--log dir :event "edit" :session "s1" :at (- now 50) :pane "%9"
                                  :path "a.txt" :tool "Edit")
            (agent-diff-test--log dir :event "turn" :session "s1" :at (- now 40) :pane "%9"
                                  :tree (agent-diff-test--snapshot))
            (agent-diff-test--replace-line "a.txt" "a30" "a30 this turn")
            (agent-diff-test--log dir :event "edit" :session "s1" :at (- now 30) :pane "%9"
                                  :path "a.txt" :tool "Edit")
            ;; Someone else's change, in a file alpha never touched.
            (agent-diff-test--replace-line "b.txt" "b3" "b3 by hand")
            (agent-diff-track-mode 1)
            (should (agent-diff-test--wait (lambda () (agent-diff-pane-totals "%9"))))
            (let ((totals (agent-diff-pane-totals "%9")))
              (should (equal (plist-get totals :name) "alpha"))
              (should (equal (plist-get totals :root) (file-truename dir)))
              (should (equal (plist-get totals :turn) '(1 1 1)))
              (should (equal (plist-get totals :session) '(2 2 1))))
            (should (> changed 0))
            ;; Another edit, picked up from the log with no diff buffer.
            (agent-diff-test--write "c.txt" "one\ntwo\n")
            (agent-diff-test--log dir :event "edit" :session "s1" :at now :pane "%9"
                                  :path "c.txt" :tool "Write")
            (should (agent-diff-test--wait
                     (lambda () (equal (plist-get (agent-diff-pane-totals "%9") :turn) '(3 1 2)))))
            ;; beta, with no snapshots, is listed with unknown totals.
            (agent-diff-test--log dir :event "edit" :session "s2" :agent "beta" :at (1+ now)
                                  :path "b.txt" :tool "Edit")
            (should (agent-diff-test--wait
                     (lambda () (= (length (agent-diff-agent-totals)) 2))))
            (let ((beta (car (agent-diff-agent-totals))))
              (should (equal (plist-get beta :name) "beta"))
              (should-not (plist-get beta :turn)))
            (agent-diff-track-mode -1)
            (should-not (agent-diff-pane-totals "%9"))
            (should-not (agent-diff-agent-totals))
            (should-not agent-diff--log-watch))
        (agent-diff-track-mode -1)
        (delete-directory agent-diff-log-directory t)))))

;; An agent that changes two repositories: they keep their order, the
;; one its session began in first, whichever it changed last.
(ert-deftest agent-diff-test-two-repositories ()
  (skip-unless (executable-find "fswatch"))
  (agent-diff-test--with-repo
    (let* ((other (file-name-as-directory (make-temp-file "agent-diff-other" t)))
           (now (truncate (float-time)))
           (root (agent-diff-root dir))
           other-root)
      (unwind-protect
          (progn
            (let ((default-directory other))
              (agent-diff-test--git "init" "-q" "-b" "main")
              (agent-diff-test--write "x.txt" "x1\nx2\n")
              (agent-diff-test--git "add" "-A")
              (agent-diff-test--git "commit" "-q" "-m" "init")
              (setq other-root (agent-diff-root other)))
            ;; Began in the first repository, then edited both, the other last.
            (agent-diff-test--log root :event "session" :session "s1" :agent "alpha" :pane "%9"
                                  :at (- now 60) :tree (agent-diff-test--snapshot))
            (agent-diff-test--log root :event "turn" :session "s1" :pane "%9"
                                  :at (- now 40) :tree (agent-diff-test--snapshot))
            (agent-diff-test--replace-line "a.txt" "a3" "a3 changed")
            (agent-diff-test--log root :event "edit" :session "s1" :pane "%9"
                                  :at (- now 30) :path "a.txt" :tool "Edit")
            (let ((default-directory other))
              (let ((tree (agent-diff-test--snapshot)))
                (agent-diff-test--log other-root :event "session" :session "s1" :pane "%9"
                                      :at (- now 20) :tree tree)
                (agent-diff-test--log other-root :event "turn" :session "s1" :pane "%9"
                                      :at (- now 40) :tree tree))
              (agent-diff-test--write "x.txt" "x1\nx2 changed\n")
              (agent-diff-test--log other-root :event "edit" :session "s1" :pane "%9"
                                    :at now :path "x.txt" :tool "Edit"))
            (agent-diff-track-mode 1)
            (should (agent-diff-test--wait
                     (lambda () (= (length (agent-diff-pane-repositories "%9")) 2))))
            (should (equal (mapcar (lambda (e) (plist-get e :root))
                                   (agent-diff-pane-repositories "%9"))
                           (list root other-root)))
            (should (equal (plist-get (agent-diff-pane-totals "%9") :root) root))
            (should (equal (plist-get (cadr (agent-diff-pane-repositories "%9")) :turn)
                           '(1 1 1)))
            ;; Its diff names both, and o goes to the other with it.
            (let ((buffer (agent-diff-show-agent root "s1")))
              (with-current-buffer buffer
                (agent-diff-test--settle buffer)
                (should (equal (mapcar (lambda (r) (list (plist-get r :name) (plist-get r :shown)))
                                       (agent-diff-header-repositories))
                               (list (list (file-name-nondirectory (directory-file-name root)) t)
                                     (list (file-name-nondirectory (directory-file-name other-root))
                                           nil))))
                (should (string-search "(o)" (agent-diff--header)))
                (agent-diff-other-repository))
              (with-current-buffer (window-buffer)
                (should (equal agent-diff--root other-root))
                (should (equal agent-diff--pinned "s1"))
                (agent-diff-other-repository))
              (should (eq (window-buffer) buffer))))
        (agent-diff-track-mode -1)
        (dolist (b (buffer-list))
          (when (equal (buffer-local-value 'agent-diff--root b) other-root)
            (kill-buffer b)))
        (delete-directory other t)))))

(ert-deftest agent-diff-test-review-fixes ()
  (agent-diff-test--with-repo
    (let* ((agent-diff-fswatch-program nil)
           (agent-diff-log-directory (make-temp-file "agent-diff-log" t))
           (wrapper (make-temp-file "git-noisy" nil nil
                                    (format "#!/bin/sh\necho 'warning: noise' >&2\nexec %s \"$@\"\n"
                                            (executable-find "git")))))
      (set-file-modes wrapper #o755)
      (unwind-protect
          (progn
            (agent-diff-test--replace-line "a.txt" "a3" "a3 one")
            ;; A tracker for the same repository is not a diff buffer.
            (agent-diff-test--log dir :event "edit" :session "s1" :at 1 :path "a.txt" :tool "Edit")
            (agent-diff--track-log (agent-diff-log-file dir))
            (should (gethash (file-name-base (agent-diff-log-file dir)) agent-diff--trackers))
            (let ((buffer (agent-diff-buffer dir)))
              (should (eq (buffer-local-value 'major-mode buffer) 'agent-diff-mode))
              (agent-diff-test--settle buffer)
              (with-current-buffer buffer
                ;; Git's warnings stay out of the diff.
                (let ((agent-diff-git-program wrapper))
                  (agent-diff-test--settle buffer))
                (should-not (string-search "warning" (buffer-string)))
                (should (string-search "+a3 one" (buffer-string)))
                ;; A baseline with no snapshot falls back to HEAD.
                (setq agent-diff--baseline 'turn)
                (agent-diff-test--settle buffer)
                (should (eq agent-diff--baseline 'head))
                ;; A snapshot that is gone: its message, not the preamble.
                (agent-diff-test--log dir :event "turn" :session "s1" :at 2
                                      :tree "0123456789012345678901234567890123456789")
                (agent-diff-test--log dir :event "edit" :session "s1" :at 3 :path "a.txt" :tool "Edit")
                (setq agent-diff--baseline 'turn)
                (agent-diff-refresh)
                (let ((deadline (+ (float-time) 10)))
                  (while (and agent-diff--process (< (float-time) deadline))
                    (accept-process-output nil 0.02)))
                (should (string-match-p "snapshot 0123.* is gone" agent-diff--error))
                (should-not (string-search "agent-diff-" agent-diff--error)))
              (kill-buffer buffer)))
        (agent-diff-track-mode -1)
        (delete-file wrapper)
        (delete-directory agent-diff-log-directory t)))))

(ert-deftest agent-diff-test-log-trimmed ()
  (agent-diff-test--with-repo
    (let* ((agent-diff-fswatch-program nil)
           (agent-diff-log-directory (make-temp-file "agent-diff-log" t))
           (log (agent-diff-log-file dir)))
      (unwind-protect
          (with-temp-buffer
            (setq agent-diff--root dir)
            (dotimes (i 30)
              (agent-diff-test--log dir :event "edit" :session "s1" :at i
                                    :path (format "old%d" i) :tool "Edit"))
            (agent-diff--read-log)
            (should (gethash "old29" (plist-get (agent-diff--agent "s1") :edits)))
            ;; Trimmed as the hook does, into a new file that is no
            ;; shorter than what was read: only its inode says so.
            (let ((tmp (concat log ".tmp")))
              (with-temp-file tmp
                (dotimes (i 40)
                  (insert (json-serialize (list :event "edit" :session "s2" :at i
                                                :path (format "new%d" i) :tool "Edit"))
                          "\n")))
              (rename-file tmp log t))
            (agent-diff--read-log)
            (should-not (agent-diff--agent "s1"))
            (should (= (hash-table-count (plist-get (agent-diff--agent "s2") :edits)) 40)))
        (delete-directory agent-diff-log-directory t)))))

(ert-deftest agent-diff-test-updated-time ()
  "Only a change to the files counts as one, not folding or a baseline."
  (agent-diff-test--with-repo
    (let* ((agent-diff-fswatch-program nil)
           (agent-diff-log-directory (make-temp-file "agent-diff-log" t)))
      (unwind-protect
          (let ((buffer (agent-diff-buffer dir)))
            (agent-diff-test--replace-line "a.txt" "a3" "a3 one")
            (agent-diff-test--settle buffer)
            (with-current-buffer buffer
              (setq agent-diff--updated 1)
              (dotimes (_ 3) (agent-diff-cycle-levels))
              (agent-diff-toggle-reviewed-file)
              (agent-diff-test--settle buffer)
              (agent-diff-cycle-baseline)
              (agent-diff-test--settle buffer)
              (should (equal agent-diff--updated 1))
              (agent-diff-test--replace-line "a.txt" "a3 one" "a3 two")
              (agent-diff-test--settle buffer)
              (should (> agent-diff--updated 1))))
        (delete-directory agent-diff-log-directory t)))))

(ert-deftest agent-diff-test-main-baseline ()
  (agent-diff-test--with-repo
    (let* ((agent-diff-fswatch-program nil)
           (agent-diff-log-directory (make-temp-file "agent-diff-log" t))
           (buffer nil)
           (stat (lambda () (cdr (assq 'main (buffer-local-value 'agent-diff--stats buffer))))))
      (unwind-protect
          (progn
            (agent-diff-test--git "checkout" "-q" "-b" "topic")
            (agent-diff-test--replace-line "a.txt" "a3" "a3 committed")
            (agent-diff-test--git "commit" "-q" "-a" "-m" "topic")
            ;; main moves on by itself: none of the topic branch's doing.
            (agent-diff-test--git "checkout" "-q" "main")
            (agent-diff-test--replace-line "b.txt" "b9" "b9 on main")
            (agent-diff-test--git "commit" "-q" "-a" "-m" "main")
            (agent-diff-test--git "checkout" "-q" "topic")
            (agent-diff-test--replace-line "a.txt" "a30" "a30 not yet")
            (setq buffer (agent-diff-buffer dir))
            (agent-diff-test--settle buffer)
            (with-current-buffer buffer
              (should (equal agent-diff--main "main"))
              (should (equal (alist-get 'head agent-diff--stats) '(1 1 1)))
              (should (equal (funcall stat) '(2 2 1)))
              ;; No agent: the cycle goes from HEAD to main and back.
              (agent-diff-cycle-baseline)
              (agent-diff-test--settle buffer)
              (should (eq agent-diff--baseline 'main))
              (should (string-search "+a3 committed" (buffer-string)))
              (should (string-search "+a30 not yet" (buffer-string)))
              (should-not (string-search "b9 on main" (buffer-string)))
              (let ((b (seq-find (lambda (b) (plist-get b :shown)) (agent-diff-header-baselines))))
                (should (equal (plist-get b :label) "main"))
                (should (= (plist-get b :added) 2)))
              (agent-diff-cycle-baseline)
              (should (eq agent-diff--baseline 'head))
              (agent-diff-test--settle buffer)
              ;; A branch of your choice.
              (let ((agent-diff-main-branch "topic"))
                (agent-diff-test--settle buffer)
                (should (equal agent-diff--main "topic"))
                (should (equal (funcall stat) '(1 1 1))))
              ;; No main branch to be found.
              (agent-diff-test--git "branch" "-m" "main" "other")
              (agent-diff-test--settle buffer)
              (should (eq agent-diff--main 'none))
              (should-not (funcall stat))
              (agent-diff-cycle-baseline)
              (agent-diff-test--settle buffer)
              (should (eq agent-diff--baseline 'head))))
        (delete-directory agent-diff-log-directory t)))))

(ert-deftest agent-diff-test-fetch-main ()
  "Once the branch is merged upstream, a fetch takes it out of the main baseline."
  (agent-diff-test--with-repo
    (let* ((agent-diff-fswatch-program nil)
           (upstream dir)
           (clone (file-name-as-directory (make-temp-file "agent-diff-clone" t)))
           (buffer nil)
           (stat (lambda () (cdr (assq 'main (buffer-local-value 'agent-diff--stats buffer)))))
           (wait (lambda ()
                   (let ((deadline (+ (float-time) 10)))
                     (while (and (process-live-p (buffer-local-value 'agent-diff--fetch buffer))
                                 (< (float-time) deadline))
                       (accept-process-output nil 0.02)))
                   (agent-diff-test--settle buffer))))
      (unwind-protect
          (let ((default-directory clone))
            (agent-diff-test--git "clone" "-q" upstream ".")
            (agent-diff-test--git "checkout" "-q" "-b" "topic")
            (agent-diff-test--replace-line "a.txt" "a3" "a3 merged")
            (agent-diff-test--git "commit" "-q" "-a" "-m" "topic")
            (agent-diff-test--git "push" "-q" "origin" "topic")
            (setq buffer (agent-diff-buffer clone))
            (agent-diff-test--settle buffer)
            (with-current-buffer buffer
              (should (equal agent-diff--main "origin/main"))
              (should (equal (funcall stat) '(1 1 1)))
              ;; Merged upstream: nothing changes here until a fetch.
              (let ((default-directory upstream))
                (agent-diff-test--git "merge" "-q" "--no-ff" "-m" "merge" "topic"))
              (agent-diff-test--settle buffer)
              (should (equal (funcall stat) '(1 1 1)))
              (agent-diff-fetch-main)
              (funcall wait)
              (should (equal (funcall stat) '(0 0 0)))
              ;; A local main branch has nothing to fetch.
              (let ((agent-diff--main "main"))
                (should-error (agent-diff-fetch-main) :type 'user-error))))
        (when (buffer-live-p buffer) (kill-buffer buffer))
        (delete-directory clone t)))))

(ert-deftest agent-diff-test-tint ()
  (pcase-dolist (`(,page ,ink ,added ,removed)
                 '(("#ffffff" "#202020" "#d0f0d0" "#ffd8d5")
                   ("#101010" "#e0e0e0" "#003a2f" "#4b1208")
                   ;; A theme with no colours of its own.
                   ("#202020" "#d0d0d0" "#333333" "#2a2a2a")))
    (cl-letf (((symbol-function 'face-background)
               (lambda (f &rest _) (pcase f ('default page) ('diff-added added)
                                          ('diff-removed removed))))
              ((symbol-function 'face-foreground)
               (lambda (f &rest _) (and (eq f 'default) ink))))
      (with-temp-buffer
        (let* ((light (lambda (c) (car (agent-diff--lch c))))
               (chroma (lambda (c) (nth 1 (agent-diff--lch c))))
               (add (agent-diff-color 'added 'line))
               (del (agent-diff-color 'removed 'line)))
          ;; Near the page, coloured, unlike each other; a word stands out more.
          (dolist (c (list add del))
            (should (< 1 (abs (- (funcall light c) (funcall light page))) 10))
            (should (< 3 (funcall chroma c) 17)))
          (should-not (equal add del))
          (should (> (funcall chroma (agent-diff-color 'added 'word)) (funcall chroma add)))
          (agent-diff--apply-tint)
          (let ((before face-remapping-alist))
            (should (assq 'diff-added before))
            (agent-diff--apply-tint)
            (should (eq before face-remapping-alist)))
          ;; nil: the theme's own.
          (let ((agent-diff-tint nil))
            (agent-diff--apply-tint)
            (should-not (cdr (assq 'diff-added face-remapping-alist))))))))
  ;; A terminal that does not say: no tint, no error.
  (cl-letf (((symbol-function 'face-background) (lambda (&rest _) "unspecified-bg")))
    (with-temp-buffer
      (should-not (agent-diff-color 'added 'line))
      (agent-diff--apply-tint)
      (should-not face-remapping-alist))))

;; Batch Emacs runs no font lock, so this calls the matcher itself.
(ert-deftest agent-diff-test-syntax ()
  (agent-diff-test--with-repo
    (agent-diff-test--write "c.el" "(defun one ()\n  \"Doc.\"\n  (when t 1))\n")
    (agent-diff-test--write "d.el" "(defun gone ()\n  (when t 2))\n")
    (agent-diff-test--git "add" "-A")
    (agent-diff-test--git "commit" "-q" "-m" "elisp")
    (let* ((agent-diff-fswatch-program nil)
           (agent-diff-log-directory (make-temp-file "agent-diff-log" t))
           (buffer (agent-diff-buffer dir))
           (face (lambda (text word)
                   (goto-char (point-min))
                   (search-forward text)
                   (search-backward word)
                   (seq-some (lambda (o) (and (eq (overlay-get o 'diff-mode) 'syntax)
                                              (overlay-get o 'face)))
                             (overlays-at (point)))))
           (light (lambda ()
                    (goto-char (point-min))
                    (agent-diff--font-lock-syntax (point-max)))))
      (unwind-protect
          (with-current-buffer buffer
            (agent-diff-test--replace-line "c.el" "  (when t 1))" "  (unless t 1))")
            (delete-file "d.el")
            (agent-diff-test--settle buffer)
            (funcall light)
            ;; Added from the file, removed and deleted from the hunk.
            (should (eq (funcall face "+  (unless t 1))" "unless") 'font-lock-keyword-face))
            (should (eq (funcall face "-  (when t 1))" "when") 'font-lock-keyword-face))
            (should (eq (funcall face "-(defun gone ()" "gone") 'font-lock-function-name-face))
            ;; From the middle of a hunk too, and not twice.
            (let ((n (length (overlays-in (point-min) (point-max)))))
              (goto-char (point-min))
              (search-forward "+  (unless")
              (agent-diff--font-lock-syntax (point-max))
              (should (= n (length (overlays-in (point-min) (point-max))))))
            ;; A hunk that changes is done again.
            (agent-diff-test--replace-line "c.el" "  (unless t 1))" "  (while nil 1))")
            (agent-diff-test--settle buffer)
            (funcall light)
            (should (eq (funcall face "+  (while nil 1))" "while") 'font-lock-keyword-face))
            ;; Folded hunks have no text to colour, and stop nothing.
            (agent-diff-show-level 2)
            (funcall light)
            (agent-diff-show-level 3)
            (funcall light)
            (should (funcall face "-(defun gone ()" "gone"))
            ;; The toggle takes every colour away.
            (agent-diff-toggle-syntax)
            (funcall light)
            (should-not (funcall face "+  (while nil 1))" "while")))
        (delete-directory agent-diff-log-directory t)))))

(ert-deftest agent-diff-test-sections ()
  (agent-diff-test--with-repo
    (let* ((agent-diff-fswatch-program nil)
           (agent-diff-log-directory (make-temp-file "agent-diff-log" t))
           (buffer (agent-diff-buffer dir)))
      (unwind-protect
          (with-current-buffer buffer
            (agent-diff-test--replace-line "a.txt" "a3" "a3 one")
            (agent-diff-test--replace-line "a.txt" "a30" "a30 two")
            (agent-diff-test--replace-line "b.txt" "b3" "b3 one")
            (agent-diff-test--settle buffer)
            ;; Headings: a band, the git header lines hidden.
            (should (string-prefix-p "▼ a.txt  +2 −2" (agent-diff-test--heading buffer "a.txt")))
            ;; git's header lines are not in the buffer at all.
            (should-not (string-search "--- a/a.txt" (buffer-string)))
            (should-not (string-search "diff --git" (buffer-string)))
            ;; TAB in a hunk folds it alone: its @@ line stays.
            (agent-diff-test--at buffer "+a30 two")
            (agent-diff-toggle)
            (should (looking-at "@@"))
            (should-not (string-search "a30 two" (buffer-string)))
            (should (string-search "a3 one" (buffer-string)))
            (should (seq-find (lambda (ov) (equal (overlay-get ov 'before-string) "▶ "))
                              (overlays-in (point) (point))))
            ;; Staging works on a folded hunk.
            (agent-diff-stage)
            (agent-diff-test--settle buffer)
            (should (string-search "+a30 two" (agent-diff-test--git "diff" "--cached")))
            (agent-diff-unstage)
            (agent-diff-test--settle buffer)
            ;; It stays folded while other things change...
            (agent-diff-test--replace-line "b.txt" "b30" "b30 two")
            (agent-diff-test--settle buffer)
            (should-not (string-search "a30 two" (buffer-string)))
            ;; ...and shows again once it changes itself.
            (agent-diff-test--replace-line "a.txt" "a30 two" "a30 changed")
            (agent-diff-test--settle buffer)
            (should (string-search "a30 changed" (buffer-string)))
            ;; TAB on a heading folds the file.
            (agent-diff--goto-heading "b.txt")
            (agent-diff-toggle)
            (should-not (string-search "b3 one" (buffer-string)))
            (should (string-search "▶ b.txt  +2 −2   4 lines folded · TAB" (agent-diff-test--heading buffer "b.txt")))
            (should (string-search "· 1 folded" (substring-no-properties (agent-diff--header))))
            (agent-diff-toggle)
            (should (string-search "b3 one" (buffer-string)))
            ;; S-TAB cycles the levels: files, hunks, everything.
            (agent-diff-show-level 3)
            (agent-diff-cycle-levels)
            (should (= (agent-diff--level) 1))
            (should-not (string-search "@@" (buffer-string)))
            (agent-diff-cycle-levels)
            (should (= (agent-diff--level) 2))
            (should (string-search "@@" (buffer-string)))
            (should-not (string-search "a3 one" (buffer-string)))
            (agent-diff-cycle-levels)
            (should (= (agent-diff--level) 3))
            (should (string-search "a3 one" (buffer-string)))
            ;; Navigation: files and hunks, from their own headings.
            (should (equal (mapcar #'car (agent-diff--headings)) '("a.txt" "b.txt")))
            (goto-char (point-min))
            (agent-diff-next-file)
            (should (looking-at "▼ a.txt"))
            (agent-diff-next-file)
            (should (looking-at "▼ b.txt"))
            (agent-diff-previous-file)
            (should (looking-at "▼ a.txt"))
            (agent-diff-next-hunk)
            (should (looking-at "@@ -1,"))
            (agent-diff-next-hunk)
            (should (looking-at "@@ -2[0-9],"))
            ;; On the last line, fold the last file: point is on its
            ;; heading and moves up freely (nothing is invisible).
            (goto-char (point-max))
            (forward-line -1)
            (agent-diff-toggle-file)
            (should (looking-at "▶ b.txt"))
            (should-not (seq-find (lambda (ov) (overlay-get ov 'invisible))
                                  (overlays-in (point-min) (point-max))))
            (let ((before (point)))
              (forward-line -1)
              (should (< (point) before)))
            (agent-diff--goto-heading "b.txt")
            (agent-diff-toggle-file)
            ;; RET: the source line, counting from the hunk's start.
            (goto-char (point-min))
            (search-forward "+a30 changed")
            (save-window-excursion
              (agent-diff-goto-source)
              (should (equal (buffer-substring-no-properties (line-beginning-position) (line-end-position))
                             "a30 changed"))))
        (kill-buffer buffer)
        (delete-directory agent-diff-log-directory t)))))

(provide 'agent-diff-test)

;;; agent-diff-test.el ends here

(ert-deftest agent-diff-test-large-change-outright ()
  "A large change is replaced outright, quickly, and point keeps its file."
  (agent-diff-test--with-repo
    (agent-diff-test--write "a.txt" "a\n")
    (agent-diff-test--write "b.txt" "b1\nb2\nb3\n")
    (agent-diff-test--git "add" "-A")
    (agent-diff-test--git "commit" "-qm" "base")
    (agent-diff-test--write "a.txt" "a changed\n")
    (agent-diff-test--write "b.txt" "b1\nb2 changed\nb3\n")
    (let ((buffer (agent-diff-buffer dir)))
      (agent-diff-test--settle buffer)
      (with-current-buffer buffer
        (agent-diff--goto-heading "b.txt")
        (forward-line 2)
        (let ((line (buffer-substring-no-properties (point) (line-end-position))))
          ;; Far more than the gentle limit, ahead of b.txt.
          (agent-diff-test--write "a.txt" (mapconcat (lambda (i) (format "line %d of a big change, long enough to add up quickly\n" i))
                                                     (number-sequence 1 300) ""))
          (agent-diff-test--settle buffer)
          (should (> (buffer-size) (* 4 agent-diff--gentle-max)))
          (should-not (agent-diff--folded-p (agent-diff--file-named "a.txt")))
          (should (equal (car (agent-diff--heading-at (point))) "b.txt"))
          (should (equal (buffer-substring-no-properties (point) (line-end-position)) line))
          ;; And quickly, either way.
          (let ((t0 (float-time)))
            (agent-diff--replace "small\n")
            (agent-diff--replace (agent-diff--text agent-diff--files))
            (should (< (- (float-time) t0) 0.2))))))))

(ert-deftest agent-diff-test-repository-order-drops-unchanged ()
  ;; The repository it began in stays, changed or not; others only changed.
  (let ((a (list :root "/a/" :session-at 1 :turn '(0 0 0) :session '(0 0 0)))
        (b (list :root "/b/" :session-at 2 :turn nil :session '(0 0 1)))
        (c (list :root "/c/" :session-at 3 :turn '(2 0 1) :session '(2 0 1))))
    (should (equal (agent-diff--repository-order (list c b a)) (list a c)))
    (should (null (agent-diff--repository-order nil)))))

(ert-deftest agent-diff-test-buffer-name-twins ()
  ;; Two repositories of one name: both diffs say which.
  (let ((one (generate-new-buffer "*diff: tmuxel*")))
    (unwind-protect
        (progn
          (with-current-buffer one
            (agent-diff-mode)
            (setq agent-diff--root "/x/source_code/tmuxel/"))
          (should (equal (agent-diff-buffer-name "/x/source_code/tmuxel/") "*diff: tmuxel*"))
          (should (equal (agent-diff-buffer-name "/x/sources/tmuxel/") "*diff: sources/tmuxel*"))
          (should (equal (buffer-name one) "*diff: source_code/tmuxel*")))
      (kill-buffer one))))
