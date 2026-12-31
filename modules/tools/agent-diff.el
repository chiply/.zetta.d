;;; agent-diff.el --- A live diff of a repository while agents write code -*- lexical-binding: t; -*-

;; The manual: source/zettapkg/agent-diff/README.md.

;; Thin wrapper around the in-tree `agent-diff' package (under
;; `source/zettapkg/agent-diff').  `, g a' shows the current
;; repository's changes against HEAD, untracked files included, in a
;; buffer that updates in place without moving your view: the header
;; line counts lines added and removed.
;;
;; It updates itself: fswatch (Brewfile) watches the repository, and
;; Claude Code's PostToolUse hook ~/.claude/agent-diff-hook.sh (wired
;; by .files' install_claude_hooks.sh) logs each file an agent edits,
;; with its tools or through a shell command (compared against a
;; snapshot taken before the command), to
;; ~/.local/state/agent-diff/, which is watched too.  A diff buffer that
;; is off screen catches up when it is shown again.
;;
;; Baselines: HEAD (default), the active agent's turn (since your last
;; prompt to it), its session, and main (since this branch left it).
;; The header line has a row for each, with its +/-; the shown one is a
;; chip, and clicking a row shows it.  New or changed hunks flash and
;; fade; reviewed hunks are dimmed until they change.  The hook snapshots the working
;; tree at session start and at each prompt.  The active agent is the
;; last one to edit, unless picked; file headings name who edited them;
;; the three latest edits are listed at the top.
;;
;; Keys in the diff buffer (Evil normal state too):
;;   n / p  next / previous hunk      N / P  next / previous file
;;   RET    the source line           TAB    fold the hunk, or on a heading the file
;;   S-TAB  cycle levels: files → hunks → all;  z1 z2 z3 (1 2 3 outside
;;          Evil) pick one; za, zM, zR fold as Evil does
;;   b      next baseline              a      pick the active agent
;;   A      only the active agent's files
;;   s / S  stage hunk / file          u / U  unstage hunk / file
;;   x      revert hunk (asks)         c      commit what is staged (Magit)
;;   r / R  hunk / file reviewed       f      follow the newest change
;;   t      syntax highlighting on/off   o      the agent's next repository
;;   gr     refresh                    q      bury

;; Totals: `agent-diff-track-mode' counts what each agent changed this
;; turn and session.  The tmuxel sidebar shows them on agent rows (= on
;; one opens its diff, against its turn; C-RET opens its terminal with
;; the diff in a sidebar beside it; an agent in more than one repository
;; has its repositories named on its row, and a diff for each as tabs of
;; the one window: C-TAB, or o, goes to the next), and the tab bar sums the turn
;; (`zetta-tab-bar-svg--agent-diff' in line-utils.el).  Neutral faces:
;; chrome encodes prominence, not red and green.
;; Review: marks are kept, the tab bar counts what agents changed that
;; is not marked, and Magit asks before committing it (see "Review").
;; Errors: each file's heading counts its errors and warnings, from
;; lsp-mode, flycheck or flymake (see "Errors in the files agents
;; changed" below).

(use-package agent-diff
  :ensure nil
  :load-path "source/zettapkg/agent-diff"
  :commands (agent-diff agent-diff-buffer agent-diff-show-agent agent-diff-track-mode)
  :init
  (unless noninteractive
    ;; Off the startup path: it starts one fswatch and reads the logs.
    (run-with-idle-timer 3 nil (lambda () (agent-diff-track-mode 1))))
  :general
  (:keymaps 'menu-vc-map
   "a" '(agent-diff :which-key "live diff"))
  :config
  (with-eval-after-load 'evil
    (evil-define-key* '(normal motion) agent-diff-mode-map
      "n" #'agent-diff-next-hunk
      "p" #'agent-diff-previous-hunk
      "N" #'agent-diff-next-file
      "P" #'agent-diff-previous-file
      (kbd "RET") #'agent-diff-goto-source
      (kbd "<return>") #'agent-diff-goto-source
      ;; Evil's folding keys, and Magit's levels.
      "za" #'agent-diff-toggle
      "zM" #'agent-diff-show-level-1
      "zR" #'agent-diff-show-level-3
      "z1" #'agent-diff-show-level-1
      "z2" #'agent-diff-show-level-2
      "z3" #'agent-diff-show-level-3
      (kbd "TAB") #'agent-diff-toggle
      (kbd "<tab>") #'agent-diff-toggle
      (kbd "<backtab>") #'agent-diff-cycle-levels
      "gr" #'agent-diff-refresh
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
      "q" #'agent-diff-quit)))

;;; The header line: a row for each baseline, then one of notes

(defvar zetta-header-line-svg-font-size)
(defvar zetta-header-line-svg-line-pad)
(defvar zetta-header-line-svg-background)
(defvar zetta-header-line-svg-pad)
(defvar zetta-header-line-svg-pad-y)
(defvar zetta-header-line-svg-margin-y)
(defvar zetta-header-line-svg-right-margin)
(defvar zetta-header-line-svg-char-advance-ratio)
(defvar agent-diff-header-format)
(declare-function agent-diff--header "agent-diff")
(declare-function agent-diff-color "agent-diff")
(declare-function agent-diff-header-baselines "agent-diff")
(declare-function agent-diff-header-notes "agent-diff")
(declare-function agent-diff-set-baseline "agent-diff")
(declare-function svg-line-define "svg-line")
(declare-function svg-line-seg "svg-line")
(declare-function svg-line--render-zetta-agent-diff-header "svg-line")
(declare-function zetta-readable-on "line-utils")
(declare-function zetta-svg-line-font-for "line-utils")

(defun zetta-agent-diff--header-baseline (b widths)
  "Return the segments of baseline B, as `agent-diff-header-baselines' has it.
WIDTHS are those of the label, added and removed columns."
  (pcase-let* ((`(,label-w ,added-w ,removed-w) widths)
               (baseline (plist-get b :baseline))
               (shown (plist-get b :shown))
               (files (plist-get b :files))
               (quiet (or (bound-and-true-p brushup-fg-5) "#808080"))
               (chip (or (bound-and-true-p brushup-fg) "#202020"))
               (buffer (current-buffer))
               (show (lambda ()
                       (interactive)
                       (with-current-buffer buffer (agent-diff-set-baseline baseline))))
               (seg (lambda (key text &rest plist)
                      (apply #'svg-line-seg text :id (list key baseline buffer)
                             :help (plist-get b :help) :action show
                             :action-help "show this diff" plist)))
               (pad (lambda (text width)
                      (concat (make-string (max 0 (- width (length text))) ?\s) text))))
    (list (apply seg 'label (format " %s " (string-pad (plist-get b :label) label-w))
                 (if shown
                     (list :bg chip :color (zetta-readable-on chip) :weight "bold")
                   (list :color quiet)))
          (if (null files)
              (funcall seg 'none (concat "  " (funcall pad "—" added-w)) :color quiet)
            (svg-line-segs
             (funcall seg 'added
                      (concat "  " (funcall pad (format "+%d" (plist-get b :added)) added-w))
                      :color (or (agent-diff-color 'added 'ink) quiet))
             (funcall seg 'removed
                      (concat " " (funcall pad (format "−%d" (plist-get b :removed)) removed-w))
                      :color (or (agent-diff-color 'removed 'ink) quiet))
             (funcall seg 'files (format "  %d file%s" files (if (= files 1) "" "s"))
                      :color quiet))))))

(defun zetta-agent-diff--header-notes-row (notes)
  "Return the row of NOTES, as `agent-diff-header-notes' has them.
The active agent on the left; on the right what is wrong, else what is
folded, reviewed and followed.  No clock: the latest edits, at the top
of the buffer, have their times."
  (let* ((text (lambda (kinds)
                 (substring-no-properties
                  (mapconcat #'identity
                             (delq nil (mapcar (lambda (k) (alist-get k notes)) kinds))
                             " · "))))
         (wrong (funcall text '(error watch)))
         (agent (truncate-string-to-width (funcall text '(agent)) 36 nil nil "…"))
         (seg (lambda (key shown help color)
                (svg-line-seg shown :id (list 'note key (current-buffer))
                              :help help :color color)))
         ;; What the agent leaves of the row, in characters.
         (char (* (zetta-agent-diff--header-font-size)
                  (max 0.5 (or zetta-header-line-svg-char-advance-ratio 0.6))
                  (if (fboundp 'svg-line--text-scale) (svg-line--text-scale) 1)))
         (room (max 8 (- (floor (window-pixel-width) char) (length agent) 8)))
         (right (if (string-empty-p wrong) (funcall text '(folded reviewed follow)) wrong)))
    (cons (list (funcall seg 'agent (concat " " agent) "The active agent: a picks one"
                         (or (bound-and-true-p brushup-fg-1) "#333333"))
                ;; After the agent, where it moves nothing.
                (and (alist-get 'busy notes) " …"))
          (list (funcall seg 'state (truncate-string-to-width right room nil nil "…") right
                         (or (and (not (string-empty-p wrong)) (face-foreground 'error nil t))
                             (bound-and-true-p brushup-fg-4) "#808080"))))))

(declare-function agent-diff-header-repositories "agent-diff")
(declare-function agent-diff-show-repository "agent-diff")

(defun zetta-agent-diff--header-repositories-row (repos)
  "Return the row naming the repositories of the active agent, REPOS.
As `agent-diff-header-repositories' has them: this buffer's is a chip,
and clicking another shows it here."
  (let ((quiet (or (bound-and-true-p brushup-fg-5) "#808080"))
        (chip (or (bound-and-true-p brushup-fg) "#202020"))
        (buffer (current-buffer)))
    ;; A row is (LEFT . RIGHT), each a list of segments: the chips are one
    ;; segment, (:svg-segs ...), so LEFT is a list of it.  As LEFT itself
    ;; its keyword was drawn, as ":svg-segs".
    (list
     (list
      (apply #'svg-line-segs
             (cl-mapcar
              (lambda (r name)
                (let* ((root (plist-get r :root))
                       (counts (or (plist-get r :turn) (plist-get r :session)))
                       (text (format " %s%s " name
                                     (if (and counts (< 0 (+ (nth 0 counts) (nth 1 counts))))
                                         (format " +%d −%d" (nth 0 counts) (nth 1 counts))
                                       ""))))
                  (apply #'svg-line-seg text
                         :id (list 'repo root buffer)
                         :help (format "%s (o: the next one)" root)
                         :action (lambda ()
                                   (interactive)
                                   (with-current-buffer buffer
                                     (agent-diff-show-repository root)))
                         :action-help "show this repository's diff"
                         (if (plist-get r :shown)
                             (list :bg chip :color (zetta-readable-on chip) :weight "bold")
                           (list :color quiet)))))
              repos (zetta-agent-diff--repo-names repos)))))))

(defun zetta-agent-diff--header-lines ()
  "Return the rows of a diff's header line: (LEFT . RIGHT) each.
The repositories of the active agent when it changed more than one, one
row for each baseline, then one for what holds whichever is shown."
  (let* ((repos (agent-diff-header-repositories))
         (baselines (agent-diff-header-baselines))
         (width (lambda (f) (apply #'max 1 (mapcar (lambda (b) (length (funcall f b))) baselines))))
         (widths (list (funcall width (lambda (b) (plist-get b :label)))
                       (funcall width (lambda (b) (format "+%d" (or (plist-get b :added) 0))))
                       (funcall width (lambda (b) (format "−%d" (or (plist-get b :removed) 0)))))))
    (append (and repos (list (zetta-agent-diff--header-repositories-row repos)))
            (mapcar (lambda (b) (list (zetta-agent-diff--header-baseline b widths)))
                    baselines)
            (list (zetta-agent-diff--header-notes-row (agent-diff-header-notes))))))

(defun zetta-agent-diff--header-font-size ()
  "Return the size of the diff header's text: a little under the header line's.
It has five rows where that has two, and a sidebar's width."
  (max 8 (- (or (bound-and-true-p zetta-header-line-svg-font-size) 15) 2)))

(with-eval-after-load 'svg-line
  (svg-line-define 'zetta-agent-diff-header
    :target 'header-line
    :layout 'lines
    :width 'window
    :content #'zetta-agent-diff--header-lines
    :font (lambda () (zetta-svg-line-font-for :header-line))
    :font-size #'zetta-agent-diff--header-font-size
    :line-pad (lambda () zetta-header-line-svg-line-pad)
    :background (lambda () zetta-header-line-svg-background)
    :pad (lambda () zetta-header-line-svg-pad)
    :pad-y (lambda () zetta-header-line-svg-pad-y)
    :margin-y (lambda () zetta-header-line-svg-margin-y)
    :right-margin (lambda () zetta-header-line-svg-right-margin)
    :char-advance-ratio (lambda () zetta-header-line-svg-char-advance-ratio)
    :foreground (lambda () (or (bound-and-true-p brushup-fg-3)
                               (face-foreground 'default nil t) "#cccccc"))))

(defun zetta-agent-diff--header ()
  "Return a diff's header line: the SVG one where images can be shown."
  (if (and (display-graphic-p)
           (fboundp 'svg-line--render-zetta-agent-diff-header)
           (boundp 'zetta-header-line-svg-char-advance-ratio))
      (svg-line--render-zetta-agent-diff-header)
    (agent-diff--header)))

(setq agent-diff-header-format '(:eval (zetta-agent-diff--header)))

;;; The sidebar and the tab bar

(defvar tmuxel-sidebar--snap)
(defvar tmuxel-sidebar-mode-map)
(declare-function tmuxel-pane-id "tmuxel-tmux")
(declare-function tmuxel-pane-agent "tmuxel-tmux")
(declare-function tmuxel-snapshot "tmuxel-tmux")
(declare-function tmuxel-action-open "tmuxel-actions")
(declare-function tmuxel-actions-add "tmuxel-actions")
(declare-function tmuxel-pane-path "tmuxel-tmux")
(declare-function tmuxel-snapshot-panes "tmuxel-tmux")
(declare-function agent-diff-pane-totals "agent-diff")
(declare-function evil-define-key* "evil-core")

(declare-function agent-diff-pane-repositories "agent-diff")

(defun zetta-agent-diff--add-counts (all key)
  "Return the sum of the KEY counts of ALL, or nil when none has them."
  (let ((counts (delq nil (mapcar (lambda (e) (plist-get e key)) all))))
    (and counts (apply #'cl-mapcar #'+ counts))))

(defun zetta-agent-diff--repo-names (repos)
  "Return names for the plists REPOS, by their :root, told apart.
A repository's directory name; where two share it, with the directory
above it too: \"tmuxel\" and \"sources/tmuxel\"."
  (let* ((dirs (mapcar (lambda (e) (directory-file-name (plist-get e :root))) repos))
         (names (mapcar #'file-name-nondirectory dirs)))
    (cl-mapcar (lambda (dir name)
                 (if (< 1 (seq-count (lambda (n) (equal n name)) names))
                     (file-name-concat
                      (file-name-nondirectory (directory-file-name (file-name-directory dir)))
                      name)
                   name))
               dirs names)))

(defun zetta-agent-diff--sidebar-totals (pane)
  "The changes of the agent in tmuxel PANE: this turn, and the session's.
Summed over the repositories it changed; the tooltip has each."
  (when-let* ((all (and (fboundp 'agent-diff-pane-repositories)
                        (agent-diff-pane-repositories (tmuxel-pane-id pane)))))
    (let* ((some (lambda (counts)
                   ;; No lines either way is nothing to show.
                   (and counts (< 0 (+ (nth 0 counts) (nth 1 counts))) counts)))
           (turn (funcall some (zetta-agent-diff--add-counts all :turn)))
           (session (funcall some (zetta-agent-diff--add-counts all :session)))
           (repo (lambda (e)
                   (file-name-nondirectory (directory-file-name (plist-get e :root))))))
      (when (or turn session)
        (propertize
         (concat (if turn (format "+%d −%d" (nth 0 turn) (nth 1 turn)) "")
                 (if (and session (not (equal session turn)))
                     (format "%sΣ +%d −%d" (if turn " " "") (nth 0 session) (nth 1 session))
                   "")
                 ;; By name: which repositories, not how many.  The one it
                 ;; began in first, as the diff's tabs have them.
                 (if (cdr all)
                     (concat " in " (string-join (zetta-agent-diff--repo-names all) ", "))
                   ""))
         'face 'tmuxel-sidebar-detail
         ;; Marked so while the diff is on screen (no bars in zetta).
         'tmuxel-companion-part t
         'help-echo
         (concat "Lines this agent changed this turn; Σ: this session"
                 (and (cdr all)
                      (mapconcat
                       (lambda (e)
                         (let ((t1 (plist-get e :turn)) (s1 (plist-get e :session)))
                           (format "\n  %s: %s%s" (funcall repo e)
                                   (if t1 (format "+%d −%d" (nth 0 t1) (nth 1 t1)) "—")
                                   (if s1 (format ", Σ +%d −%d" (nth 0 s1) (nth 1 s1)) ""))))
                       all ""))))))))

;; Agents that edited the same files lately are linked in the sidebar:
;; they may be about to clash.  From the hook's logs, one per repository.
(defvar zetta-agent-diff-shared-seconds 3600
  "How long an edit counts towards two agents sharing a file.")

(defvar zetta-agent-diff--edits (make-hash-table :test #'equal)
  "What was read from each log: FILE to (STAMP . EDITS).
EDITS are (PATH PANE START END).")

(defvar agent-diff-log-directory)

(defun zetta-agent-diff--log-edits (file)
  "Return the edits logged in FILE, read again only when it changed."
  (let* ((attrs (file-attributes file))
         (stamp (list (file-attribute-modification-time attrs) (file-attribute-size attrs)))
         (known (gethash file zetta-agent-diff--edits)))
    (if (equal (car known) stamp)
        (cdr known)
      (let (edits)
        (with-temp-buffer
          ;; The end is enough: a line is some 200 bytes.
          (insert-file-contents file nil (max 0 (- (file-attribute-size attrs) 200000))
                                (file-attribute-size attrs))
          (while (not (eobp))
            (when (looking-at-p "{\"event\":\"edit\"")
              (when-let* ((edit (ignore-errors
                                  (json-parse-buffer :object-type 'plist)))
                          (pane (plist-get edit :pane))
                          ((not (equal pane "")))
                          (end (plist-get edit :at)))
                (push (list (plist-get edit :path) pane
                            (or (plist-get edit :start)
                                ;; Before the hook logged it.
                                (if (equal (plist-get edit :tool) "Bash") (- end 600) end))
                            end)
                      edits)))
            (forward-line 1)))
        (puthash file (cons stamp edits) zetta-agent-diff--edits)
        edits))))

(defun zetta-agent-diff--shared (edits panes)
  "Return the pairs of PANES that both edited a file, by EDITS.
An edit put down to a shell command is left out when another agent
edited the file while it ran: the hook cannot tell the two apart."
  (let ((by-path (seq-group-by #'car edits)) pairs)
    (pcase-dolist (`(,_ . ,all) by-path)
      (let ((owners
             (seq-uniq
              (delq nil
                    (mapcar
                     (pcase-lambda (`(,_ ,pane ,start ,end))
                       (and (member pane panes)
                            (or (= start end)
                                (not (seq-some
                                      (pcase-lambda (`(,_ ,other ,from ,to))
                                        (and (not (equal other pane))
                                             (<= from (1+ end)) (>= to (1- start))))
                                      all)))
                            pane))
                     all)))))
        (while (cdr owners)
          (let ((one (pop owners)))
            (dolist (two owners)
              (cl-pushnew (sort (list one two) #'string<) pairs :test #'equal))))))
    pairs))

(defun zetta-agent-diff-file-links (agents)
  "Return links between the tmuxel panes AGENTS that edited the same files.
For `tmuxel-sidebar-link-functions'."
  (let ((panes (mapcar #'tmuxel-pane-id agents))
        (since (- (float-time) zetta-agent-diff-shared-seconds)))
    (when (and (cdr panes) (boundp 'agent-diff-log-directory)
               (file-directory-p agent-diff-log-directory))
      (seq-uniq
       (mapcan (lambda (file)
                 (mapcar (lambda (pair) (append pair '(files)))
                         (zetta-agent-diff--shared
                          (seq-filter (lambda (edit) (> (nth 3 edit) since))
                                      (zetta-agent-diff--log-edits file))
                          panes)))
               (directory-files agent-diff-log-directory t "\\.jsonl\\'"))))))

(declare-function agent-diff-agent-buffer "agent-diff")

(defun zetta-agent-diff-open-pane (pane)
  "Open the diff of the agent in tmux PANE, against its turn.
One for each repository it changed, as tabs of the one window, the one
it began in first.  For an agent that has edited nothing, the diff of
its pane's repository."
  (require 'agent-diff)
  (let* ((id (tmuxel-pane-id pane))
         (totals (agent-diff-pane-totals id)))
    (if totals
        (let ((sid (plist-get totals :sid)))
          (agent-diff-show-agent (plist-get totals :root) sid 'turn)
          ;; The other repositories it changed, as tabs beside it.
          (let ((first (agent-diff-buffer (plist-get totals :root))))
            (zetta-agent-diff--tabs
             (get-buffer-window first)
             (cons first (zetta-agent-diff--agent-buffers id sid)))))
      (unless (tmuxel-pane-path pane)
        (user-error "No directory known for this pane"))
      (agent-diff (tmuxel-pane-path pane)))))

(defun zetta-agent-diff-sidebar-open ()
  "Open the diff of the agent on this sidebar row, against its turn.
See `zetta-agent-diff-open-pane'."
  (interactive)
  (require 'agent-diff)
  (zetta-agent-diff-open-pane
   (or (zetta-agent-diff--row-pane) (user-error "Not on a pane or an agent"))))

(defun zetta-agent-diff--initial-scale ()
  "Start a diff two text sizes down, to fit a sidebar."
  (text-scale-set -2))
(add-hook 'agent-diff-mode-hook #'zetta-agent-diff--initial-scale)

(defun zetta-agent-diff--target-pane (target snap)
  "Return the `tmuxel-pane' tmux TARGET stands for in SNAP, or nil.
A pane itself; for a window or session, its agent's pane, else its
active one."
  (cond
   ((null target) nil)
   ((string-prefix-p "%" target)
    (seq-find (lambda (p) (equal (tmuxel-pane-id p) target))
              (tmuxel-snapshot-panes snap)))
   (t (when-let* ((window (car (tmuxel--window-of target snap)))
                  (panes (tmuxel-snapshot-window-panes
                          snap (tmuxel-window-session-id window)
                          (tmuxel-window-id window))))
        (or (seq-find (lambda (p) (agent-diff-pane-totals (tmuxel-pane-id p))) panes)
            (seq-find #'tmuxel-pane-agent panes)
            (seq-find #'tmuxel-pane-active panes)
            (car panes))))))

(defun zetta-agent-diff--row-pane ()
  "Return the `tmuxel-pane' of the sidebar row at point, or nil.
For a window or session, its agent's pane, else its active one; for a
subagent or background command, the pane of the agent it is under."
  (let ((target (get-text-property (point) 'tmuxel-target)))
    (when (and target (string-prefix-p "task:" target))
      (save-excursion
        (while (and (string-prefix-p "task:" (or target "task:"))
                    (zerop (forward-line -1)))
          (setq target (get-text-property (point) 'tmuxel-target)))))
    (zetta-agent-diff--target-pane target tmuxel-sidebar--snap)))

(defun zetta-agent-diff--tabs (window buffers)
  "Make BUFFERS the tabs of diff WINDOW, after the buffer it shows.
The tab line of a window lists the buffers it showed before, the one it
shows and the ones to come; these are put to come, in order, and other
buffers it showed before are forgotten, so its tabs are this agent's
diffs alone.
Diffs stacked below it by an older version of this, go."
  (when (window-live-p window)
    (let ((others (delq (window-buffer window) (delete-dups (copy-sequence buffers)))))
      ;; `next-buffer' goes only to buffers the window also has an entry
      ;; for, of where it was in them: one each, where the buffer is.
      (set-window-prev-buffers
       window (mapcar (lambda (b)
                        (with-current-buffer b
                          (list b (copy-marker (point-min)) (copy-marker (point)))))
                      others))
      (set-window-next-buffers window others))
    (dolist (other (window-list (window-frame window) 'no-minibuffer))
      (when (and (not (eq other window))
                 (eq (window-parameter other 'window-side) 'right)
                 (with-current-buffer (window-buffer other)
                   (derived-mode-p 'agent-diff-mode)))
        (delete-window other)))
    (when (fboundp 'force-mode-line-update)
      (with-selected-window window (force-mode-line-update)))))

(defun zetta-agent-diff--agent-buffers (id sid)
  "The diffs of agent SID in tmux pane ID, one per repository it changed.
The one it began in first.  A diff already pinned to SID is used as it is."
  (mapcar (lambda (e)
            (let ((other (agent-diff-buffer (plist-get e :root))))
              (if (with-current-buffer other (equal agent-diff--pinned sid))
                  other
                (agent-diff-agent-buffer (plist-get e :root) sid 'turn))))
          (and sid (agent-diff-pane-repositories id))))

(defun zetta-agent-diff--show-beside (pane)
  "Show the diff that goes with tmux PANE in the diff sidebar.
Its agent's, against its turn; for a pane whose agent has edited
nothing, its repository's against HEAD.  An agent that changed more
than one repository has a diff for each, as tabs of the one window, the
one it began in first.  A diff already open for PANE is shown as you
left it."
  (let* ((id (tmuxel-pane-id pane))
         (totals (agent-diff-pane-totals id))
         (sid (plist-get totals :sid))
         (root (or (plist-get totals :root)
                   (and (tmuxel-pane-path pane) (agent-diff-root (tmuxel-pane-path pane)))
                   (user-error "No diff: this pane is not in a git repository")))
         (buffer (agent-diff-buffer root))
         (display-buffer-overriding-action zetta-agent-diff-display-action))
    (with-current-buffer buffer
      (cond
       ((and (equal zetta-agent-diff--opened-for (cons id sid))
             (equal agent-diff--pinned sid))
        (display-buffer buffer))
       (sid (agent-diff-show-agent root sid 'turn))
       (t
        ;; Not some other agent's view of the repository.
        (setq agent-diff--pinned nil
              agent-diff--baseline 'head)
        (agent-diff-refresh)
        (display-buffer buffer))))
    (with-current-buffer buffer
      (setq zetta-agent-diff--opened-for (cons id agent-diff--pinned)))
    (zetta-agent-diff--tabs (get-buffer-window buffer)
                            (cons buffer (zetta-agent-diff--agent-buffers id sid)))))

(defun zetta-agent-diff--open-with-diff (pane open)
  "Call OPEN, which opens a terminal, then show PANE's diff beside it.
You end up in the terminal."
  (require 'agent-diff)
  (let ((terminals (tmuxel-buffers))
        (windows (length (window-list)))
        ;; Both at once: nothing is drawn until the diff is there and the
        ;; terminal has its final, narrower size.
        (inhibit-redisplay t))
    (let ((tmuxel-settle-time nil))
      (funcall open))
    (let ((terminal (selected-window)))
      (unwind-protect
          ;; No diff to show is no reason to lose the terminal.
          (condition-case err
              (if pane
                  (zetta-agent-diff--show-beside pane)
                (message "No pane here to diff"))
            (user-error (message "%s" (error-message-string err))))
        ;; Recorded, so the terminal is the window you were last in.
        (when (window-live-p terminal)
          (select-window terminal)
          ;; Swapping one open terminal for another has nothing to wait for.
          (when (and (fboundp 'tmuxel-settle)
                     (or (not (memq (window-buffer) terminals))
                         (/= windows (length (window-list)))))
            (tmuxel-settle (window-buffer))))))))

(defun zetta-tmuxel-open-with-diff ()
  "Open the sidebar row at point, and its diff in a sidebar on the right.
You end up in the terminal, as with RET."
  (interactive)
  (require 'agent-diff)
  (zetta-agent-diff--open-with-diff (zetta-agent-diff--row-pane) #'tmuxel-sidebar-open))

;;;; The same, as actions on any tmux target: Embark's and the menu's

(defun zetta-tmuxel-action-diff (target)
  "Open the diff of the agent in tmux TARGET, or of its repository."
  (require 'agent-diff)
  (zetta-agent-diff-open-pane
   (or (zetta-agent-diff--target-pane target (tmuxel-snapshot))
       (user-error "No pane in %s" target))))

(defun zetta-tmuxel-action-open-with-diff (target)
  "Open tmux TARGET, and its diff in a sidebar on the right."
  (require 'agent-diff)
  (zetta-agent-diff--open-with-diff
   (zetta-agent-diff--target-pane target (tmuxel-snapshot))
   (lambda () (tmuxel-action-open target))))

(defun zetta-agent-diff--on-screen-p (pane)
  "Return non-nil when a diff on screen is the one of tmux PANE.
For `tmuxel-sidebar-companion-function'."
  (let ((id (tmuxel-pane-id pane))
        (path (tmuxel-pane-path pane)))
    (seq-some
     (lambda (buffer)
       (with-current-buffer buffer
         (and (derived-mode-p 'agent-diff-mode)
              (get-buffer-window buffer 'visible)
              (let ((sid (or agent-diff--pinned
                             (and (not (eq agent-diff--baseline 'head))
                                  (agent-diff--active)))))
                (cond
                 ((and zetta-agent-diff--opened-for
                       (equal (cdr zetta-agent-diff--opened-for) agent-diff--pinned))
                  (equal id (car zetta-agent-diff--opened-for)))
                 ;; An agent's view belongs to that agent's pane.
                 (sid (equal sid (plist-get (agent-diff-pane-totals id) :sid)))
                 ;; The repository's, to everyone working in it.
                 (t (and path agent-diff--root
                         (string-prefix-p agent-diff--root
                                          (file-name-as-directory path)))))))))
     (buffer-list))))

;; The sidebar's = and C-RET, on any window or pane: in Embark (consult's
;; tmux prompts) and in the action menu (the sidebar's ".").
(with-eval-after-load 'tmuxel-actions
  (when (fboundp 'tmuxel-actions-add)
    (tmuxel-actions-add
     '((window "=" zetta-tmuxel-action-diff "agent diff")
       (pane "=" zetta-tmuxel-action-diff "agent diff")
       (window "C-<return>" zetta-tmuxel-action-open-with-diff "open with diff")
       (pane "C-<return>" zetta-tmuxel-action-open-with-diff "open with diff")))))

(with-eval-after-load 'tmuxel-sidebar
  (add-hook 'tmuxel-sidebar-agent-functions #'zetta-agent-diff--sidebar-totals)
  (setq tmuxel-sidebar-companion-function #'zetta-agent-diff--on-screen-p)
  (add-hook 'tmuxel-sidebar-link-functions #'zetta-agent-diff-file-links)
  (keymap-set tmuxel-sidebar-mode-map "=" #'zetta-agent-diff-sidebar-open)
  (keymap-set tmuxel-sidebar-mode-map "C-<return>" #'zetta-tmuxel-open-with-diff)
  (with-eval-after-load 'evil
    (evil-define-key* '(normal motion) tmuxel-sidebar-mode-map
      "=" #'zetta-agent-diff-sidebar-open
      (kbd "C-<return>") #'zetta-tmuxel-open-with-diff)))

;;; Errors in the files agents changed
;;
;; A file's heading counts its errors and warnings, as Emacs knows them:
;; lsp-mode's, which cover any file its servers reported on, opened or
;; not; otherwise flycheck's or flymake's in a buffer visiting it.  A
;; file nothing checks says nothing.  The heading is drawn again, with
;; no git, a moment after the counts change.

(declare-function lsp-diagnostics-stats-for "lsp-mode" (path))
(declare-function flymake-diagnostics "flymake" (&optional beg end))
(declare-function flymake-diagnostic-type "flymake" (diag))
(declare-function flymake--severity "flymake" (type))
(declare-function flycheck-error-level "flycheck" (err))
(defvar flycheck-current-errors)
(defvar flycheck-mode)
(defvar flymake-mode)

(defun zetta-agent-diff--diagnostic-counts (file)
  "Return (ERRORS WARNINGS) for FILE, or nil when nothing checks it."
  (let ((buffer (find-buffer-visiting file)))
    (or (when-let* (((fboundp 'lsp-diagnostics-stats-for))
                    (stats (lsp-diagnostics-stats-for file)))
          (list (aref stats 1) (aref stats 2)))
        (when (and buffer (with-current-buffer buffer (bound-and-true-p flycheck-mode)))
          (let ((errors (buffer-local-value 'flycheck-current-errors buffer)))
            (list (seq-count (lambda (e) (eq (flycheck-error-level e) 'error)) errors)
                  (seq-count (lambda (e) (eq (flycheck-error-level e) 'warning)) errors))))
        (when (and buffer (with-current-buffer buffer (bound-and-true-p flymake-mode)))
          (let ((levels (with-current-buffer buffer
                          (mapcar (lambda (d) (flymake--severity (flymake-diagnostic-type d)))
                                  (flymake-diagnostics))))
                (error-level (flymake--severity :error))
                (warning-level (flymake--severity :warning)))
            (list (seq-count (lambda (l) (>= l error-level)) levels)
                  (seq-count (lambda (l) (and (>= l warning-level) (< l error-level))) levels)))))))

(defun zetta-agent-diff-diagnostics (file)
  "Say how many errors and warnings FILE has: \"2 errors · 1 warning\"."
  (pcase (zetta-agent-diff--diagnostic-counts file)
    (`(,errors ,warnings)
     (let ((say (lambda (n word) (and (> n 0) (format "%d %s%s" n word (if (= n 1) "" "s"))))))
       (string-join (delq nil (list (funcall say errors "error")
                                    (funcall say warnings "warning")))
                    " · ")))))

(defvar zetta-agent-diff--redraw-timer nil
  "The pending redraw after the diagnostics changed, if any.")

(defun zetta-agent-diff--diagnostics-changed (&rest _)
  "Redraw the diff buffers on screen a moment after the counts change.
Once for a burst: a language server reports file after file."
  (unless (timerp zetta-agent-diff--redraw-timer)
    (setq zetta-agent-diff--redraw-timer
          (run-with-idle-timer 0.5 nil
                               (lambda ()
                                 (setq zetta-agent-diff--redraw-timer nil)
                                 (when (fboundp 'agent-diff-redraw)
                                   (agent-diff-redraw)))))))

(with-eval-after-load 'agent-diff
  (add-hook 'agent-diff-file-notes-functions #'zetta-agent-diff-diagnostics))
(with-eval-after-load 'lsp-mode
  (add-hook 'lsp-diagnostics-updated-hook #'zetta-agent-diff--diagnostics-changed))
(with-eval-after-load 'flycheck
  (add-hook 'flycheck-after-syntax-check-hook #'zetta-agent-diff--diagnostics-changed))

;;; Review: what agents changed that nobody reviewed
;;
;; r and R in the diff mark hunks reviewed; the marks are kept (in
;; agent-diff's state directory) until the hunk changes or is committed.
;; The tab bar counts the lines agents changed that are not marked
;; (`zetta-tab-bar-svg--agent-review' in line-utils.el), and Magit asks
;; before it commits staged hunks of theirs that are not.

(declare-function magit-toplevel "magit-git" (&optional directory))

(defun zetta-agent-diff--confirm-commit (&rest _)
  "Ask before committing agents' hunks that nobody marked reviewed.
Return non-nil to go on.  Nothing is asked when no agent edited the
repository, or `agent-diff-track-mode' is off."
  (let* ((root (ignore-errors (magit-toplevel)))
         (counts (and root (fboundp 'agent-diff-unreviewed-staged)
                      (ignore-errors (agent-diff-unreviewed-staged root)))))
    (or (null counts) (zerop (car counts))
        (y-or-n-p (format "%d staged hunk%s of agents' (%d line%s) not marked reviewed; commit? "
                          (car counts) (if (= (car counts) 1) "" "s")
                          (cdr counts) (if (= (cdr counts) 1) "" "s"))))))

(with-eval-after-load 'magit-commit
  (advice-add 'magit-commit-create :before-while #'zetta-agent-diff--confirm-commit)
  (advice-add 'magit-commit-amend :before-while #'zetta-agent-diff--confirm-commit))

;; The tab bar draws on redisplay: ask for one when the totals change.
(add-hook 'agent-diff-totals-changed-hook (lambda () (force-mode-line-update t)))

;;; agent-diff.el ends here
