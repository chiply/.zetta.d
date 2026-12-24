;;; agent-diff.el --- A live diff of a repository while agents write code -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Charlie Holland

;; Author: Charlie Holland
;; Package-Requires: ((emacs "29.1"))

;;; Commentary:

;; The manual is README.md, beside this file.

;; `agent-diff' shows a repository's changes against HEAD in a buffer
;; that keeps itself current while coding agents (or you) edit files:
;; every change in the working tree, untracked files included.
;;
;; Each refresh snapshots the working tree into a git tree through a
;; temporary index (`git add -A' with GIT_INDEX_FILE pointing at a copy
;; of the real index, then `git write-tree'), so your index is never
;; touched and new files show up, then diffs HEAD against that tree.
;; Both run asynchronously; a refresh asked for while one runs is done
;; once it ends.
;;
;; The buffer is updated in place with `replace-region-contents', which
;; changes only the text that differs: point, the window's start and
;; anything else anchored in unchanged text stay where they are, so the
;; view moves only when the text you are looking at changes.
;;
;; It refreshes on its own, `agent-diff-delay' after a change:
;;
;; - `fswatch' watches the repository (git's objects and ignored paths
;;   left out; HEAD, the index and refs kept, so a commit or staging
;;   refreshes it too);
;; - coding agents' hooks append each file they edit to a log in
;;   `agent-diff-log-directory', one file per repository, which Emacs
;;   watches (see ~/.claude/agent-diff-hook.sh).
;;
;; A buffer that is not on screen only notes that it is stale, and
;; refreshes as soon as it is shown again.
;;
;; Four baselines, \<agent-diff-mode-map>\[agent-diff-cycle-baseline] cycles them; the header line counts
;; lines added and removed against all four, the shown one in brackets:
;;
;; - HEAD, the default: every change not yet committed;
;; - turn: since you last sent the active agent a prompt;
;; - session: since the active agent's session began;
;; - main: since this branch left the main one, commits included, as a
;;   pull request would show it (`agent-diff-main-branch').  It is as
;;   fresh as your last fetch: once a merge request is merged, \[agent-diff-fetch-main]
;;   fetches the main branch, and nothing else, and diffs again.
;;
;; The turn and session baselines are snapshots of the working tree the
;; hook takes then (agent-diff-hook.sh, logged with the edits).  The
;; active agent is the last one to edit the repository, unless you pick
;; one with \[agent-diff-pick-agent].  Each file's heading names the agents that
;; edited it since the baseline; \[agent-diff-only-agent] shows only the active agent's
;; files.  The three latest edits are listed at the top.
;;
;; Acting on what you see, at point: \[agent-diff-stage] stages the hunk and \[agent-diff-stage-file]
;; the file, \[agent-diff-unstage] and \[agent-diff-unstage-file] unstage them, \[agent-diff-revert] reverts the hunk in the
;; working tree (after asking) and \[agent-diff-commit] commits what is staged.  A file
;; heading says when the file is staged, or partly.  Against the turn
;; or the session, reverting undoes the agent's change; staging works
;; when the hunk's lines still match the index.
;;
;; Reviewing: a hunk that is new or changed since the last refresh is
;; highlighted, and the highlight fades (`agent-diff-fade-seconds').
;; \[agent-diff-follow-mode] turns following on: each refresh then shows the newest change.
;; \[agent-diff-toggle-reviewed] marks the hunk at point reviewed, \[agent-diff-toggle-reviewed-file] the whole file; a reviewed
;; hunk is dimmed until it changes again, and the header counts them.
;; The latest edits at the top include changes no agent logged, such
;; as a shell command's or your own.
;;
;; `agent-diff-track-mode' follows every repository's edit log in the
;; background, diff buffer or not, and counts what each agent changed
;; this turn and this session, in the files it edited:
;; `agent-diff-pane-totals' and `agent-diff-agent-totals' give them, and
;; `agent-diff-totals-changed-hook' runs when they change.
;;
;; An agent can change more than one repository: each has its own diff
;; buffer, and its edit log its own baselines (the hook snapshots a
;; repository before the agent's first change there in a turn).
;; `agent-diff-pane-repositories' gives an agent's repositories, the one
;; its session began in first; the header line names them when there is
;; more than one, and \[agent-diff-other-repository] shows the next.
;;
;; Files with more than `agent-diff-collapse-lines' changed lines, or
;; whose name matches `agent-diff-collapse-regexps', are folded to their
;; heading; TAB on the heading unfolds them.  The header line counts the
;; lines added and removed and the files changed.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'diff-mode)
(require 'filenotify)
(require 'color)
(require 'face-remap)

(defgroup agent-diff nil
  "A live diff of a repository while agents write code."
  :group 'tools
  :prefix "agent-diff-")

(defcustom agent-diff-collapse-lines 400
  "Fold a file whose diff has more changed lines than this."
  :type 'natnum)

(defcustom agent-diff-collapse-regexps
  '("\\(?:\\`\\|/\\)[^/]*\\.lock\\'" "\\(?:\\`\\|/\\)package-lock\\.json\\'"
    "\\(?:\\`\\|/\\)pnpm-lock\\.yaml\\'" "\\(?:\\`\\|/\\)go\\.sum\\'"
    "\\.min\\.\\(?:js\\|css\\)\\'" "\\.map\\'")
  "Fold a file whose name matches one of these regexps."
  :type '(repeat regexp))

(defcustom agent-diff-git-program "git"
  "The git executable."
  :type 'string)

(defcustom agent-diff-fswatch-program "fswatch"
  "The fswatch executable, or nil not to watch the working tree.
Without it the buffer still follows agents' edits through their log."
  :type '(choice string (const :tag "Do not watch" nil)))

(defcustom agent-diff-fade-seconds 4.0
  "How long the highlight of a new or changed hunk takes to fade.
Zero or nil turns the highlight off."
  :type '(choice (const :tag "No highlight" nil) number)
  :group 'agent-diff)

(defcustom agent-diff-syntax t
  "Non-nil highlights the code in hunks in its own language.
\\<agent-diff-mode-map>\\[agent-diff-toggle-syntax] turns it on or off in one buffer."
  :type 'boolean)

(defcustom agent-diff-syntax-max 50000
  "Do not highlight the syntax of a hunk with more characters than this.
A whole new file is one hunk, highlighted all at once."
  :type 'natnum)

(defcustom agent-diff-tint 1.0
  "How strong the backgrounds of added and removed lines are.
They keep the theme's own hues for these, at a faint and even strength
that syntax colours read well on; 2.0 is twice as strong.  Nil leaves
the theme's diff faces as they are."
  :type '(choice number (const :tag "The theme's own faces" nil)))

(defcustom agent-diff-main-branch nil
  "The branch the `main' baseline compares with, such as \"origin/develop\".
Nil, or a branch a repository does not have, means the one its remote
calls its default, else origin/main, origin/master, main or master."
  :type '(choice (const :tag "Find it" nil) string)
  :safe #'stringp)

(defcustom agent-diff-header-format '(:eval (agent-diff--header))
  "The `header-line-format' of a diff buffer.
One of your own can draw `agent-diff-header-baselines' and
`agent-diff-header-notes'."
  :type 'sexp
  :risky t)

(defcustom agent-diff-delay 0.15
  "Seconds to wait after a change before diffing, to take a burst at once."
  :type 'number)

(defcustom agent-diff-log-directory
  (expand-file-name "agent-diff" (or (getenv "XDG_STATE_HOME") "~/.local/state"))
  "Where agents' hooks log the files they edit, one file per repository.
A repository's log is named after its root with each / as !, plus
\".jsonl\"; each line is a JSON object with at least \"path\"."
  :type 'directory)

(defcustom agent-diff-watch-excludes-max 200
  "Pass at most this many ignored paths to fswatch to leave out."
  :type 'natnum)

(defface agent-diff-added '((t :inherit diff-added :background unspecified))
  "Face of the added-lines count."
  :group 'agent-diff)

(defface agent-diff-removed '((t :inherit diff-removed :background unspecified))
  "Face of the removed-lines count."
  :group 'agent-diff)

(defface agent-diff-agent '((t :inherit font-lock-keyword-face))
  "Face of agent names."
  :group 'agent-diff)

(defface agent-diff-recent '((t :inherit shadow))
  "Face of the latest edits at the top of the buffer."
  :group 'agent-diff)

(defface agent-diff-file-heading '((t :inherit (bold diff-file-header) :extend t))
  "Face of a file's heading: a band across the window."
  :group 'agent-diff)

(defface agent-diff-tag '((t :inherit shadow :weight normal))
  "Face of the notes in a file's heading: new file, renamed, staged."
  :group 'agent-diff)

(defface agent-diff-staged '((t :inherit font-lock-constant-face))
  "Face of the note that a file is staged."
  :group 'agent-diff)

(defface agent-diff-fresh '((t :inherit highlight))
  "Face a new or changed hunk is highlighted with; only its background
is used, and it fades into the default background."
  :group 'agent-diff)

(defface agent-diff-reviewed '((t :inherit shadow))
  "Face of a hunk you marked reviewed."
  :group 'agent-diff)

(defface agent-diff-note '((t :inherit bold))
  "Face of what `agent-diff-file-notes-functions' say about a file.
Bold, not a colour: an error count is worth seeing, not alarming."
  :group 'agent-diff)

(defface agent-diff-folded '((t :inherit bold :inverse-video t))
  "Face of the note on a folded file's heading.
It stands out: a folded file hides changes the totals count."
  :group 'agent-diff)

(defvar agent-diff-file-notes-functions nil
  "Functions that say something about a file in its heading.
Each is called with the file's absolute name and returns a string, or
nil to say nothing; the strings follow the file's tags.  An error
count from the file's language server, say.  When what they would say
changes, call `agent-diff-redraw'.")

;;;; State

(defvar-local agent-diff--root nil
  "The repository this buffer shows, a directory name.")

(defvar-local agent-diff--process nil
  "The refresh running now, or nil.")

(defvar-local agent-diff--again nil
  "Non-nil when another refresh was asked for while one ran.")

(defvar-local agent-diff--files nil
  "The files of the last diff, a list of plists.
Each has :path, :added, :removed and :text (its part of the diff).")

(defvar-local agent-diff--expanded nil
  "Paths of big or generated files you unfolded.")

(defvar-local agent-diff--collapsed nil
  "Paths of files you folded.")

(defvar-local agent-diff--hidden nil
  "The hunks you folded: a hash table of their keys.
A hunk that changes has a new key, so it shows again.")

(defvar-local agent-diff--updated nil
  "When the buffer last changed, as a float time.")

(defvar-local agent-diff--error nil
  "The last refresh's error message, or nil.")

(defvar-local agent-diff--watcher nil
  "The fswatch process watching the repository, or nil.")

(defvar-local agent-diff--timer nil
  "The timer of a refresh waiting for `agent-diff-delay' to pass.")

(defvar-local agent-diff--stale nil
  "Non-nil when something changed while the buffer was not on screen.")

(defvar-local agent-diff--key nil
  "The name of the repository's edit log, without its extension.")

(defvar-local agent-diff--all nil
  "Every file of the last diff; `agent-diff--files' is what is shown.")

(defvar-local agent-diff--baseline 'head
  "The baseline shown, one of `agent-diff-baselines'.")

(defconst agent-diff-baselines '(head turn session main)
  "What a diff can be against, in the order they are cycled.")

(defvar-local agent-diff--main nil
  "The main branch found, such as \"origin/main\".
`none' when there is none, nil before the first refresh.")

(defvar-local agent-diff--main-time nil
  "When the commit this branch left the main one at was made, in epoch seconds.")

(defvar-local agent-diff--stats nil
  "Totals against each baseline: an alist of (BASELINE ADDED REMOVED FILES).
A baseline whose snapshot is missing maps to nil.")

(defvar-local agent-diff--seen nil
  "The hunks of the last render: a hash table of their keys, or nil.
Nil means the next render is a first one, and nothing in it is new.")

(defvar-local agent-diff--seen-lines nil
  "The changed lines of the last render: path to a hash table of line to
how many times it occurs.  What a refresh adds to these is what flashes.")

(defvar-local agent-diff--reviewed nil
  "The hunks you marked reviewed: a hash table of their keys.")

(defvar-local agent-diff--follow nil
  "Non-nil to show the newest change after each refresh.")

(defvar-local agent-diff--index nil
  "What is staged: a hash table of path to `staged' or `partly'.")

(defvar-local agent-diff--head-time nil
  "When HEAD was committed, in epoch seconds.")

(defvar-local agent-diff--agents nil
  "Agents seen in the edit log: a hash table of session id to plist.
The plist has :session, :name, :pane, :session-tree, :session-at,
:turn-tree, :turn-at and :edits, a hash table of path to the time of
its last edit.")

(defvar-local agent-diff--log-offset 0
  "How many bytes of the edit log have been read.")

(defvar-local agent-diff--log-inode nil
  "The inode of the edit log when it was read: a trim makes a new file.")

(defvar-local agent-diff--last-editor nil
  "The session id of the agent that edited the repository last.")

(defvar-local agent-diff--pinned nil
  "The session id of the agent you picked, or nil to follow the last editor.")

(defvar-local agent-diff--only nil
  "Non-nil to show only the active agent's files.")

(defvar-local agent-diff--recent nil
  "The latest edits, newest first: plists from the log.")

(defconst agent-diff-recent-count 3
  "How many of the latest edits are listed at the top.")

(defvar agent-diff-track-mode)

(defvar agent-diff--log-watch nil
  "What watches `agent-diff-log-directory', or nil.
An fswatch process when there is one: on macOS `file-notify' (kqueue)
does not see a line appended to a file that is already there.
Otherwise a `file-notify' descriptor.")

;;;; git

(defconst agent-diff--empty-tree "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
  "The id of git's empty tree: the base of a repository with no commit.")

(defun agent-diff-root (&optional dir)
  "Return the root of the git repository holding DIR, or nil."
  (let ((default-directory (or dir default-directory)))
    (when-let* ((top (ignore-errors
                       (car (process-lines agent-diff-git-program
                                           "rev-parse" "--show-toplevel")))))
      (file-name-as-directory top))))

(defun agent-diff--snapshot-script ()
  "Return the start of a script that snapshots the working tree.
It leaves the snapshot's tree in $tree and HEAD's in $head."
  (concat
   "set -e\n"
   "tmp=$(mktemp -d \"${TMPDIR:-/tmp}/agent-diff.XXXXXX\")\n"
   "trap 'rm -rf \"$tmp\"' EXIT\n"
   "gd=$(\"$GIT\" rev-parse --absolute-git-dir)\n"
   ;; A copy of the real index keeps the stat cache: only changed files
   ;; are hashed again.
   "[ -f \"$gd/index\" ] && cp \"$gd/index\" \"$tmp/index\"\n"
   "export GIT_INDEX_FILE=\"$tmp/index\"\n"
   "\"$GIT\" add -A >/dev/null 2>&1 || true\n"
   "tree=$(\"$GIT\" write-tree)\n"
   "head=$(\"$GIT\" rev-parse -q --verify HEAD^{tree} || echo " agent-diff--empty-tree ")\n"
   "unset GIT_INDEX_FILE\n"))

(defun agent-diff--script ()
  "Return the shell script that prints the diff of HEAD and the working tree.
It runs at the repository root with the git executable in $GIT."
  (concat
   (agent-diff--snapshot-script)
   "echo \"agent-diff-head-time $(\"$GIT\" log -1 --format=%ct 2>/dev/null || echo 0)\"\n"
   ;; The main branch, and the commit where this one left it: what a
   ;; pull request would show, not what main gained since.
   "main=; mainref=\n"
   "for m in $AGENT_DIFF_MAIN"
   " \"$(\"$GIT\" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || true)\""
   " origin/main origin/master main master; do\n"
   "  [ -n \"$m\" ] || continue\n"
   "  mainref=$(\"$GIT\" merge-base HEAD \"$m\" 2>/dev/null) && main=$m && break || true\n"
   "done\n"
   "if [ -n \"$main\" ]; then\n"
   "  echo \"agent-diff-main $(\"$GIT\" log -1 --format=%ct \"$mainref\") $main\"\n"
   "else mainref=; echo \"agent-diff-main none\"; fi\n"
   ;; The real index against HEAD, and the working tree against it.
   "\"$GIT\" -c core.quotepath=off diff --cached --name-only 2>/dev/null | sed 's/^/agent-diff-staged /'\n"
   "\"$GIT\" -c core.quotepath=off diff --name-only 2>/dev/null | sed 's/^/agent-diff-unstaged /'\n"
   ;; AGENT_DIFF_STATS is NAME=TREE ...: count each, cheaply, by numstat.
   "for s in $AGENT_DIFF_STATS; do\n"
   "  name=${s%%=*}; ref=${s#*=}; [ \"$ref\" = HEAD ] && ref=$head\n"
   "  [ \"$ref\" = MAIN ] && ref=${mainref:-none}\n"
   "  if \"$GIT\" cat-file -e \"$ref^{tree}\" 2>/dev/null; then\n"
   "    \"$GIT\" diff --numstat -M \"$ref\" \"$tree\" | awk -v n=\"$name\""
   " '{a+=$1; r+=$2; f++} END {print \"agent-diff-stat\", n, a+0, r+0, f+0}'\n"
   "  else echo \"agent-diff-stat $name ?\"; fi\n"
   "done\n"
   "base=${AGENT_DIFF_BASE:-HEAD}; [ \"$base\" = HEAD ] && base=$head\n"
   "if [ \"$base\" = MAIN ]; then\n"
   "  base=$mainref; [ -n \"$base\" ] || { echo \"no main branch found\" >&2; exit 3; }\n"
   "fi\n"
   "\"$GIT\" cat-file -e \"$base^{tree}\" 2>/dev/null ||"
   " { echo \"snapshot $base is gone (git gc?)\" >&2; exit 3; }\n"
   ;; Not exec: that would skip the EXIT trap and leak $tmp.
   "\"$GIT\" -c core.quotepath=off -c diff.noprefix=false diff --no-color --no-ext-diff"
   " -M --src-prefix=a/ --dst-prefix=b/ \"$base\" \"$tree\"\n"))

(defun agent-diff--parse-preamble (output)
  "Read the totals and HEAD's time from the lines OUTPUT starts with.
Set `agent-diff--stats', `agent-diff--index', `agent-diff--head-time',
`agent-diff--main' and `agent-diff--main-time'."
  (let ((index (make-hash-table :test #'equal)) stats unstaged head-time main main-time)
    (with-temp-buffer
      (insert output)
      (goto-char (point-min))
      (while (looking-at "agent-diff-\\(stat\\|head-time\\|main\\|staged\\|unstaged\\) \\(.*\\)$")
        (let* ((kind (match-string 1)) (rest (match-string 2))
               (fields (split-string rest " ")))
          (pcase kind
            ("head-time" (setq head-time (string-to-number (car fields))))
            ("main" (setq main (or (cadr fields) 'none)
                          main-time (and (cadr fields) (string-to-number (car fields)))))
            ("staged" (puthash rest 'staged index))
            ("unstaged" (push rest unstaged))
            (_ (push (cons (intern (car fields))
                           (and (not (equal (cadr fields) "?"))
                                (mapcar #'string-to-number (cdr fields))))
                     stats))))
        (forward-line 1)))
    (dolist (path unstaged)
      (when (gethash path index) (puthash path 'partly index)))
    ;; Here, not above: they belong to this buffer, not the temporary one.
    (setq agent-diff--head-time head-time
          agent-diff--main main
          agent-diff--main-time main-time
          agent-diff--index index
          agent-diff--stats stats)))

;;;; Parsing

(defun agent-diff--count (text)
  "Return (ADDED . REMOVED), the changed lines in the diff TEXT of one file."
  (let ((added 0) (removed 0))
    (with-temp-buffer
      (insert text)
      (goto-char (point-min))
      ;; Past the file's header, at the first hunk.
      (when (re-search-forward "^@@" nil t)
        (beginning-of-line)
        (while (not (eobp))
          (pcase (char-after)
            (?+ (cl-incf added))
            (?- (cl-incf removed)))
          (forward-line 1))))
    (cons added removed)))

(defun agent-diff--path (header)
  "Return the path of the file whose diff begins with HEADER."
  (cond
   ((string-match "^\\+\\+\\+ b/\\(.*\\)$" header) (match-string 1 header))
   ((string-match "^--- a/\\(.*\\)$" header) (match-string 1 header))
   ((string-match "^rename to \\(.*\\)$" header) (match-string 1 header))
   ((string-match "\\`diff --git a/.* b/\\(.*\\)$" header) (match-string 1 header))
   (t "?")))

(defun agent-diff-parse (output)
  "Split the diff OUTPUT into a list of file plists.
Each has :path, :added, :removed and :text."
  (let (files)
    (with-temp-buffer
      (insert output)
      (goto-char (point-min))
      (let ((starts nil))
        (while (re-search-forward "^diff --git " nil t)
          (push (match-beginning 0) starts))
        (setq starts (nreverse starts))
        (while starts
          (let* ((beg (car starts))
                 (end (or (cadr starts) (point-max)))
                 (text (buffer-substring-no-properties beg end))
                 (counts (agent-diff--count text)))
            (unless (string-suffix-p "\n" text) (setq text (concat text "\n")))
            (push (list :path (agent-diff--path text) :added (car counts)
                        :removed (cdr counts) :text text)
                  files))
          (setq starts (cdr starts)))))
    (nreverse files)))

;;;; Rendering

(defun agent-diff--fold-reason (file)
  "Return why FILE folds: a short phrase, or nil when it does not."
  (let ((path (plist-get file :path))
        (lines (+ (plist-get file :added) (plist-get file :removed))))
    (cond ((seq-some (lambda (re) (string-match-p re path)) agent-diff-collapse-regexps)
           "a generated file")
          ((> lines agent-diff-collapse-lines)
           (format "over %d" agent-diff-collapse-lines)))))

(defun agent-diff--folded-p (file)
  "Return non-nil when FILE is shown folded: you folded it, or it is big
or generated and you have not unfolded it.  Both are remembered by
path, across refreshes."
  (let ((path (plist-get file :path)))
    (or (and (member path agent-diff--collapsed) t)
        (and (not (member path agent-diff--expanded))
             (agent-diff--fold-reason file)
             t))))

(defun agent-diff--hunk-hidden-p (key)
  "Return non-nil when the hunk whose key is KEY is folded."
  (and agent-diff--hidden (gethash key agent-diff--hidden)))

(defun agent-diff--file-text (file)
  "Return the text of FILE's hunks, below its heading.
Nothing when it is folded; a folded hunk is its @@ line alone.  git's
header lines (index, ---, +++) are not shown: the heading says what
they do, and staging builds its patches from the diff itself."
  (let ((parts (agent-diff--hunks (plist-get file :text))))
    (if (agent-diff--folded-p file)
        ""
      (concat (mapconcat (lambda (pair)
                           (let ((hunk (car pair)))
                             (if (agent-diff--hunk-hidden-p (cdr pair))
                                 (substring hunk 0 (1+ (or (string-search "\n" hunk)
                                                           (1- (length hunk)))))
                               hunk)))
                         (cl-mapcar #'cons (cdr parts) (agent-diff--file-keys file))
                         "")))))

(defun agent-diff--lock-faces (string)
  "Copy STRING's `face' properties to `font-lock-face'; return STRING.
diff-mode's font lock would clear plain faces in the buffer."
  (let ((i 0) (n (length string)))
    (while (< i n)
      (let ((next (next-single-property-change i 'face string n)))
        (when-let* ((face (get-text-property i 'face string)))
          (put-text-property i next 'font-lock-face face string))
        (setq i next)))
    string))

(defun agent-diff--baseline-name ()
  "Return the name of the baseline shown."
  (agent-diff--baseline-label agent-diff--baseline))

(defun agent-diff--recent-text ()
  "Return the block of the latest edits, or \"\" when there are none.
Always `agent-diff-recent-count' lines, and clock times rather than
ages: it changes only when an edit comes in."
  (if (null agent-diff--recent)
      ""
    (concat
     (mapconcat
      (lambda (i)
        (let ((e (nth i agent-diff--recent)))
          (propertize
           (if (null e) "  ·\n"
             (format "  %s  %-6s %s  %s\n"
                     (format-time-string "%H:%M:%S" (plist-get e :at))
                     (or (plist-get e :tool) "")
                     (plist-get e :path)
                     (if (plist-get e :session)
                         (agent-diff--agent-label (plist-get e :session))
                       "")))
           'font-lock-face 'agent-diff-recent)))
      (number-sequence 0 (1- agent-diff-recent-count)) "")
     "\n")))

(defun agent-diff--headings ()
  "Return the files in the buffer, in order: a list of (PATH BEG END).
BEG is where the heading starts, END where the next one does."
  (let (starts (pos (point-min)))
    (while (setq pos (text-property-not-all pos (point-max) 'agent-diff-file nil))
      (push (cons (get-text-property pos 'agent-diff-file) pos) starts)
      (setq pos (or (next-single-property-change pos 'agent-diff-file) (point-max))))
    (let ((end (point-max)) out)
      (dolist (start starts)            ; last first
        (push (list (car start) (cdr start) end) out)
        (setq end (cdr start)))
      out)))

(defun agent-diff--heading-at (pos)
  "Return (PATH BEG END) of the file whose section holds POS, or nil."
  (seq-find (lambda (h) (and (>= pos (nth 1 h)) (< pos (nth 2 h)))) (agent-diff--headings)))

(defun agent-diff--text (files)
  "Return the buffer text for FILES."
  (concat
   (agent-diff--recent-text)
   (cond (files (let ((first t))
                  (mapconcat (lambda (file)
                               (prog1 (concat (if first "" "\n")
                                              (agent-diff--heading file)
                                              (agent-diff--file-text file))
                                 (setq first nil)))
                             files "")))
         (agent-diff--only
          (format "No changes by %s against %s.\n"
                  (agent-diff--agent-label (agent-diff--active)) (agent-diff--baseline-name)))
         (t (format "No changes against %s.\n" (agent-diff--baseline-name))))))

(defvar-local agent-diff--synced nil
  "The text whose properties the buffer was last given.")

(defconst agent-diff--own-properties '(agent-diff-file font-lock-face)
  "The text properties the buffer's text carries from `agent-diff--text'.")

(defun agent-diff--sync-properties (text)
  "Give the buffer TEXT's own properties; the characters are TEXT's already.
`replace-buffer-contents' keeps every character it can, old properties
and all, so a heading's properties end up scattered over what replaced
it.  This puts them back where they belong, changing no character."
  (with-silent-modifications
    (remove-list-of-text-properties (point-min) (point-max) agent-diff--own-properties)
    (let ((i 0) (n (length text)))
      (while (< i n)
        (let ((next (next-property-change i text n)))
          (dolist (prop agent-diff--own-properties)
            (when-let* ((value (get-text-property i prop text)))
              (put-text-property (+ (point-min) i) (+ (point-min) next) prop value)))
          (setq i next))))))

(defconst agent-diff--gentle-max 4000
  "Most characters of changed text `replace-buffer-contents' is given.
It keeps point and the view with the text around them, and is quick
for an agent's edits: 2-3 ms in a 130 KB diff.  On a large change, such
as a new baseline, it took 1.7 s whatever its time limit, with Emacs
frozen; past this a change is replaced outright, which takes no time.")

(defun agent-diff--replace (text)
  "Make the buffer's text TEXT, changing only what differs.
Point, the windows' starts and points, and marks stay with the text
they were in when that text is unchanged.  A large change is replaced
outright: then point and the windows keep to the file they were in."
  (let ((inhibit-read-only t)
        (src (generate-new-buffer " *agent-diff-new*" t)))
    (unwind-protect
        (progn
          (with-current-buffer src (insert text))
          ;; The common head and tail cost nothing to skip; the diff
          ;; algorithm only sees what lies between them.
          (let* ((old-len (buffer-size))
                 (new-len (length text))
                 (head (let ((cmp (let ((case-fold-search nil)) ; a case-only edit is an edit
                                    (compare-buffer-substrings
                                     nil (point-min) (point-max) src 1 (1+ new-len)))))
                         (if (zerop cmp) (1+ old-len) (1- (abs cmp)))))
                 (tail 0))
            (when (or (/= old-len new-len) (<= head old-len))
              (while (and (< tail (- old-len head)) (< tail (- new-len head))
                          (eq (char-before (- (point-max) tail))
                              (aref text (- new-len tail 1))))
                (cl-incf tail))
              (if (> (max (- old-len head tail) (- new-len head tail))
                     agent-diff--gentle-max)
                  (agent-diff--replace-outright text head tail)
              ;; Narrowing would pull point into the region: it is kept by
              ;; a marker instead, which the replacement moves correctly.
              (save-excursion
                (save-restriction
                  (narrow-to-region (+ (point-min) head) (- (point-max) tail))
                  (with-current-buffer src
                    (narrow-to-region (1+ head) (- (point-max) tail)))
                  ;; 0.2 s at most: beyond that it replaces the region as
                  ;; a whole, which is still right, only less gentle.
                  (with-no-warnings ; obsolete in 31 for replace-region-contents,
                                        ; whose arguments differ between 29 and 31.
                    (replace-buffer-contents src 0.2 1000000))))))))
      (kill-buffer src))))

(defun agent-diff--replace-outright (text head tail)
  "Replace all but the first HEAD and last TAIL characters with TEXT's.
Point and each window's point and start go back to the file they were
in, as many lines into it as they were, or where that file now ends."
  (let* ((beg (+ (point-min) head))
         (place (lambda (pos)
                  (save-excursion
                    (goto-char pos)
                    (when-let* ((heading (agent-diff--heading-at (point))))
                      (cons (car heading) (count-lines (nth 1 heading) (line-beginning-position)))))))
         (restore (lambda (where)
                    (save-excursion
                      (if-let* ((heading (and where (assoc (car where) (agent-diff--headings)))))
                          (progn (goto-char (nth 1 heading))
                                 (forward-line (min (cdr where)
                                                    (max 0 (1- (count-lines (nth 1 heading) (nth 2 heading))))))
                                 (point))
                        (point-min)))))
         (windows (mapcar (lambda (w) (list w (funcall place (window-start w))
                                            (funcall place (window-point w))))
                          (get-buffer-window-list nil nil t)))
         (here (funcall place (point))))
    (delete-region beg (- (point-max) tail))
    (save-excursion
      (goto-char beg)
      (insert (substring text head (- (length text) tail))))
    (goto-char (funcall restore here))
    (pcase-dolist (`(,w ,start ,pt) windows)
      (set-window-start w (funcall restore start) t)
      (set-window-point w (funcall restore pt)))))

(defun agent-diff--file-tags (file)
  "Return what FILE's header says beyond its changes, as short phrases."
  (let ((text (car (agent-diff--hunks (plist-get file :text)))) tags)
    (when (string-match-p "^new file mode" text) (push "new file" tags))
    (when (string-match-p "^deleted file mode" text) (push "deleted" tags))
    (when (string-match "^rename from \\(.*\\)$" text)
      (push (concat "renamed from " (match-string 1 text)) tags))
    (when (string-match-p "^old mode" text) (push "mode changed" tags))
    (when (string-match-p "^Binary files" text) (push "binary" tags))
    (nreverse tags)))

(defun agent-diff--file-notes (path)
  "Return what `agent-diff-file-notes-functions' say about PATH.
A function that fails says nothing: a heading is no place for an error."
  (let ((file (expand-file-name path agent-diff--root))
        notes)
    (run-hook-wrapped 'agent-diff-file-notes-functions
                      (lambda (f)
                        (let ((note (ignore-errors (funcall f file))))
                          (when (and (stringp note) (not (string-empty-p note)))
                            (push note notes)))
                        nil))
    (nreverse notes)))

(defun agent-diff--heading (file)
  "Return FILE's heading line, newline included.
The line carries the property `agent-diff-file', its path: that is how
the buffer's files are found.  ▼ and ▶, not ▾ and ▸: these come from a
fallback font here and make the line taller."
  (let* ((path (plist-get file :path))
         (folded (agent-diff--folded-p file))
         (who (agent-diff--editors path))
         (staged (and agent-diff--index (gethash path agent-diff--index)))
         (tags (append (agent-diff--file-tags file)
                       (pcase staged ('staged '("staged")) ('partly '("partly staged")))))
         (lines (+ (plist-get file :added) (plist-get file :removed)))
         (notes (agent-diff--file-notes path))
         (text (concat
                (if folded "▶ " "▼ ")
                path "  "
                (propertize (format "+%d" (plist-get file :added)) 'face 'agent-diff-added)
                " "
                (propertize (format "−%d" (plist-get file :removed)) 'face 'agent-diff-removed)
                (if tags (propertize (concat "  " (string-join tags " · ")) 'face 'agent-diff-tag) "")
                (if notes (propertize (concat "  " (string-join notes " · ")) 'face 'agent-diff-note) "")
                (if who (concat "  " (mapconcat #'agent-diff--agent-label who ", ")) "")
                (if folded
                    (concat "  "
                            (propertize
                             (format " %d line%s folded%s · TAB "
                                     lines (if (= lines 1) "" "s")
                                     (if-let* ((reason (and (not (member path agent-diff--collapsed))
                                                            (agent-diff--fold-reason file))))
                                         (format " (%s)" reason)
                                       ""))
                             'face 'agent-diff-folded))
                  "")
                "\n")))
    (add-face-text-property 0 (length text) 'agent-diff-file-heading t text)
    (put-text-property 0 (length text) 'agent-diff-file path text)
    (agent-diff--lock-faces text)))

(defun agent-diff--decorate ()
  "Mark each hunk ▼, or ▶ with what it hides when folded."
  (remove-overlays (point-min) (point-max) 'agent-diff t)
  (save-excursion
    (pcase-dolist (`(,key ,beg ,_end) (agent-diff--buffer-hunks))
      (let ((ov (make-overlay beg beg))
            (hidden (agent-diff--hunk-hidden-p key)))
        (overlay-put ov 'agent-diff t)
        (overlay-put ov 'before-string (if hidden "▶ " "▼ "))
        (when hidden
          (let* ((body (substring key (1+ (string-search "\0" key))))
                 (counts (agent-diff--count (concat "@@\n" (string-trim-left body "\n"))))
                 (lines (+ (car counts) (cdr counts)))
                 (eol (progn (goto-char beg) (line-end-position)))
                 (note (make-overlay eol eol)))
            (overlay-put note 'agent-diff t)
            (overlay-put note 'after-string
                         (propertize (format "  %d changed line%s folded (+%d −%d) · TAB"
                                             lines (if (= lines 1) "" "s") (car counts) (cdr counts))
                                     'face 'agent-diff-tag))))))))

(defun agent-diff--render (files)
  "Show FILES in the current buffer, changing as little as possible.
With `agent-diff--only', only the active agent's files among them."
  ;; Folding changes the buffer, and another baseline the whole diff:
  ;; neither is a change to the files.
  (let ((texts (lambda (files) (mapcar (lambda (f) (plist-get f :text)) files))))
    (when (and agent-diff--seen
               (not (equal (funcall texts files) (funcall texts agent-diff--all))))
      (setq agent-diff--updated (float-time))))
  (setq agent-diff--all files)
  (let* ((fresh (agent-diff--fresh-keys files))
         (files (if agent-diff--only
                    (let ((mine (agent-diff--edited-by (agent-diff--active))))
                      (seq-filter (lambda (f) (member (plist-get f :path) mine)) files))
                  files))
         (text (agent-diff--text files)))
    (setq agent-diff--files files)
    (unless (equal text (buffer-substring-no-properties (point-min) (point-max)))
      (agent-diff--replace text)
      (setq agent-diff--synced nil))
    ;; Only when something changed: it counts as a modification.
    (unless (equal-including-properties text agent-diff--synced)
      (agent-diff--sync-properties text)
      (setq agent-diff--synced text))
    (agent-diff--decorate)
    (agent-diff--mark-reviewed)
    (agent-diff--show-fresh fresh)
    (agent-diff--apply-tint)
    (force-mode-line-update)))

;;;; Tints
;;
;; A theme's diff faces are made to be the only colour on the line: a
;; strong background, and an ink of their own.  Under syntax colours both
;; get in the way.  So take only their hue, and set how light and how
;; colourful they are against the page here, in CIE LCh, where a step
;; looks the same size whatever the hue and the theme.

(defvar-local agent-diff--tint nil
  "What the tints were last made from, and their remappings: (KEY . COOKIES).")

(defun agent-diff--lch (color)
  "Return COLOR as (LIGHTNESS CHROMA HUE), or nil."
  (when-let* ((rgb (and (stringp color)
                        ;; `color-name-to-rgb' rounds to what a terminal has.
                        (if-let* ((values (color-values-from-color-spec color)))
                            (mapcar (lambda (v) (/ v 65535.0)) values)
                          (color-name-to-rgb color)))))
    (apply #'color-lab-to-lch (apply #'color-srgb-to-lab rgb))))

(defun agent-diff--from-lch (l c h)
  "Return the colour of lightness L, chroma C and hue H as #rrggbb."
  (apply #'color-rgb-to-hex
         (append (mapcar (lambda (v) (max 0.0 (min 1.0 v)))
                         (apply #'color-lab-to-srgb (color-lch-to-lab l c h)))
                 '(2))))

(defun agent-diff--page ()
  "Return the background colour of this buffer, or nil on a bare terminal."
  (let ((color (or (seq-some (lambda (spec)
                               (cond ((keywordp (car-safe spec)) (plist-get spec :background))
                                     ((and (symbolp spec) (facep spec))
                                      (face-background spec nil t))))
                             ;; What solaire-mode and the like put there.
                             (remq 'default (ensure-list
                                             (cdr (assq 'default face-remapping-alist)))))
                   (face-background 'default nil t))))
    (and (agent-diff--lch color) color)))

(defun agent-diff-color (kind role)
  "Return a colour for lines of KIND, `added' or `removed', in ROLE.
ROLE is `line', the background of a line; `word', that of a changed
word in it; or `ink', for text such as a count.  Nil when there is no
telling, as on a terminal that does not say what its background is."
  (when-let* ((page (agent-diff--lch (agent-diff--page))))
    (let* ((face (if (eq kind 'added) 'diff-added 'diff-removed))
           ;; Below this much chroma a hue is rounding error: grey.
           (hue (or (seq-some (lambda (color)
                                (let ((lch (agent-diff--lch color)))
                                  (and lch (> (nth 1 lch) 3.0) (nth 2 lch))))
                              (list (face-background face nil t) (face-foreground face nil t)))
                    (nth 2 (agent-diff--lch (if (eq kind 'added) "#2e8b2e" "#c03030")))))
           (dark (< (car page) 50))
           (strength (* (or agent-diff-tint 1.0) (if (eq role 'word) 2.2 1.0))))
      (if (eq role 'ink)
          (agent-diff--from-lch (if dark 75 42) 45 hue)
        (agent-diff--from-lch (max 0 (min 100 (+ (car page) (* strength (if dark 8 -3)))))
                              (* strength (if dark 13 7))
                              hue)))))

(defun agent-diff--apply-tint ()
  "Give this buffer's diff faces their faint backgrounds.
Does nothing when the theme and the options are what they were."
  (let ((key (list agent-diff-tint (agent-diff--page)
                   (mapcar (lambda (f) (list (face-foreground f nil t) (face-background f nil t)))
                           '(default diff-added diff-removed)))))
    (unless (equal key (car agent-diff--tint))
      (mapc #'face-remap-remove-relative (cdr agent-diff--tint))
      (setq agent-diff--tint
            (cons key
                  (and agent-diff-tint (agent-diff--page)
                       (let ((ink (or (face-foreground 'default nil t) 'unspecified)))
                         (mapcan
                          (lambda (kind)
                            (let ((line (agent-diff-color kind 'line))
                                  (word (agent-diff-color kind 'word))
                                  (mark (agent-diff-color kind 'ink)))
                              (mapcar
                               (lambda (spec)
                                 (face-remap-add-relative
                                  (intern (format (car spec) kind))
                                  (list :foreground (nth 1 spec) :background (nth 2 spec))))
                               `(("diff-%s" ,ink ,line)
                                 ("diff-refine-%s" ,ink ,word)
                                 ("diff-indicator-%s" ,mark ,line)
                                 ("agent-diff-%s" ,mark ,line)))))
                          '(added removed)))))))))

(defun agent-diff--retint (&rest _)
  "Make the tints of every diff again, after a change of theme."
  (dolist (buffer (agent-diff--buffers))
    (with-current-buffer buffer (agent-diff--apply-tint))))

(add-hook 'enable-theme-functions #'agent-diff--retint)

;;;; Syntax highlighting
;;
;; diff-mode can highlight a hunk in its file's language, but finds the
;; file from git's ---/+++ lines, which this buffer does not show.  So
;; its own pass is off here, and this one finds the hunks, names the
;; file and leaves the rest to `diff-syntax-fontify'.  Being a font-lock
;; keyword it runs only on what is on screen, and again on a hunk whose
;; text changed.

(defun agent-diff--syntax-file (path old)
  "Return the file name to highlight a hunk of PATH by.
The file itself when it can be read: the whole of it is the surest
context.  For the OLD side, whose text is not in it, and for a large
file, a name that does not exist: `diff-syntax-fontify' then goes by
the hunk's own lines, in the language the name implies."
  (let* ((file (expand-file-name path agent-diff--root))
         (size (file-attribute-size (file-attributes file))))
    (if (and (not old) size (< size 1000000))
        file
      (expand-file-name path (expand-file-name ".agent-diff-no-such-dir" agent-diff--root)))))

(defun agent-diff--highlight-hunk (beg end)
  "Highlight the syntax of the hunk from BEG to END, unless it has been."
  (unless (seq-some (lambda (ov) (overlay-get ov 'agent-diff-syntax)) (overlays-at beg))
    (let ((path (car (agent-diff--heading-at beg)))
          (done (make-overlay beg end)))
      ;; Deleted when the hunk's text changes, so that it is done again.
      (overlay-put done 'agent-diff-syntax t)
      (overlay-put done 'evaporate t)
      (overlay-put done 'modification-hooks
                   (list (lambda (ov after &rest _) (unless after (delete-overlay ov)))))
      (when (and path (<= (- end beg) agent-diff-syntax-max))
        ;; A major mode that fails costs the colours, not the diff.
        (ignore-errors
          (let ((diff-font-lock-syntax 'hunk-also)
                (diff-default-directory agent-diff--root)
                (diff-vc-backend nil))
            (cl-letf (((symbol-function 'diff-hunk-file-names)
                       (lambda (&optional old) (list (agent-diff--syntax-file path old)))))
              (diff-syntax-fontify beg end))))))))

(defun agent-diff--font-lock-syntax (limit)
  "Highlight the syntax of the hunks between point and LIMIT.
A font-lock matcher that never matches."
  (when agent-diff-syntax
    (save-excursion
      (save-match-data
        (beginning-of-line)
        (when (memq (char-after) '(?+ ?- ?\s ?\\))
          (re-search-backward "^@@ " nil 'move))
        (while (re-search-forward "^@@ " limit t)
          (let ((beg (line-beginning-position)))
            (forward-line 1)
            (while (memq (char-after) '(?+ ?- ?\s ?\\))
              (forward-line 1))
            (let ((end (point)))
              (save-excursion (agent-diff--highlight-hunk beg end))))))))
  nil)

(defun agent-diff-toggle-syntax ()
  "Turn syntax highlighting on or off in this diff.
`agent-diff-syntax' is the default for all of them."
  (interactive)
  (setq-local agent-diff-syntax (not agent-diff-syntax))
  (remove-overlays (point-min) (point-max) 'agent-diff-syntax t)
  (remove-overlays (point-min) (point-max) 'diff-mode 'syntax)
  (font-lock-flush)
  (message "Syntax highlighting %s" (if agent-diff-syntax "on" "off")))

;;;; Hunks: new, followed, reviewed

(defun agent-diff--key (path body)
  "Return the key of the hunk of PATH whose lines, past its @@ line, are BODY.
Without the @@ line it survives a change above it that moves it."
  (concat path "\0" body))

(defun agent-diff--file-keys (file)
  "Return the keys of FILE's hunks."
  (mapcar (lambda (hunk)
            (agent-diff--key (plist-get file :path)
                             (substring hunk (or (string-search "\n" hunk) (length hunk)))))
          (cdr (agent-diff--hunks (plist-get file :text)))))

(defun agent-diff--buffer-hunks ()
  "Return the hunks shown in the buffer: a list of (KEY BEG END).
The keys come from the diff, not the buffer, where a folded hunk is its
@@ line alone."
  (let (hunks)
    (save-excursion
      (pcase-dolist (`(,path ,beg ,end) (agent-diff--headings))
        (let ((keys (when-let* ((file (agent-diff--file-named path)))
                      (agent-diff--file-keys file))))
          (goto-char beg)
          (while (re-search-forward "^@@" end t)
            (let ((hunk-beg (match-beginning 0))
                  (hunk-end (save-excursion
                              (end-of-line)
                              (if (re-search-forward "^@@" end t) (match-beginning 0) end)))
                  (key (pop keys)))
              (when key (push (list key hunk-beg hunk-end) hunks)))))))
    (nreverse hunks)))

(defun agent-diff--file-named (path)
  "Return the file plist shown for PATH, or nil."
  (seq-find (lambda (f) (equal (plist-get f :path) path)) agent-diff--files))

(defun agent-diff--changed-lines (file)
  "Return FILE's + and - lines: a hash table of line to its count."
  (let ((counts (make-hash-table :test #'equal)))
    (dolist (hunk (cdr (agent-diff--hunks (plist-get file :text))))
      (dolist (line (cdr (split-string hunk "\n")))
        (when (and (> (length line) 0) (memq (aref line 0) '(?+ ?-)))
          (puthash line (1+ (gethash line counts 0)) counts))))
    counts))

(defun agent-diff--fresh-keys (files)
  "Note the hunks of FILES; return what is new in those that changed.
That is an alist of path to a hash table of + and - lines to how many
of each are new: lines, not hunks, since a new file is a single hunk
and a one-line edit to it would light all of it.  Files that changed
with no agent's edit logged go into the latest edits."
  (let ((seen (make-hash-table :test #'equal))
        (lines (make-hash-table :test #'equal))
        fresh fresh-paths)
    (dolist (file files)
      (dolist (key (agent-diff--file-keys file))
        (puthash key t seen)
        (when (and agent-diff--seen (not (gethash key agent-diff--seen)))
          (cl-pushnew (plist-get file :path) fresh-paths :test #'equal))))
    (dolist (file files)
      (let* ((path (plist-get file :path))
             (now (agent-diff--changed-lines file))
             (before (and agent-diff--seen-lines (gethash path agent-diff--seen-lines))))
        (puthash path now lines)
        (when (member path fresh-paths)
          (let ((new (make-hash-table :test #'equal)))
            (maphash (lambda (line n)
                       (let ((extra (- n (if before (gethash line before 0) 0))))
                         (when (> extra 0) (puthash line extra new))))
                     now)
            (when (> (hash-table-count new) 0)
              (push (cons path new) fresh))))))
    (setq agent-diff--seen seen
          agent-diff--seen-lines lines)
    (when agent-diff--hidden
      ;; So are folded ones: a changed hunk shows again.
      (maphash (lambda (key _) (unless (gethash key seen) (remhash key agent-diff--hidden)))
               agent-diff--hidden))
    (when (and agent-diff--reviewed (eq agent-diff--baseline 'head)
               (> (hash-table-count agent-diff--reviewed) 0))
      ;; Reviewed hunks that are gone, or changed, are forgotten; only
      ;; against HEAD, where every change shows: against a turn, a hunk
      ;; is a different one.
      (let ((ids (make-hash-table :test #'equal)) gone)
        (maphash (lambda (key _) (puthash (agent-diff--review-id key) t ids)) seen)
        (maphash (lambda (id _) (unless (gethash id ids) (push id gone))) agent-diff--reviewed)
        (when gone
          (dolist (id gone) (remhash id agent-diff--reviewed))
          (agent-diff--reviews-changed agent-diff--root))))
    (let ((now (float-time)))
      (dolist (path fresh-paths)
        (unless (agent-diff--logged-recently path now)
          (push (list :at now :path path :tool "change") agent-diff--recent)
          (setq agent-diff--recent (seq-take agent-diff--recent agent-diff-recent-count)))))
    fresh))

(defun agent-diff--logged-recently (path now)
  "Return non-nil when an agent's edit of PATH was logged lately, before NOW."
  (let (found)
    (when agent-diff--agents
      (maphash (lambda (_sid a)
                 (when-let* ((at (gethash path (plist-get a :edits))))
                   (when (> at (- now 10)) (setq found t))))
               agent-diff--agents))
    found))

(defun agent-diff--show-fresh (fresh)
  "Highlight the new lines FRESH names, fading; follow the first.
FRESH is what `agent-diff--fresh-keys' returns."
  (when fresh
    (let (spans)
      (save-excursion
        (pcase-dolist (`(,path ,beg ,end) (agent-diff--headings))
          (when-let* ((new (cdr (assoc path fresh))))
            (goto-char beg)
            (forward-line 1)
            (while (< (point) end)
              (let* ((bol (point))
                     (eol (line-end-position))
                     (line (buffer-substring-no-properties bol eol))
                     (n (gethash line new 0)))
                (when (and (> n 0) (memq (char-after bol) '(?+ ?-)))
                  (puthash line (1- n) new)
                  ;; Next to the previous one: the same span.
                  (if (and spans (= (cdar spans) bol))
                      (setcdr (car spans) (min (1+ eol) (point-max)))
                    (push (cons bol (min (1+ eol) (point-max))) spans))))
              (forward-line 1)))))
      (setq spans (nreverse spans))
      (when (and spans agent-diff-fade-seconds (> agent-diff-fade-seconds 0))
        (agent-diff--fade
         (mapcar (lambda (span)
                   ;; Text inserted at either end stays out of it.
                   (let ((ov (make-overlay (car span) (cdr span) nil t nil)))
                     (overlay-put ov 'agent-diff-fresh t)
                     (overlay-put ov 'priority -10)
                     ov))
                 spans)
         0))
      (when (and agent-diff--follow spans)
        ;; The hunk holding the first new line.
        (let ((pos (save-excursion
                     (goto-char (caar spans))
                     (if (re-search-backward "^@@" nil t) (point) (caar spans)))))
          (dolist (w (get-buffer-window-list (current-buffer) nil t))
            (set-window-point w pos)
            (unless (pos-visible-in-window-p pos w)
              (set-window-start w (save-excursion (goto-char pos) (forward-line -2) (point)))))
          (goto-char pos))))))

(defconst agent-diff--fade-steps 12
  "In how many steps the highlight fades.")

(defun agent-diff--fade (overlays step)
  "Give OVERLAYS their background for STEP of the fade; plan the next."
  ;; One whose text went away is empty: delete it, not just drop it.
  (setq overlays (seq-filter (lambda (ov)
                               (or (and (overlay-buffer ov)
                                        (< (overlay-start ov) (overlay-end ov)))
                                   (progn (delete-overlay ov) nil)))
                             overlays))
  (if (or (null overlays) (>= step agent-diff--fade-steps))
      (mapc #'delete-overlay overlays)
    (let* ((from (color-name-to-rgb (or (face-background 'agent-diff-fresh nil t) "")))
           (to (color-name-to-rgb (or (face-background 'default nil t) "")))
           (alpha (- 1.0 (/ (float step) agent-diff--fade-steps)))
           (color (if (and from to)
                      (apply #'color-rgb-to-hex
                             (append (cl-mapcar (lambda (a b) (+ (* alpha a) (* (- 1 alpha) b)))
                                                from to)
                                     '(2)))
                    (face-background 'agent-diff-fresh nil t))))
      (dolist (ov overlays)
        (overlay-put ov 'face (and color (list :background color :extend t))))
      (run-at-time (/ agent-diff-fade-seconds agent-diff--fade-steps) nil
                   #'agent-diff--fade overlays (1+ step)))))

(defun agent-diff--mark-reviewed ()
  "Dim the hunks marked reviewed."
  (remove-overlays (point-min) (point-max) 'agent-diff-reviewed t)
  (when (and agent-diff--reviewed (> (hash-table-count agent-diff--reviewed) 0))
    (pcase-dolist (`(,key ,beg ,end) (agent-diff--buffer-hunks))
      (when (agent-diff--reviewed-p key)
        (let ((ov (make-overlay beg end))
              (mark (make-overlay (save-excursion (goto-char beg) (line-end-position))
                                  (save-excursion (goto-char beg) (line-end-position)))))
          (overlay-put ov 'agent-diff-reviewed t)
          (overlay-put ov 'face 'agent-diff-reviewed)
          ;; Over the syntax colours, which would undo the dimming.
          (overlay-put ov 'priority 10)
          (overlay-put mark 'agent-diff-reviewed t)
          (overlay-put mark 'after-string (propertize "  reviewed" 'face 'agent-diff-staged)))))))

(defvar agent-diff--reviews nil
  "The hunks marked reviewed: (FILE . TABLE), TABLE a repository's root to
a table of the ids of its reviewed hunks.  FILE is where they were read
from, `agent-diff-reviews-file'.")

(defvar agent-diff--reviews-timer nil
  "Timer that writes the reviewed hunks, if pending.")

(defun agent-diff-reviews-file ()
  "Return the file that keeps which hunks were marked reviewed."
  (expand-file-name "reviewed.eld" agent-diff-log-directory))

(defun agent-diff--review-id (key)
  "Return the id a reviewed hunk is kept under: KEY, hashed."
  (secure-hash 'sha1 key))

(defun agent-diff--reviews-of (root)
  "Return the table of the reviewed hunks of repository ROOT.
Marks survive the diff buffer and Emacs: they are kept in
`agent-diff-reviews-file'."
  (let ((file (agent-diff-reviews-file)))
    (unless (equal (car agent-diff--reviews) file)
      (let ((all (make-hash-table :test #'equal)))
        (when (file-readable-p file)
          (pcase-dolist (`(,r . ,ids)
                         (ignore-errors
                           (with-temp-buffer (insert-file-contents file) (read (current-buffer)))))
            (let ((table (make-hash-table :test #'equal)))
              (dolist (id ids) (puthash id t table))
              (puthash r table all))))
        (setq agent-diff--reviews (cons file all))))
    (or (gethash root (cdr agent-diff--reviews))
        (puthash root (make-hash-table :test #'equal) (cdr agent-diff--reviews)))))

(defun agent-diff--reviewed-p (key &optional table)
  "Return non-nil when the hunk KEY is marked reviewed in TABLE.
TABLE defaults to this buffer's repository's."
  (let ((table (or table agent-diff--reviewed)))
    (and table (gethash (agent-diff--review-id key) table))))

(defun agent-diff--write-reviews ()
  "Write the reviewed hunks to `agent-diff-reviews-file'."
  (setq agent-diff--reviews-timer nil)
  (when agent-diff--reviews
    (let ((file (car agent-diff--reviews)) all)
      (maphash (lambda (root table)
                 (let (ids)
                   (maphash (lambda (id _) (push id ids)) table)
                   (when ids (push (cons root (sort ids #'string<)) all))))
               (cdr agent-diff--reviews))
      (make-directory (file-name-directory file) t)
      (let ((tmp (make-temp-file (expand-file-name "reviewed" (file-name-directory file)))))
        (with-temp-file tmp
          (let ((print-length nil) (print-level nil))
            (prin1 (sort all (lambda (a b) (string< (car a) (car b)))) (current-buffer))
            (insert "\n")))
        (rename-file tmp file t)))))

(defun agent-diff--reviews-changed (root)
  "Note that the reviewed hunks of ROOT changed: write them, count again."
  (unless (timerp agent-diff--reviews-timer)
    (setq agent-diff--reviews-timer (run-with-idle-timer 1 nil #'agent-diff--write-reviews)))
  (agent-diff--retally root))

(defun agent-diff--reviewed-count ()
  "Return (REVIEWED . ALL), counting the hunks shown."
  (let ((all 0) (done 0))
    (dolist (file agent-diff--files)
      (dolist (key (agent-diff--file-keys file))
        (cl-incf all)
        (when (agent-diff--reviewed-p key) (cl-incf done))))
    (cons done all)))

(defun agent-diff--set-reviewed (keys)
  "Mark KEYS reviewed, or unmark them all if they all are."
  (unless agent-diff--reviewed
    (setq agent-diff--reviewed (agent-diff--reviews-of agent-diff--root)))
  (let ((ids (mapcar #'agent-diff--review-id keys)))
    (if (seq-every-p (lambda (id) (gethash id agent-diff--reviewed)) ids)
        (dolist (id ids) (remhash id agent-diff--reviewed))
      (dolist (id ids) (puthash id t agent-diff--reviewed))))
  (agent-diff--reviews-changed agent-diff--root)
  (agent-diff--mark-reviewed)
  (force-mode-line-update))

(defun agent-diff-toggle-reviewed ()
  "Mark the hunk at point reviewed, or not, and go to the next hunk."
  (interactive)
  (let ((hunk (seq-find (lambda (h) (and (>= (point) (nth 1 h)) (< (point) (nth 2 h))))
                        (agent-diff--buffer-hunks))))
    (unless hunk (user-error "Not on a hunk"))
    (agent-diff--set-reviewed (list (car hunk)))
    (goto-char (nth 2 hunk))
    (unless (looking-at "^@@") (ignore-errors (agent-diff-next-hunk)))))

(defun agent-diff-toggle-reviewed-file ()
  "Mark every hunk of the file at point reviewed, or none."
  (interactive)
  (let ((file (or (agent-diff--file-at-point) (user-error "Not on a file's diff"))))
    (agent-diff--set-reviewed (agent-diff--file-keys file))))

(defun agent-diff-follow-mode ()
  "Turn following on or off: after each refresh, show the newest change."
  (interactive)
  (setq agent-diff--follow (not agent-diff--follow))
  (force-mode-line-update)
  (message "Following %s" (if agent-diff--follow "on" "off")))

;;;; Totals and the header line

(defun agent-diff-totals (&optional files)
  "Return (ADDED REMOVED FILES) for FILES, by default the buffer's."
  (let ((files (or files agent-diff--files)))
    (list (apply #'+ (mapcar (lambda (f) (plist-get f :added)) files))
          (apply #'+ (mapcar (lambda (f) (plist-get f :removed)) files))
          (length files))))

(defun agent-diff--age (time)
  "Describe how long ago TIME was."
  (let ((s (round (- (float-time) time))))
    (cond ((< s 60) (format "%ds" s))
          ((< s 3600) (format "%dm" (/ s 60)))
          (t (format "%dh" (/ s 3600))))))

(defun agent-diff--baseline-label (baseline)
  "Return the short name of BASELINE, for people."
  (pcase baseline
    ('head "HEAD")
    ;; origin/main is "main", origin/master "master".
    ('main (if (stringp agent-diff--main)
               (file-name-nondirectory agent-diff--main)
             "main"))
    (b (symbol-name b))))

(defun agent-diff-header-baselines ()
  "Return the totals against each baseline, for a header line.
A list of plists, in the order `agent-diff-cycle-baseline' takes them:
:baseline, :label, :shown (non-nil for the one shown), :help, and
:added, :removed and :files, nil when there is nothing to compare with."
  (mapcar (lambda (b)
            (let ((stat (cdr (assq b agent-diff--stats))))
              (list :baseline b
                    :label (agent-diff--baseline-label b)
                    :shown (eq b agent-diff--baseline)
                    :added (nth 0 stat) :removed (nth 1 stat) :files (nth 2 stat)
                    :help (pcase b
                            ('head "Everything not yet committed")
                            ('turn "Since your last prompt to the active agent")
                            ('session "Since the active agent's session began")
                            ('main (if (stringp agent-diff--main)
                                       (format "Since this branch left %s, committed or not"
                                               agent-diff--main)
                                     "No main branch found"))))))
          agent-diff-baselines))

(defun agent-diff-header-notes ()
  "Return what else a header line says: an alist of (KIND . TEXT).
KIND is `files', `folded', `agent', `reviewed', `follow', `updated',
`busy', `watch' or `error'; those that do not apply are left out."
  (let* ((n (nth 2 (agent-diff-totals agent-diff--all)))
         (folded (seq-filter #'agent-diff--folded-p agent-diff--files))
         (active (agent-diff--active))
         (reviewed (agent-diff--reviewed-count)))
    (delq nil
          (list
           (cons 'files (format "%d file%s" n (if (= n 1) "" "s")))
           (and folded
                (cons 'folded
                      (format "%d folded (%d lines, S-TAB)" (length folded)
                              (apply #'+ (mapcar (lambda (f) (+ (plist-get f :added)
                                                                (plist-get f :removed)))
                                                 folded)))))
           (and active
                (cons 'agent
                      (concat (agent-diff--agent-label active)
                              (if agent-diff--pinned " (picked)" "")
                              (if agent-diff--only
                                  (format ", only its %d" (length agent-diff--files)) ""))))
           (and (> (car reviewed) 0)
                (cons 'reviewed (format "%d/%d reviewed" (car reviewed) (cdr reviewed))))
           (and agent-diff--follow (cons 'follow "following"))
           (and agent-diff--updated
                (cons 'updated (format "changed %s ago" (agent-diff--age agent-diff--updated))))
           (and agent-diff--process
                (cons 'busy (format "diffing against %s…"
                                    (agent-diff--baseline-label agent-diff--baseline))))
           (and agent-diff-fswatch-program (not (process-live-p agent-diff--watcher))
                (cons 'watch "not watching files (fswatch?)"))
           (and agent-diff--error (cons 'error agent-diff--error))))))

(defun agent-diff--header ()
  "Return the header line."
  (concat
   " "
   (mapconcat
    (lambda (b)
      (let* ((name (plist-get b :label))
             (counts (if (plist-get b :added)
                         (concat (propertize (format "+%d" (plist-get b :added))
                                             'face 'agent-diff-added)
                                 " "
                                 (propertize (format "−%d" (plist-get b :removed))
                                             'face 'agent-diff-removed))
                       (propertize "—" 'face 'shadow))))
        (if (plist-get b :shown)
            (concat "[" (propertize name 'face 'bold) " " counts "]")
          (concat name " " counts))))
    (agent-diff-header-baselines) "  ")
   (mapconcat (lambda (note)
                (concat " · "
                        (pcase (car note)
                          ((or 'folded 'busy) (propertize (cdr note) 'face 'bold))
                          ('watch (propertize (cdr note) 'face 'warning))
                          ('error (propertize (cdr note) 'face 'error))
                          (_ (cdr note)))))
              (agent-diff-header-notes) "")
   (when-let* ((repos (agent-diff-header-repositories)))
     (concat " · "
             (mapconcat (lambda (r)
                          (if (plist-get r :shown)
                              (concat "[" (propertize (plist-get r :name) 'face 'bold) "]")
                            (plist-get r :name)))
                        repos " ")
             " (o)"))))

;;;; Refreshing

(defun agent-diff--sentinel (proc _event)
  "Render the diff PROC printed once it exits."
  (unless (process-live-p proc)
    (let* ((buffer (process-get proc 'agent-diff-buffer))
           (out (process-buffer proc))
           (errors (process-get proc 'agent-diff-errors))
           (error-proc (and (buffer-live-p errors) (get-buffer-process errors))))
      ;; What is left of stderr may arrive after the exit.
      (when error-proc
        (let ((deadline (+ (float-time) 0.5)))
          (while (and (process-live-p error-proc) (< (float-time) deadline))
            (accept-process-output error-proc 0.02))))
      (when (buffer-live-p buffer)
        (with-current-buffer buffer
          (setq agent-diff--process nil)
          ;; The baseline changed while this ran (b): its diff belongs
          ;; to the old one, so run again instead of showing it.
          (cond
           ((not (equal (process-get proc 'agent-diff-base)
                        (agent-diff--base-tree agent-diff--baseline)))
            (setq agent-diff--again t))
           ((zerop (process-exit-status proc))
            (setq agent-diff--error nil)
            (let ((output (with-current-buffer out (buffer-string))))
              (agent-diff--parse-preamble output)
              (agent-diff--render (agent-diff-parse output))))
           (t
            (setq agent-diff--error
                  (let ((text (and (buffer-live-p errors)
                                   (with-current-buffer errors
                                     (string-trim (buffer-substring-no-properties
                                                   (point-min) (min (point-max) 300)))))))
                    (if (and text (not (string-empty-p text)))
                        (car (last (split-string text "\n" t)))
                      (format "git failed (exit %d)" (process-exit-status proc)))))
            (force-mode-line-update)))
          (when agent-diff--again
            (setq agent-diff--again nil)
            (agent-diff-refresh))))
      (when error-proc (delete-process error-proc))
      (when (buffer-live-p errors) (kill-buffer errors))
      (kill-buffer out))))

(defun agent-diff-refresh (&optional buffer)
  "Diff BUFFER's repository again, by default the current buffer's.
While a refresh runs, one more is done once it ends."
  (interactive)
  (with-current-buffer (or buffer (current-buffer))
    (if (process-live-p agent-diff--process)
        (setq agent-diff--again t)
      (agent-diff--read-log)
      ;; The active agent may have no snapshot for the baseline shown (a
      ;; new agent, a pick, a trimmed log): show HEAD, and say so, rather
      ;; than HEAD's diff under the baseline's name.
      (unless (agent-diff--base-tree agent-diff--baseline)
        (setq agent-diff--baseline 'head
              agent-diff--seen nil
              agent-diff--seen-lines nil))
      (let ((default-directory agent-diff--root)
            (errors (generate-new-buffer " *agent-diff-errors*" t))
            (process-environment
             (append (list (concat "GIT=" agent-diff-git-program)
                           (concat "AGENT_DIFF_MAIN=" agent-diff-main-branch)
                           (concat "AGENT_DIFF_BASE" "=" (agent-diff--base-tree agent-diff--baseline))
                           (concat "AGENT_DIFF_STATS="
                                   (mapconcat
                                    (lambda (b) (format "%s=%s" b (if (eq b 'main) "MAIN" (agent-diff--base-tree b))))
                                    ;; main always: it may exist by now.
                                    (seq-filter (lambda (b) (or (eq b 'main) (agent-diff--base-tree b)))
                                                agent-diff-baselines)
                                    " ")))
                     process-environment)))
        (setq agent-diff--process
              (make-process
               :name "agent-diff"
               :buffer (generate-new-buffer " *agent-diff-output*" t)
               ;; Apart: git's warnings would land in the diff.
               :stderr errors
               :command (list "sh" "-c" (agent-diff--script))
               :coding 'utf-8-unix
               :connection-type 'pipe
               :noquery t
               :sentinel #'agent-diff--sentinel))
        (process-put agent-diff--process 'agent-diff-buffer (current-buffer))
        (process-put agent-diff--process 'agent-diff-base
                     (agent-diff--base-tree agent-diff--baseline))
        (process-put agent-diff--process 'agent-diff-errors errors)
        (force-mode-line-update)))))

;;;; Agents and the edit log

(defun agent-diff--note (entry)
  "Take the edit log ENTRY, a plist, into `agent-diff--agents'."
  (let* ((sid (or (plist-get entry :session) ""))
         (event (or (plist-get entry :event) "edit"))
         (a (or (gethash sid agent-diff--agents)
                (list :session sid :edits (make-hash-table :test #'equal))))
         (at (plist-get entry :at)))
    (dolist (key '(:agent :pane))
      (let ((v (plist-get entry key)))
        (when (and (stringp v) (not (string-empty-p v)))
          (setq a (plist-put a (if (eq key :agent) :name key) v)))))
    (pcase event
      ("session" (unless (plist-get a :session-tree)
                   (setq a (plist-put (plist-put a :session-tree (plist-get entry :tree))
                                      :session-at at))))
      ("turn" (setq a (plist-put (plist-put a :turn-tree (plist-get entry :tree)) :turn-at at)))
      (_ (when-let* ((path (plist-get entry :path)))
           (puthash path at (plist-get a :edits))
           (setq agent-diff--last-editor sid)
           (push entry agent-diff--recent)
           (setq agent-diff--recent (seq-take agent-diff--recent agent-diff-recent-count)))))
    (puthash sid a agent-diff--agents)))

(defun agent-diff--read-log ()
  "Read what the edit log gained since the last time."
  (unless agent-diff--agents
    (setq agent-diff--agents (make-hash-table :test #'equal)))
  (let* ((file (agent-diff-log-file agent-diff--root))
         (attributes (file-attributes file))
         (size (file-attribute-size attributes))
         (inode (file-attribute-inode-number attributes)))
    (when size
      (when (or (< size agent-diff--log-offset)
                (and agent-diff--log-inode (not (equal inode agent-diff--log-inode))))
        ;; Trimmed: read it all again.
        (clrhash agent-diff--agents)
        (setq agent-diff--log-offset 0 agent-diff--recent nil agent-diff--last-editor nil))
      (setq agent-diff--log-inode inode)
      (when (> size agent-diff--log-offset)
        (let ((offset agent-diff--log-offset) entries read)
          ;; The buffer-local state is this buffer's: read in a temporary
          ;; buffer, take the entries in here.
          (with-temp-buffer
            (set-buffer-multibyte nil)
            (insert-file-contents-literally file nil offset size)
            (goto-char (point-min))
            ;; Whole lines only: a line being written is read next time.
            (while (search-forward "\n" nil t)
              (let ((line (decode-coding-string
                           (buffer-substring (line-beginning-position 0) (1- (point))) 'utf-8)))
                (when-let* ((entry (ignore-errors
                                     (json-parse-string line :object-type 'plist
                                                        :null-object nil :false-object nil))))
                  (push entry entries))))
            (setq read (1- (point))))
          (setq agent-diff--log-offset (+ offset read))
          (mapc #'agent-diff--note (nreverse entries)))))))

(defun agent-diff--active ()
  "Return the session id of the active agent, or nil."
  (or agent-diff--pinned agent-diff--last-editor))

(defun agent-diff--agent (sid)
  "Return the plist of the agent with session id SID, or nil."
  (and sid agent-diff--agents (gethash sid agent-diff--agents)))

(defun agent-diff--agent-label (sid)
  "Return how to show the agent with session id SID."
  (let ((a (agent-diff--agent sid)))
    (propertize (or (plist-get a :name)
                    (and sid (> (length sid) 0) (concat "claude " (substring sid 0 (min 8 (length sid)))))
                    "?")
                'face 'agent-diff-agent)))

(defun agent-diff--base-tree (baseline)
  "Return what to diff against for BASELINE: \"HEAD\", \"MAIN\", a tree or nil."
  (pcase baseline
    ('head "HEAD")
    ('main (and (not (eq agent-diff--main 'none)) "MAIN")) ; the script finds it
    ('turn (plist-get (agent-diff--agent (agent-diff--active)) :turn-tree))
    ('session (plist-get (agent-diff--agent (agent-diff--active)) :session-tree))))

(defun agent-diff--since ()
  "Return the time the shown baseline starts at, in epoch seconds."
  (pcase agent-diff--baseline
    ('head (or agent-diff--head-time 0))
    ('main (or agent-diff--main-time 0))
    ('turn (or (plist-get (agent-diff--agent (agent-diff--active)) :turn-at) 0))
    ('session (or (plist-get (agent-diff--agent (agent-diff--active)) :session-at) 0))))

(defun agent-diff--edited-by (sid)
  "Return the paths the agent SID edited since the baseline."
  (when-let* ((edits (plist-get (agent-diff--agent sid) :edits)))
    (let ((since (agent-diff--since)) paths)
      (maphash (lambda (path at) (when (>= at since) (push path paths))) edits)
      paths)))

(defun agent-diff--editors (path)
  "Return the session ids of the agents that edited PATH since the baseline."
  (let ((since (agent-diff--since)) who)
    (when agent-diff--agents
      (maphash (lambda (sid a)
                 (when-let* ((at (gethash path (plist-get a :edits))))
                   (when (>= at since) (push sid who))))
               agent-diff--agents))
    (sort who #'string<)))

;;;; Watching

(defun agent-diff--changed (buffer)
  "Note a change in BUFFER's repository: refresh soon, or once shown."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (if (not (get-buffer-window buffer 'visible))
          (setq agent-diff--stale t)
        (unless (timerp agent-diff--timer)
          (setq agent-diff--timer
                (run-at-time agent-diff-delay nil #'agent-diff--fire buffer)))))))

(defun agent-diff--fire (buffer)
  "Refresh BUFFER now that `agent-diff-delay' has passed."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq agent-diff--timer nil
            agent-diff--stale nil)
      (agent-diff-refresh))))

(defun agent-diff--on-shown (&rest _)
  "Refresh the stale diff buffers that have come on screen."
  (dolist (buffer (agent-diff--buffers))
    (when (and (buffer-local-value 'agent-diff--stale buffer)
               (get-buffer-window buffer 'visible))
      (agent-diff--changed buffer))))

(defun agent-diff-redraw (&optional buffer)
  "Draw BUFFER's diff again from what it has, without running git.
BUFFER defaults to every diff buffer on screen: for what changes
outside the repository, such as `agent-diff-file-notes-functions'."
  (dolist (b (if buffer (list buffer) (agent-diff--buffers)))
    (when (and (buffer-live-p b) (or buffer (get-buffer-window b 'visible)))
      (with-current-buffer b
        (when agent-diff--all
          (agent-diff--render agent-diff--all))))))

(defun agent-diff--buffers ()
  "Return the live diff buffers."
  (seq-filter (lambda (b) (eq (buffer-local-value 'major-mode b) 'agent-diff-mode))
              (buffer-list)))

(defun agent-diff--ere-quote (string)
  "Quote STRING for a POSIX extended regexp, which fswatch -E uses."
  (replace-regexp-in-string "[].[()*+?{}|^$\\\\]" "\\\\\\&" string))

(defun agent-diff--ignored (root)
  "Return fswatch exclude regexps for the paths git ignores under ROOT.
Whole ignored directories come first; there are at most
`agent-diff-watch-excludes-max' of them."
  (let* ((default-directory root)
         (paths (ignore-errors
                  (process-lines agent-diff-git-program "ls-files" "--others" "--ignored"
                                 "--exclude-standard" "--directory" "--no-empty-directory")))
         (sorted (append (seq-filter (lambda (p) (string-suffix-p "/" p)) paths)
                         (seq-remove (lambda (p) (string-suffix-p "/" p)) paths))))
    (mapcar (lambda (p)
              (concat "^" (agent-diff--ere-quote (concat (directory-file-name root) "/" p))
                      (if (string-suffix-p "/" p) "" "$")))
            (seq-take sorted agent-diff-watch-excludes-max))))

(defun agent-diff--watch ()
  "Start watching the current buffer's repository with fswatch."
  (when (and agent-diff-fswatch-program (executable-find agent-diff-fswatch-program)
             (not (process-live-p agent-diff--watcher)))
    (let* ((root (file-truename agent-diff--root))
           (buffer (current-buffer))
           (excludes (mapcan (lambda (re) (list "-e" re)) (agent-diff--ignored root))))
      (setq agent-diff--watcher
            (make-process
             :name "agent-diff-watch"
             :command (append (list agent-diff-fswatch-program "-r" "-o" "-E" "--latency" "0.05"
                                    ;; git's own files, but HEAD, the index and refs:
                                    ;; a commit, a checkout or staging changes the diff.
                                    "-e" "/\\.git/" "-i" "/\\.git/(HEAD|index|refs/.*)$")
                              excludes (list (directory-file-name root)))
             :connection-type 'pipe
             :noquery t
             :filter (lambda (_proc _output) (agent-diff--changed buffer))
             :sentinel #'ignore)))))

(defun agent-diff-log-file (root)
  "Return the edit log of repository ROOT."
  (expand-file-name (concat (replace-regexp-in-string
                             "/" "!" (directory-file-name (file-truename root)))
                            ".jsonl")
                    agent-diff-log-directory))

(defun agent-diff--log-changed (file)
  "Refresh the diff of the repository whose edit log is FILE."
  (when (and (stringp file) (string-suffix-p ".jsonl" file))
    (when agent-diff-track-mode
      (agent-diff--track-log file))
    (let ((key (file-name-base file)))
      (dolist (buffer (agent-diff--buffers))
        (when (equal (buffer-local-value 'agent-diff--key buffer) key)
          (agent-diff--changed buffer))))))

(defun agent-diff--log-event (event)
  "Handle the `file-notify' EVENT on the log directory."
  (agent-diff--log-changed (nth 2 event)))

(defun agent-diff--log-output (proc output)
  "Handle OUTPUT of the fswatch PROC on the log directory: changed paths.
A path can arrive split across two calls: the unfinished end waits on PROC."
  (let* ((text (concat (or (process-get proc 'agent-diff-partial) "") output))
         (lines (split-string text "\n")))
    (process-put proc 'agent-diff-partial (car (last lines)))
    (dolist (file (butlast lines))
      (unless (string-empty-p file)
        (agent-diff--log-changed file)))))

(defun agent-diff--watch-log ()
  "Watch `agent-diff-log-directory', once for every buffer."
  (unless (if (processp agent-diff--log-watch)
              (process-live-p agent-diff--log-watch)
            agent-diff--log-watch)
    (make-directory agent-diff-log-directory t)
    (setq agent-diff--log-watch
          (if (and agent-diff-fswatch-program (executable-find agent-diff-fswatch-program))
              (make-process
               :name "agent-diff-log-watch"
               :command (list agent-diff-fswatch-program "--latency" "0.05"
                              (directory-file-name (file-truename agent-diff-log-directory)))
               :connection-type 'pipe
               :noquery t
               :filter #'agent-diff--log-output
               :sentinel #'ignore)
            (ignore-errors
              (file-notify-add-watch agent-diff-log-directory '(change)
                                     #'agent-diff--log-event)))))
  (add-hook 'window-buffer-change-functions #'agent-diff--on-shown))

(defun agent-diff--stop ()
  "Stop the buffer's refresh and watching; the last buffer stops the log watch."
  (when (process-live-p agent-diff--process)
    (delete-process agent-diff--process))
  (when (process-live-p agent-diff--watcher)
    (delete-process agent-diff--watcher))
  (when (timerp agent-diff--timer)
    (cancel-timer agent-diff--timer))
  (unless (or agent-diff-track-mode
              (seq-remove (lambda (b) (eq b (current-buffer))) (agent-diff--buffers)))
    (agent-diff--stop-log-watch)))

(defun agent-diff--stop-log-watch ()
  "Stop watching `agent-diff-log-directory'."
  (cond ((processp agent-diff--log-watch) (delete-process agent-diff--log-watch))
        (agent-diff--log-watch (file-notify-rm-watch agent-diff--log-watch)))
  (setq agent-diff--log-watch nil)
  (remove-hook 'window-buffer-change-functions #'agent-diff--on-shown))

;;;; Tracking every agent, for the sidebar and the tab bar

(defcustom agent-diff-track-days 2
  "Agents idle for longer than this many days are not counted."
  :type 'number
  :group 'agent-diff)

(defvar agent-diff-totals-changed-hook nil
  "Run when the totals of `agent-diff-track-mode' change.")

(defvar agent-diff--trackers (make-hash-table :test #'equal)
  "The repositories tracked: their log's key to a hidden buffer.
The buffer holds the same state a diff buffer does: the agents read from
the log, and its refresh process.")

(defvar agent-diff--pane-totals (make-hash-table :test #'equal)
  "A tmux pane id to the totals of the agent that worked in it last.
A list: one plist for each repository it changed, in the order of
`agent-diff--repository-order'.")

(defvar-local agent-diff--agent-totals nil
  "In a tracker buffer: the totals of its repository's agents.")

(defun agent-diff--key-root (key)
  "Return the repository whose edit log's key is KEY, or nil."
  (let ((dir (file-name-as-directory (replace-regexp-in-string "!" "/" key))))
    (and (file-directory-p dir)
         (equal (file-name-base (agent-diff-log-file dir)) key)
         dir)))

(defun agent-diff--track-log (file)
  "Count again, shortly, the agents of the repository whose edit log is FILE."
  (let* ((key (file-name-base file))
         (buffer (gethash key agent-diff--trackers)))
    (unless (buffer-live-p buffer)
      (when-let* ((root (agent-diff--key-root key)))
        (setq buffer (generate-new-buffer (format " *agent-diff-track %s*" key)))
        (with-current-buffer buffer
          (setq agent-diff--root root
                agent-diff--key key
                default-directory root)
          (add-hook 'kill-buffer-hook #'agent-diff--stop nil t))
        (puthash key buffer agent-diff--trackers)))
    (when (buffer-live-p buffer)
      (with-current-buffer buffer
        (when (timerp agent-diff--timer) (cancel-timer agent-diff--timer))
        (setq agent-diff--timer
              (run-at-time (* 2 agent-diff-delay) nil #'agent-diff--track-update buffer))))))

(defun agent-diff--last-active (a)
  "Return when agent A last edited or was prompted, in epoch seconds."
  (let ((last (or (plist-get a :turn-at) (plist-get a :session-at) 0)))
    (maphash (lambda (_p at) (setq last (max last at))) (plist-get a :edits))
    last))

(defun agent-diff--track-agents ()
  "Return the session ids of the agents to count: recent ones that edited."
  (let ((since (- (float-time) (* 86400 agent-diff-track-days))) sids)
    (maphash (lambda (sid a)
               (when (and (not (string-empty-p sid))
                          (> (hash-table-count (plist-get a :edits)) 0)
                          (> (agent-diff--last-active a) since))
                 (push sid sids)))
             agent-diff--agents)
    sids))

(defun agent-diff--track-script ()
  "Return the script that prints numstat lines against $AGENT_DIFF_TREES.
That holds NAME=TREE words; each line is NAME, added, removed and path,
separated by tabs."
  (concat
   "exec 2>/dev/null\n"
   (agent-diff--snapshot-script)
   "for s in $AGENT_DIFF_TREES; do\n"
   "  name=${s%%=*}; ref=${s#*=}\n"
   "  \"$GIT\" cat-file -e \"$ref^{tree}\" || continue\n"
   "  \"$GIT\" -c core.quotepath=off diff --numstat --no-renames \"$ref\" \"$tree\""
   " | awk -v n=\"$name\" 'BEGIN {OFS=\"\\t\"} {print n, $0}'\n"
   "done\n"
   ;; Against HEAD, as the diff buffer shows it: for what is not reviewed.
   "echo agent-diff-head-diff\n"
   "\"$GIT\" -c core.quotepath=off -c diff.noprefix=false diff --no-color --no-ext-diff"
   " -M --src-prefix=a/ --dst-prefix=b/ \"$head\" \"$tree\"\n"))

(defun agent-diff--track-update (buffer)
  "Count the agents of the tracker BUFFER, in the background."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq agent-diff--timer nil)
      (if (process-live-p agent-diff--process)
          (setq agent-diff--again t)
        (agent-diff--read-log)
        (let ((words (mapcan
                      (lambda (sid)
                        (let ((a (agent-diff--agent sid)))
                          (delq nil
                                (list (and (plist-get a :turn-tree)
                                           (format "turn:%s=%s" sid (plist-get a :turn-tree)))
                                      (and (plist-get a :session-tree)
                                           (format "session:%s=%s" sid (plist-get a :session-tree)))))))
                      (agent-diff--track-agents))))
          (if (null (agent-diff--track-agents))
              (agent-diff--track-done buffer "")
            (let ((out (generate-new-buffer " *agent-diff-track-out*"))
                  (default-directory agent-diff--root)
                  (process-environment
                   (append (list (concat "GIT=" agent-diff-git-program)
                                 (concat "AGENT_DIFF_TREES=" (string-join words " ")))
                           process-environment)))
              (setq agent-diff--process
                    (make-process
                     :name "agent-diff-track"
                     :buffer out
                     :command (list "sh" "-c" (agent-diff--track-script))
                     :connection-type 'pipe
                     :noquery t
                     :sentinel
                     (lambda (proc _event)
                       (unless (process-live-p proc)
                         (let ((output (with-current-buffer out (buffer-string))))
                           (kill-buffer out)
                           (when (buffer-live-p buffer)
                             (with-current-buffer buffer
                               (setq agent-diff--process nil)
                               (agent-diff--track-done buffer output)
                               (when agent-diff--again
                                 (setq agent-diff--again nil)
                                 (agent-diff--track-update buffer))))))))))))))))

(defun agent-diff--sum (rows paths)
  "Sum ROWS, (PATH ADDED REMOVED), over PATHS: return (ADDED REMOVED FILES)."
  (let ((added 0) (removed 0) (files 0))
    (dolist (row rows)
      (when (member (car row) paths)
        (cl-incf added (nth 1 row))
        (cl-incf removed (nth 2 row))
        (cl-incf files)))
    (list added removed files)))

(defvar-local agent-diff--head-files nil
  "In a tracker buffer: the files agents changed, as diffed against HEAD.")

(defvar-local agent-diff--unreviewed nil
  "In a tracker buffer: what agents changed that is not marked reviewed.
A plist: :hunks, :lines (added and removed) and :files; nil for none.")

(defun agent-diff--agent-paths ()
  "Return a table of the paths the agents counted have edited."
  (let ((paths (make-hash-table :test #'equal)))
    (dolist (sid (agent-diff--track-agents))
      (maphash (lambda (path _) (puthash path t paths))
               (plist-get (agent-diff--agent sid) :edits)))
    paths))

(defun agent-diff--hunk-lines (hunk)
  "Return how many lines HUNK adds and removes."
  (with-temp-buffer
    (insert hunk)
    (goto-char (point-min))
    (forward-line 1)
    (let ((n 0))
      (while (re-search-forward "^[-+]" nil t) (cl-incf n))
      n)))

(defun agent-diff--tally (files table)
  "Return what of FILES is not marked reviewed in TABLE, as a plist.
:hunks, :lines and :files count it; nil when everything is."
  (let ((hunks 0) (lines 0) (count 0))
    (dolist (file files)
      (let ((any nil))
        (dolist (hunk (cdr (agent-diff--hunks (plist-get file :text))))
          (let ((key (agent-diff--key (plist-get file :path)
                                      (substring hunk (or (string-search "\n" hunk) (length hunk))))))
            (unless (agent-diff--reviewed-p key table)
              (setq any t)
              (cl-incf hunks)
              (cl-incf lines (agent-diff--hunk-lines hunk)))))
        (when any (cl-incf count))))
    (and (> hunks 0) (list :hunks hunks :lines lines :files count))))

(defun agent-diff--retally (root)
  "Count again what is not reviewed in the tracker of ROOT, without git."
  (maphash (lambda (_key buffer)
             (when (and (buffer-live-p buffer)
                        (equal (buffer-local-value 'agent-diff--root buffer) root))
               (with-current-buffer buffer
                 (let ((now (agent-diff--tally agent-diff--head-files
                                               (agent-diff--reviews-of root))))
                   (unless (equal now agent-diff--unreviewed)
                     (setq agent-diff--unreviewed now)
                     (run-hooks 'agent-diff-totals-changed-hook))))))
           agent-diff--trackers))

(defun agent-diff-unreviewed ()
  "Return what agents changed that nobody marked reviewed, by repository.
Each is a plist: :root, and :hunks, :lines and :files, counting the
hunks against HEAD in the files the agents tracked edited.  Repositories
with none are left out."
  (let (all)
    (maphash (lambda (_key buffer)
               (when-let* (((buffer-live-p buffer))
                           (counts (buffer-local-value 'agent-diff--unreviewed buffer)))
                 (push (cons :root (cons (buffer-local-value 'agent-diff--root buffer) counts))
                       all)))
             agent-diff--trackers)
    (sort all (lambda (a b) (> (plist-get a :lines) (plist-get b :lines))))))

(defun agent-diff-unreviewed-staged (root)
  "Return how many staged hunks of agents' files in ROOT are not reviewed.
The value is (HUNKS . LINES).  A hunk staged in part is a different hunk
from the one you marked, and counts as not reviewed."
  (let* ((root (file-name-as-directory (file-truename root)))
         (tracker (seq-find (lambda (b) (equal (buffer-local-value 'agent-diff--root b) root))
                            (hash-table-values agent-diff--trackers)))
         (paths (and tracker (with-current-buffer tracker (agent-diff--agent-paths)))))
    (if (or (null paths) (zerop (hash-table-count paths)))
        (cons 0 0)
      (let* ((default-directory root)
             (output (with-temp-buffer
                       (call-process agent-diff-git-program nil t nil
                                     "-c" "core.quotepath=off" "-c" "diff.noprefix=false"
                                     "diff" "--cached" "--no-color" "--no-ext-diff" "-M"
                                     "--src-prefix=a/" "--dst-prefix=b/")
                       (buffer-string)))
             (files (seq-filter (lambda (f) (gethash (plist-get f :path) paths))
                                (agent-diff-parse output)))
             (counts (agent-diff--tally files (agent-diff--reviews-of root))))
        (cons (or (plist-get counts :hunks) 0) (or (plist-get counts :lines) 0))))))

(defun agent-diff--track-done (buffer output)
  "Take the numstat OUTPUT of the tracker BUFFER into the totals.
After the numstat lines, OUTPUT has the diff against HEAD."
  (with-current-buffer buffer
    (let* ((at (string-search "agent-diff-head-diff\n" output))
           (head-diff (if at (substring output (+ at (length "agent-diff-head-diff\n"))) ""))
           (output (if at (substring output 0 at) output))
           (rows (make-hash-table :test #'equal)) totals)
      (let ((paths (agent-diff--agent-paths)))
        (setq agent-diff--head-files
              (seq-filter (lambda (f) (gethash (plist-get f :path) paths))
                          (agent-diff-parse head-diff))))
      (let ((now (agent-diff--tally agent-diff--head-files
                                    (agent-diff--reviews-of agent-diff--root))))
        (unless (equal now agent-diff--unreviewed)
          (setq agent-diff--unreviewed now)
          (run-hooks 'agent-diff-totals-changed-hook)))
      (dolist (line (split-string output "\n" t))
        (pcase (split-string line "\t")
          (`(,name ,added ,removed . ,path)
           (push (list (string-join path "\t")
                       (string-to-number added) (string-to-number removed))
                 (gethash name rows)))))
      (dolist (sid (agent-diff--track-agents))
        (let* ((a (agent-diff--agent sid))
               (edits (plist-get a :edits))
               (paths-since (lambda (since)
                              (let (paths)
                                (maphash (lambda (p at) (when (>= at (or since 0)) (push p paths)))
                                         edits)
                                paths))))
          (push (list :sid sid :name (plist-get a :name) :pane (plist-get a :pane)
                      :root agent-diff--root :at (agent-diff--last-active a)
                      :session-at (plist-get a :session-at)
                      :turn (and (plist-get a :turn-tree)
                                 (agent-diff--sum (gethash (concat "turn:" sid) rows)
                                                  (funcall paths-since (plist-get a :turn-at))))
                      :session (and (plist-get a :session-tree)
                                    (agent-diff--sum (gethash (concat "session:" sid) rows)
                                                     (funcall paths-since (plist-get a :session-at)))))
                totals)))
      (unless (equal totals agent-diff--agent-totals)
        (setq agent-diff--agent-totals totals)
        (agent-diff--index-panes)
        (run-hooks 'agent-diff-totals-changed-hook)))))

(defun agent-diff--changed-p (entry)
  "Return non-nil when the totals ENTRY count a line changed.
In the turn or the session: a repository where a command only touched
files, or whose changes went back as they were, counts none."
  (seq-some (lambda (key)
              (when-let* ((counts (plist-get entry key)))
                (< 0 (+ (nth 0 counts) (nth 1 counts)))))
            '(:turn :session)))

(defun agent-diff--repository-order (entries)
  "Return ENTRIES, one agent's totals in some repositories, in a fixed order.
The repository its session began in first, then by when it began working
in each: no matter which it changed last, they keep their places.  The
others are left out where nothing is changed (`agent-diff--changed-p'):
a command that rewrote a checkout, such as a pull, is no work to review."
  (let ((sorted (sort (copy-sequence entries)
                      (lambda (a b)
                        (let ((x (or (plist-get a :session-at) most-positive-fixnum))
                              (y (or (plist-get b :session-at) most-positive-fixnum)))
                          (if (/= x y) (< x y)
                            (string< (plist-get a :root) (plist-get b :root))))))))
    (and sorted (cons (car sorted) (seq-filter #'agent-diff--changed-p (cdr sorted))))))

(defun agent-diff-agent-repositories (sid)
  "Return the totals of agent SID in each repository it changed.
A list of plists, as `agent-diff-agent-totals' describes, the
repository its session began in first."
  (agent-diff--repository-order
   (seq-filter (lambda (e) (equal (plist-get e :sid) sid)) (agent-diff-agent-totals))))

(defun agent-diff--index-panes ()
  "Rebuild `agent-diff--pane-totals' from every tracker."
  (clrhash agent-diff--pane-totals)
  (let ((all (agent-diff-agent-totals)))
    (dolist (entry all)
      (when-let* ((pane (plist-get entry :pane)))
        ;; Newest first: a pane's newest agent wins, with each repository
        ;; it changed.
        (unless (gethash pane agent-diff--pane-totals)
          (let ((sid (plist-get entry :sid)))
            (puthash pane
                     (agent-diff--repository-order
                      (seq-filter (lambda (e) (equal (plist-get e :sid) sid)) all))
                     agent-diff--pane-totals)))))))

(defun agent-diff-agent-totals ()
  "Return the totals of every agent tracked, the latest active first.
Each is a plist: :sid, :name, :pane, :root, :at (when it was last
active), and :turn and :session, each (ADDED REMOVED FILES) or nil when
that snapshot is missing.  They count the lines changed since the turn
or the session began, in the files the agent edited since then."
  (let (all)
    (maphash (lambda (_key buffer)
               (when (buffer-live-p buffer)
                 (setq all (append (buffer-local-value 'agent-diff--agent-totals buffer) all))))
             agent-diff--trackers)
    (sort all (lambda (a b) (> (plist-get a :at) (plist-get b :at))))))

(defun agent-diff-pane-totals (pane)
  "Return the totals of the agent that worked last in tmux PANE, or nil.
A plist, as `agent-diff-agent-totals' describes: of the repository its
session began in, when it changed more than one (see
`agent-diff-pane-repositories')."
  (car (gethash pane agent-diff--pane-totals)))

(defun agent-diff-pane-repositories (pane)
  "Return the totals of the agent that worked last in tmux PANE, by repository.
A list of plists, as `agent-diff-agent-totals' describes, the
repository its session began in first; nil when it changed nothing."
  (gethash pane agent-diff--pane-totals))

(defun agent-diff-agent-buffer (root sid &optional baseline)
  "Return the diff buffer of ROOT with agent SID active, against BASELINE.
BASELINE is `head', `turn' or `session'; the turn when nil, or HEAD if
the agent has no snapshot of it.  It is not shown."
  (let ((buffer (agent-diff-buffer root)))
    (with-current-buffer buffer
      (agent-diff--read-log)
      (setq agent-diff--pinned (and (agent-diff--agent sid) sid))
      (let ((baseline (or baseline 'turn)))
        (setq agent-diff--baseline (if (agent-diff--base-tree baseline) baseline 'head)
              agent-diff--seen nil
              agent-diff--seen-lines nil))
      (agent-diff-refresh))
    buffer))

(defun agent-diff-show-agent (root sid &optional baseline)
  "Show the diff of ROOT with agent SID active, against BASELINE.
As `agent-diff-agent-buffer', which see."
  (let ((buffer (agent-diff-agent-buffer root sid baseline)))
    (pop-to-buffer buffer)
    buffer))

(defun agent-diff--repositories ()
  "Return the totals of this buffer's active agent in each repository it changed.
Nil unless it changed more than one."
  (when-let* ((sid (agent-diff--active))
              (all (agent-diff-agent-repositories sid))
              ((cdr all)))
    all))

(defun agent-diff-header-repositories ()
  "Return the repositories of the active agent, for a header line.
Nil unless it changed more than one.  Else a list of plists: :root,
:name, :shown (non-nil for this buffer's), and :turn and :session, each
\(ADDED REMOVED FILES) or nil."
  (mapcar (lambda (e)
            (list :root (plist-get e :root)
                  :name (file-name-nondirectory (directory-file-name (plist-get e :root)))
                  :shown (equal (plist-get e :root) agent-diff--root)
                  :turn (plist-get e :turn)
                  :session (plist-get e :session)))
          (agent-diff--repositories)))

(defun agent-diff-show-repository (root)
  "Show the diff of ROOT in this window, as this one: same agent and baseline."
  (let ((sid (agent-diff--active))
        (baseline agent-diff--baseline))
    (switch-to-buffer (agent-diff-agent-buffer root sid baseline) nil t)))

(defun agent-diff-other-repository ()
  "Show the next repository the active agent changed, in this window.
An agent can change more than one; the header line lists them."
  (interactive)
  (let* ((roots (mapcar (lambda (e) (plist-get e :root)) (agent-diff--repositories)))
         (next (cadr (member agent-diff--root roots))))
    (if (null roots)
        (message "The active agent changed no other repository")
      (agent-diff-show-repository (or next (car roots))))))

;;;###autoload
(define-minor-mode agent-diff-track-mode
  "Count what every agent changed, for the sidebar and the tab bar.
It follows the edit logs in `agent-diff-log-directory', of the logs
changed in the last `agent-diff-track-days' days and of any that
changes, without a diff buffer."
  :global t
  :group 'agent-diff
  (if agent-diff-track-mode
      (progn
        (agent-diff--watch-log)
        (let ((since (- (float-time) (* 86400 agent-diff-track-days))))
          (dolist (file (directory-files agent-diff-log-directory t "\\.jsonl\\'"))
            (when (> (float-time (file-attribute-modification-time (file-attributes file))) since)
              (agent-diff--track-log file)))))
    (maphash (lambda (_key buffer) (when (buffer-live-p buffer) (kill-buffer buffer)))
             agent-diff--trackers)
    (clrhash agent-diff--trackers)
    (clrhash agent-diff--pane-totals)
    (unless (agent-diff--buffers)
      (agent-diff--stop-log-watch))
    (run-hooks 'agent-diff-totals-changed-hook)))

;;;; Commands

(defun agent-diff--file-at-point ()
  "Return the file plist whose section point is in, or nil."
  (when-let* ((heading (agent-diff--heading-at (point))))
    (agent-diff--file-named (car heading))))

(defun agent-diff--goto-heading (path)
  "Put point on the heading of the file at PATH."
  (when-let* ((heading (assoc path (agent-diff--headings))))
    (goto-char (nth 1 heading))))

(defun agent-diff-toggle-file ()
  "Fold or unfold the file at point."
  (interactive)
  (let* ((file (or (agent-diff--file-at-point) (user-error "Not in a file's diff")))
         (path (plist-get file :path)))
    (if (agent-diff--folded-p file)
        (progn (setq agent-diff--collapsed (delete path agent-diff--collapsed))
               (when (agent-diff--fold-reason file) (push path agent-diff--expanded)))
      (setq agent-diff--expanded (delete path agent-diff--expanded))
      (unless (agent-diff--fold-reason file) (push path agent-diff--collapsed)))
    (agent-diff--render agent-diff--all)
    (agent-diff--goto-heading path)))

(defun agent-diff-toggle ()
  "Fold or unfold what point is on: a hunk, or on a heading its file."
  (interactive)
  (if-let* ((hunk (seq-find (lambda (h) (and (>= (point) (nth 1 h)) (< (point) (nth 2 h))))
                            (agent-diff--buffer-hunks))))
      (progn
        (unless agent-diff--hidden
          (setq agent-diff--hidden (make-hash-table :test #'equal)))
        (if (gethash (car hunk) agent-diff--hidden)
            (remhash (car hunk) agent-diff--hidden)
          (puthash (car hunk) t agent-diff--hidden))
        (agent-diff--render agent-diff--all)
        ;; Nothing above it changed: its @@ line is where it was.
        (goto-char (nth 1 hunk)))
    (agent-diff-toggle-file)))

;;;; Moving, and folding by level

(defun agent-diff-next-hunk ()
  "Go to the next hunk."
  (interactive)
  (if (save-excursion (end-of-line) (re-search-forward "^@@" nil t))
      (progn (end-of-line) (re-search-forward "^@@") (beginning-of-line))
    (user-error "No more hunks")))

(defun agent-diff-previous-hunk ()
  "Go to the previous hunk."
  (interactive)
  (beginning-of-line)
  (unless (re-search-backward "^@@" nil t)
    (user-error "No hunk before this")))

(defun agent-diff-next-file ()
  "Go to the next file's heading."
  (interactive)
  (let ((here (line-beginning-position)))
    (goto-char (or (seq-find (lambda (pos) (> pos here))
                             (mapcar #'cadr (agent-diff--headings)))
                   (user-error "No more files")))))

(defun agent-diff-previous-file ()
  "Go to this file's heading, or to the previous file's."
  (interactive)
  (let ((here (line-beginning-position)))
    (goto-char (or (car (last (seq-filter (lambda (pos) (< pos here))
                                          (mapcar #'cadr (agent-diff--headings)))))
                   (user-error "No file before this")))))

(defun agent-diff-goto-source ()
  "Visit the source line at point, in another window."
  (interactive)
  (let* ((heading (or (agent-diff--heading-at (point)) (user-error "Not on a file")))
         (file (expand-file-name (car heading) agent-diff--root))
         (line (save-excursion
                 (let ((here (line-beginning-position)))
                   (end-of-line)
                   (if (not (re-search-backward "^@@ -[0-9,]+ \\+\\([0-9]+\\)" (nth 1 heading) t))
                       1
                     (let ((n (string-to-number (match-string 1))))
                       (forward-line 1)
                       (while (< (point) here)
                         (unless (eq (char-after) ?-) (cl-incf n))
                         (forward-line 1))
                       n))))))
    (unless (file-exists-p file) (user-error "%s is deleted" (car heading)))
    (pop-to-buffer (find-file-noselect file) t)
    (goto-char (point-min))
    (forward-line (1- line))))

(defun agent-diff--level ()
  "Return the level the buffer is folded to: 1, 2 or 3, or nil if mixed."
  (cond ((and agent-diff--all (seq-every-p #'agent-diff--folded-p agent-diff--all)) 1)
        ((and (seq-some #'agent-diff--folded-p agent-diff--all)) nil)
        ((and agent-diff--hidden (> (hash-table-count agent-diff--hidden) 0)) 2)
        (t 3)))

(defun agent-diff-show-level (level)
  "Fold the whole buffer to LEVEL, as Magit does.
1: one heading per file.  2: the files and their hunks' @@ lines.
3: everything, big and generated files too."
  (interactive "nLevel (1 files, 2 hunks, 3 all): ")
  (let ((paths (mapcar (lambda (f) (plist-get f :path)) agent-diff--all))
        (here (agent-diff--heading-at (point))))
    (unless agent-diff--hidden
      (setq agent-diff--hidden (make-hash-table :test #'equal)))
    (clrhash agent-diff--hidden)
    (pcase level
      (1 (setq agent-diff--collapsed paths))
      (2 (setq agent-diff--collapsed nil
               agent-diff--expanded paths)
         (dolist (file agent-diff--all)
           (dolist (key (agent-diff--file-keys file)) (puthash key t agent-diff--hidden))))
      (_ (setq agent-diff--collapsed nil
               agent-diff--expanded paths)))
    (agent-diff--render agent-diff--all)
    ;; Stay with the file point was in.
    (when here (agent-diff--goto-heading (car here)))))

(defun agent-diff-show-level-1 () "Show one heading per file." (interactive) (agent-diff-show-level 1))
(defun agent-diff-show-level-2 () "Show the files and their hunks' @@ lines." (interactive) (agent-diff-show-level 2))
(defun agent-diff-show-level-3 () "Show everything." (interactive) (agent-diff-show-level 3))

(defun agent-diff-cycle-levels ()
  "Fold the whole buffer to the next level: files, hunks, everything."
  (interactive)
  (let ((next (pcase (agent-diff--level) (1 2) (2 3) (_ 1))))
    (agent-diff-show-level next)
    (message "Level %d: %s" next (pcase next (1 "files") (2 "files and hunks") (_ "everything")))))

(defun agent-diff-set-baseline (baseline)
  "Show the diff against BASELINE, one of `agent-diff-baselines'."
  (interactive
   (list (intern (completing-read "Diff against: " (mapcar #'symbol-name agent-diff-baselines)
                                  nil t))))
  (unless (agent-diff--base-tree baseline)
    (user-error "Nothing to compare with for %s" (agent-diff--baseline-label baseline)))
  (setq agent-diff--baseline baseline
        agent-diff--seen nil
        agent-diff--seen-lines nil)
  (agent-diff-refresh))

(defvar-local agent-diff--fetch nil
  "The `git fetch' of `agent-diff-fetch-main' while it runs.")

(defun agent-diff-fetch-main ()
  "Fetch the main branch from its remote, then diff again.
The main baseline is where this branch left the main branch as git
last saw it, so a merge request merged since still shows here until
then.  Only that branch is fetched, in the background; git is told
not to ask for a password, so one it would need is an error instead.
A local main branch (`agent-diff-main-branch') has nothing to fetch:
pull it."
  (interactive)
  (let* ((buffer (current-buffer))
         (main agent-diff--main)
         (default-directory agent-diff--root)
         (remotes (ignore-errors (process-lines agent-diff-git-program "remote")))
         (remote (and (stringp main)
                      (seq-find (lambda (r) (string-prefix-p (concat r "/") main))
                                remotes))))
    (cond
     ((process-live-p agent-diff--fetch) (user-error "Already fetching"))
     ((not (stringp main)) (user-error "No main branch found to fetch"))
     ((not remote) (user-error "%s is a local branch: pull it to bring it up to date" main)))
    (let* ((branch (substring main (1+ (length remote))))
           (before (ignore-errors (car (process-lines agent-diff-git-program
                                                      "rev-parse" main))))
           (errors (generate-new-buffer " *agent-diff-fetch*" t))
           (process-environment (cons "GIT_TERMINAL_PROMPT=0" process-environment)))
      (message "Fetching %s..." main)
      (setq agent-diff--fetch
            (make-process
             :name "agent-diff-fetch"
             :buffer errors
             :command (list agent-diff-git-program "fetch" "--quiet" remote branch)
             :connection-type 'pipe
             :noquery t
             :sentinel
             (lambda (process _event)
               (unless (process-live-p process)
                 (let ((out (with-current-buffer errors (string-trim (buffer-string)))))
                   (kill-buffer errors)
                   (if (/= (process-exit-status process) 0)
                       (message "Fetching %s failed: %s" main out)
                     (when (buffer-live-p buffer)
                       (with-current-buffer buffer
                         (let* ((default-directory agent-diff--root)
                                (after (ignore-errors
                                         (car (process-lines agent-diff-git-program
                                                             "rev-parse" main))))
                                (merged (and after
                                             (eql 0 (call-process agent-diff-git-program
                                                                  nil nil nil "merge-base"
                                                                  "--is-ancestor" "HEAD" main)))))
                           (message "%s" (cond ((equal before after)
                                                (format "%s was up to date" main))
                                               (merged
                                                (format "Fetched %s: this branch is in it" main))
                                               (t
                                                (format "Fetched %s: this branch is not in \
it, or went in squashed" main))))
                           (agent-diff-refresh))))))))))
      (process-put agent-diff--fetch 'agent-diff-buffer buffer))))

(defun agent-diff-cycle-baseline ()
  "Show the next baseline: HEAD, the turn, the session, then the main branch.
Those with nothing to compare with are passed over."
  (interactive)
  (let* ((after (cdr (memq agent-diff--baseline agent-diff-baselines)))
         (next (or (seq-find #'agent-diff--base-tree after) 'head))
         (skipped (seq-take-while (lambda (b) (not (eq b next))) after)))
    (when skipped
      (message "Nothing to compare with for %s"
               (mapconcat #'agent-diff--baseline-label skipped ", ")))
    (agent-diff-set-baseline next)))

(defun agent-diff-pick-agent ()
  "Pick the active agent, or go back to following the last one to edit."
  (interactive)
  (let* ((follow "Follow the last agent to edit")
         (choices (let (out)
                    (when agent-diff--agents
                      (maphash (lambda (sid _a)
                                 (unless (string-empty-p sid)
                                   (push (cons (format "%s  (%s)" (agent-diff--agent-label sid)
                                                       (substring sid 0 (min 8 (length sid))))
                                               sid)
                                         out)))
                               agent-diff--agents))
                    out))
         (pick (completing-read "Agent: " (cons follow (mapcar #'car choices)) nil t)))
    (setq agent-diff--pinned (cdr (assoc pick choices))
          agent-diff--seen nil
          agent-diff--seen-lines nil)
    (agent-diff-refresh)))

(defun agent-diff-only-agent ()
  "Show only the active agent's files, or every file again."
  (interactive)
  (unless (or agent-diff--only (agent-diff--active))
    (user-error "No agent has edited this repository"))
  (setq agent-diff--only (not agent-diff--only))
  (agent-diff--render agent-diff--all))

;;;; Staging, committing, reverting

(defun agent-diff--hunks (text)
  "Split the diff TEXT of one file: return (HEADER . HUNKS), strings."
  (let ((parts (split-string text "^@@" )))
    ;; split-string drops the separator: put it back on each hunk.
    (cons (car parts) (mapcar (lambda (h) (concat "@@" h)) (cdr parts)))))

(defun agent-diff--hunk-at-point ()
  "Return (FILE . PATCH): the file at point and the patch of its hunk at point."
  (let ((file (or (agent-diff--file-at-point) (user-error "Not on a file's diff"))))
    (when (agent-diff--folded-p file)
      (user-error "The file is folded: TAB shows its hunks"))
    (let ((n (save-excursion
               (end-of-line)
               (let ((top (nth 1 (agent-diff--heading-at (point))))
                     (count 0))
                 (unless (re-search-backward "^@@" top t)
                   (user-error "Not on a hunk"))
                 (while (re-search-backward "^@@" top t) (cl-incf count))
                 count)))
          (parts (agent-diff--hunks (plist-get file :text))))
      (unless (nth (1+ n) parts)
        (user-error "The diff changed: try again"))
      (cons file (concat (car parts) (nth (1+ n) parts))))))

(defun agent-diff--git (input &rest args)
  "Run git with ARGS at the root, INPUT on stdin if non-nil.
Signal an error with git's message if it fails."
  (let ((default-directory agent-diff--root))
    (with-temp-buffer
      (let ((status (if input
                        (progn (insert input)
                               (apply #'call-process-region (point-min) (point-max)
                                      agent-diff-git-program t t nil args))
                      (apply #'call-process agent-diff-git-program nil t nil args))))
        (unless (eql status 0)
          (user-error "git %s: %s" (car args)
                      (string-trim (replace-regexp-in-string "^error: " "" (buffer-string)))))))))

(defun agent-diff--apply (patch &rest args)
  "Apply PATCH with git apply ARGS, then refresh."
  (apply #'agent-diff--git patch "apply" "--whitespace=nowarn" (append args '("-")))
  (agent-diff-refresh))

(defun agent-diff--file-paths (file)
  "Return the paths FILE's diff touches: its path, and where it was renamed from."
  (let ((text (plist-get file :text)))
    (delete-dups
     (delq nil (list (plist-get file :path)
                     (and (string-match "^rename from \\(.*\\)$" text)
                          (match-string 1 text)))))))

(defun agent-diff-stage ()
  "Stage the hunk at point."
  (interactive)
  (agent-diff--apply (cdr (agent-diff--hunk-at-point)) "--cached"))

(defun agent-diff-unstage ()
  "Unstage the hunk at point."
  (interactive)
  (agent-diff--apply (cdr (agent-diff--hunk-at-point)) "--cached" "--reverse"))

(defun agent-diff-stage-file ()
  "Stage the whole file at point, as it is in the working tree."
  (interactive)
  (let ((file (or (agent-diff--file-at-point) (user-error "Not on a file's diff"))))
    (apply #'agent-diff--git nil "add" "-A" "--" (agent-diff--file-paths file))
    (agent-diff-refresh)))

(defun agent-diff-unstage-file ()
  "Unstage the whole file at point."
  (interactive)
  (let ((file (or (agent-diff--file-at-point) (user-error "Not on a file's diff")))
        (default-directory agent-diff--root))
    (if (eql 0 (call-process agent-diff-git-program nil nil nil "rev-parse" "-q" "--verify" "HEAD"))
        (apply #'agent-diff--git nil "reset" "-q" "HEAD" "--" (agent-diff--file-paths file))
      (apply #'agent-diff--git nil "rm" "-q" "--cached" "--ignore-unmatch" "--"
             (agent-diff--file-paths file)))
    (agent-diff-refresh)))

(defun agent-diff-revert ()
  "Revert the hunk at point in the working tree, after asking."
  (interactive)
  (pcase-let ((`(,file . ,patch) (agent-diff--hunk-at-point)))
    (when (y-or-n-p (format "Revert this hunk of %s%s? "
                            (plist-get file :path)
                            (if (string-match-p "^new file mode" patch)
                                " (it deletes the file)" "")))
      (agent-diff--apply patch "--reverse"))))

(defun agent-diff-commit ()
  "Commit what is staged: with Magit when it is there."
  (interactive)
  (let ((default-directory agent-diff--root))
    (when (eql 0 (call-process agent-diff-git-program nil nil nil "diff" "--cached" "--quiet"))
      (user-error "Nothing is staged: %s stages the hunk at point, %s the file"
                  (substitute-command-keys "\\[agent-diff-stage]")
                  (substitute-command-keys "\\[agent-diff-stage-file]")))
    (if (fboundp 'magit-commit-create)
        (magit-commit-create)
      (let ((message (read-string "Commit message: ")))
        (when (string-blank-p message) (user-error "Empty message: not committed"))
        (agent-diff--git nil "commit" "-q" "-m" message)
        (agent-diff-refresh)
        (message "Committed")))))

(defun agent-diff-quit ()
  "Bury the diff buffer."
  (interactive)
  (quit-window))

(defvar-keymap agent-diff-mode-map
  :doc "Keymap of `agent-diff-mode'."
  :parent diff-mode-shared-map
  "TAB" #'agent-diff-toggle
  "<tab>" #'agent-diff-toggle
  "<backtab>" #'agent-diff-cycle-levels
  "1" #'agent-diff-show-level-1
  "2" #'agent-diff-show-level-2
  "3" #'agent-diff-show-level-3
  "n" #'agent-diff-next-hunk
  "p" #'agent-diff-previous-hunk
  "N" #'agent-diff-next-file
  "P" #'agent-diff-previous-file
  "g" #'agent-diff-refresh
  "b" #'agent-diff-cycle-baseline
  "F" #'agent-diff-fetch-main
  "a" #'agent-diff-pick-agent
  "A" #'agent-diff-only-agent
  "s" #'agent-diff-stage
  "S" #'agent-diff-stage-file
  "u" #'agent-diff-unstage
  "U" #'agent-diff-unstage-file
  "x" #'agent-diff-revert
  "c" #'agent-diff-commit
  "f" #'agent-diff-follow-mode
  "t" #'agent-diff-toggle-syntax
  "r" #'agent-diff-toggle-reviewed
  "R" #'agent-diff-toggle-reviewed-file
  "o" #'agent-diff-other-repository
  "q" #'agent-diff-quit
  "RET" #'agent-diff-goto-source)

(define-derived-mode agent-diff-mode diff-mode "Agent-Diff"
  "A live diff of a repository against HEAD; see `agent-diff'.

\\{agent-diff-mode-map}"
  (setq-local buffer-read-only t
              diff-default-read-only t
              header-line-format agent-diff-header-format
              diff-font-lock-syntax nil ; see `agent-diff--font-lock-syntax'
              truncate-lines t)
  (font-lock-add-keywords nil '((agent-diff--font-lock-syntax)) 'append)
  (add-hook 'kill-buffer-hook #'agent-diff--stop nil t))

(defun agent-diff-buffer-name (root)
  "Return the name of the diff buffer of ROOT.
Its directory's name; with the directory above it too, \"*diff:
sources/tmuxel*\", when a diff buffer of another repository of that
name is open, and that one is renamed so as well."
  (let* ((dir (directory-file-name root))
         (name (file-name-nondirectory dir))
         (long (lambda (dir)
                 (format "*diff: %s*"
                         (file-name-concat
                          (file-name-nondirectory
                           (directory-file-name (file-name-directory dir)))
                          (file-name-nondirectory dir)))))
         (twins (seq-filter
                 (lambda (b)
                   (let ((other (buffer-local-value 'agent-diff--root b)))
                     (and other
                          (not (equal (file-name-as-directory other)
                                      (file-name-as-directory dir)))
                          (equal (file-name-nondirectory (directory-file-name other))
                                 name))))
                 (agent-diff--buffers))))
    (dolist (b twins)
      (with-current-buffer b
        (rename-buffer (funcall long (directory-file-name agent-diff--root)) t)))
    (if twins (funcall long dir) (format "*diff: %s*" name))))

(defun agent-diff-buffer (root)
  "Return the diff buffer of repository ROOT, made if need be."
  (let* ((root (file-name-as-directory (expand-file-name root)))
         ;; Diff buffers only: the trackers of `agent-diff-track-mode'
         ;; hold a root too.
         (buffer (seq-find (lambda (b)
                             (equal (buffer-local-value 'agent-diff--root b) root))
                           (agent-diff--buffers))))
    (or buffer
        (with-current-buffer (generate-new-buffer (agent-diff-buffer-name root))
          (agent-diff-mode)
          (setq agent-diff--root root
                default-directory root
                agent-diff--key (file-name-base (agent-diff-log-file root))
                agent-diff--reviewed (agent-diff--reviews-of root))
          (agent-diff-refresh)
          (agent-diff--watch)
          (agent-diff--watch-log)
          (current-buffer)))))

;;;###autoload
(defun agent-diff (&optional dir)
  "Show the live diff of the repository holding DIR against HEAD.
DIR is `default-directory' by default."
  (interactive)
  (let ((root (or (agent-diff-root dir) (user-error "Not in a git repository"))))
    (pop-to-buffer (agent-diff-buffer root))))

(provide 'agent-diff)

;;; agent-diff.el ends here
