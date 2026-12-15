;;; tmuxel.el --- tmux sessions and windows in ghostel buffers -*- lexical-binding: t; -*-

;; tmuxel puts tmux's PREFIX w tree in the minibuffer (Consult preview
;; and narrowing, Marginalia columns, Embark actions) and opens each tmux
;; window in a ghostel buffer of its own, named after the window.
;;
;; Source: https://github.com/chiply/tmuxel (develop in ~/source_code/tmuxel).
;; Not pinned in elpaca-lock.el (`zetta-unpinned-packages'): it tracks
;; main.  M-x elpaca-update RET tmuxel pulls the latest.
;;
;; Keys: , T is the prefix (`tmuxel-command-map'):
;;   , T w  tree (like PREFIX w)    , T s  sessions    , T p  panes
;;   , T a  act on a target         , T r/R rename window/session
;;   , T c/C new window/session     , T < / >  move window left/right
;;   , T l  live table of windows   , T j  this project's session
;;   , T x  send region/line        , T X  send typed text
;;   , T t  pick the pane to send to
;;   , T y  pane output as a searchable buffer (next-error works)
;;   , T P  yank a tmux paste buffer, T Y  copy region to tmux
;;   , T n  jump to the agent that wants you (blocked, then done)
;;   , T b  sidebar: agents, then every session/window/pane with a status
;;          (agent state, failed, serving :PORT, running, ok, idle).
;;          RET opens, TAB folds, S-TAB folds all, ]] / [[ rows, . acts,
;;          a = , T n, gr refreshes.  Command status needs the zsh hook
;;          ~/.config/zsh/tmux-command-status.zsh (sourced by ~/.zshrc).
;; Agent state: ~/.claude/claude-agent-state.sh (wired by .files'
;; install_claude_hooks.sh) sets @agent_state on Claude Code's pane;
;; tmuxel shows it in the tree and the lighter, the pane border too.
;; In the prompt: e (open in Emacs) SPC narrows; embark-act on a row for
;; the full action set, embark-export for the live table.  C-x b lists
;; windows not yet open in Emacs; t SPC narrows to them.

(use-package tmuxel
  :ensure (:host github :repo "chiply/tmuxel")
  :commands (tmuxel-switch tmuxel-switch-session tmuxel-switch-pane tmuxel-act
             tmuxel-list tmuxel-project tmuxel-send-dwim tmuxel-yank)
  :general
  ;; Bound to the symbol, not general's (:keymap ... :package ...) form:
  ;; tmuxel's autoloads declare `tmuxel-command-map' a keymap autoload, so
  ;; Emacs loads tmuxel the first time , T is typed.  general's lazy
  ;; form rebinds `this-command-keys' (", T") inside launch-map, where ","
  ;; is ace-window, and fails with "starts with non-prefix key ,".
  (:keymaps 'launch-map
   "T" '(tmuxel-command-map :which-key "tmux"))
  :init
  ;; At init, not :config: C-x b should list tmux windows before any
  ;; tmuxel command has loaded the package.
  (with-eval-after-load 'consult
    (require 'tmuxel-consult)
    (add-to-list 'consult-buffer-sources 'tmuxel-consult-source 'append))
  :config
  (tmuxel-mode 1)
  ;; The sidebar opens in evil's normal state, whose keys shadow the
  ;; mode's.  Bind them for normal state in the mode's own map: j/k/gg/G
  ;; still move by line, ]] and [[ by row; the action keys (c, r, D, |,
  ;; _, s, <, >, b, z, x, v, R), the rearranging keys (m, u, U mark; w
  ;; picks up, y and Y drop; M moves to a named place; e edits the tree
  ;; as text) and ? (lists them all) take over the editing keys, which
  ;; do nothing in a read-only buffer.
  (with-eval-after-load 'evil
    (evil-define-key* '(normal motion) tmuxel-sidebar-mode-map
      (kbd "RET") #'tmuxel-sidebar-open
      (kbd "<return>") #'tmuxel-sidebar-open
      (kbd "TAB") #'tmuxel-sidebar-toggle
      (kbd "<tab>") #'tmuxel-sidebar-toggle
      (kbd "<backtab>") #'tmuxel-sidebar-toggle-all
      "." #'tmuxel-sidebar-act
      "a" #'tmuxel-agent-next
      "gr" #'tmuxel-sidebar-refresh
      "]]" #'tmuxel-sidebar-next
      "[[" #'tmuxel-sidebar-previous
      "o" #'tmuxel-sidebar-open-other-window
      "c" #'tmuxel-sidebar-new-window
      "C" #'tmuxel-sidebar-new-session
      "r" #'tmuxel-sidebar-rename
      "D" #'tmuxel-sidebar-kill
      "|" #'tmuxel-sidebar-split-right
      "_" #'tmuxel-sidebar-split-below
      "m" #'tmuxel-sidebar-mark
      "u" #'tmuxel-sidebar-unmark
      "U" #'tmuxel-sidebar-unmark-all
      "w" #'tmuxel-sidebar-pick-up
      "y" #'tmuxel-sidebar-drop
      "Y" #'tmuxel-sidebar-drop-before
      "M" #'tmuxel-sidebar-move-to
      "e" #'tmuxel-edit
      "s" #'tmuxel-sidebar-swap
      "<" #'tmuxel-sidebar-move-up
      ">" #'tmuxel-sidebar-move-down
      "b" #'tmuxel-sidebar-break
      "z" #'tmuxel-sidebar-zoom
      "x" #'tmuxel-sidebar-send
      "v" #'tmuxel-sidebar-capture
      "R" #'tmuxel-sidebar-respawn
      "?" #'tmuxel-sidebar-help
      "q" #'quit-window))
  (with-eval-after-load 'project
    (add-to-list 'project-switch-commands '(tmuxel-project "tmux") t)))
;;; tmuxel.el ends here
