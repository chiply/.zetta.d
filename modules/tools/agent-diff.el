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
;; prompt to it) and its session; the header counts +/- against all
;; three, the shown one in brackets.  New or changed hunks flash and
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
;;   gr     refresh                    q      bury

;; Totals: `agent-diff-track-mode' counts what each agent changed this
;; turn and session.  The tmuxel sidebar shows them on agent rows (= on
;; one opens its diff, against its turn), and the tab bar sums the turn
;; (`zetta-tab-bar-svg--agent-diff' in line-utils.el).  Neutral faces:
;; chrome encodes prominence, not red and green.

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
      "a" #'agent-diff-pick-agent
      "A" #'agent-diff-only-agent
      "s" #'agent-diff-stage
      "S" #'agent-diff-stage-file
      "u" #'agent-diff-unstage
      "U" #'agent-diff-unstage-file
      "x" #'agent-diff-revert
      "c" #'agent-diff-commit
      "f" #'agent-diff-follow-mode
      "r" #'agent-diff-toggle-reviewed
      "R" #'agent-diff-toggle-reviewed-file
      "q" #'agent-diff-quit)))

;;; The sidebar and the tab bar

(defvar tmuxel-sidebar--snap)
(defvar tmuxel-sidebar-mode-map)
(declare-function tmuxel-pane-id "tmuxel-tmux")
(declare-function tmuxel-pane-path "tmuxel-tmux")
(declare-function tmuxel-snapshot-panes "tmuxel-tmux")
(declare-function agent-diff-pane-totals "agent-diff")
(declare-function evil-define-key* "evil-core")

(defun zetta-agent-diff--sidebar-totals (pane)
  "The changes of the agent in tmuxel PANE: this turn, and the session's."
  (when-let* ((totals (and (fboundp 'agent-diff-pane-totals)
                           (agent-diff-pane-totals (tmuxel-pane-id pane)))))
    (let ((turn (plist-get totals :turn))
          (session (plist-get totals :session)))
      (when (or (and turn (> (nth 2 turn) 0)) (and session (> (nth 2 session) 0)))
        (propertize
         (concat (if turn (format "+%d −%d" (nth 0 turn) (nth 1 turn)) "")
                 (if (and session (not (equal session turn)))
                     (format "%sΣ +%d −%d" (if turn " " "") (nth 0 session) (nth 1 session))
                   ""))
         'face 'tmuxel-sidebar-detail
         'help-echo "Lines this agent changed this turn; Σ: this session")))))

(defun zetta-agent-diff-sidebar-open ()
  "Open the diff of the agent on this sidebar row, against its turn.
For an agent that has edited nothing, the diff of its pane's repository."
  (interactive)
  (require 'agent-diff)
  (let* ((id (get-text-property (point) 'tmuxel-target))
         (totals (and id (agent-diff-pane-totals id))))
    (cond
     (totals (agent-diff-show-agent (plist-get totals :root) (plist-get totals :sid) 'turn))
     ((and id (string-prefix-p "%" id))
      (let ((pane (seq-find (lambda (p) (equal (tmuxel-pane-id p) id))
                            (tmuxel-snapshot-panes tmuxel-sidebar--snap))))
        (unless (and pane (tmuxel-pane-path pane))
          (user-error "No directory known for this pane"))
        (agent-diff (tmuxel-pane-path pane))))
     (t (user-error "Not on a pane or an agent")))))

(with-eval-after-load 'tmuxel-sidebar
  (add-hook 'tmuxel-sidebar-agent-functions #'zetta-agent-diff--sidebar-totals)
  (keymap-set tmuxel-sidebar-mode-map "=" #'zetta-agent-diff-sidebar-open)
  (with-eval-after-load 'evil
    (evil-define-key* '(normal motion) tmuxel-sidebar-mode-map
      "=" #'zetta-agent-diff-sidebar-open)))

;; The tab bar draws on redisplay: ask for one when the totals change.
(add-hook 'agent-diff-totals-changed-hook (lambda () (force-mode-line-update t)))

;;; agent-diff.el ends here
