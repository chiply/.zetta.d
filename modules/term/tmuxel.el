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
;;          RET opens, C-RET opens with the diff beside it, TAB folds, S-TAB / 1 2 3 fold levels, ^ parent row,
;;          ]] / [[ rows, . acts, a = , T n, gr refreshes.  The tmux
;;          section starts folded; icons come from nerd-icons (below).  Command status needs the zsh hook
;;          ~/.config/zsh/tmux-command-status.zsh (sourced by ~/.zshrc).
;; Agent state: ~/.claude/claude-agent-state.sh (wired by .files'
;; install_claude_hooks.sh) sets @agent_state on Claude Code's pane;
;; tmuxel shows it in the tree and the lighter, the pane border too.
;; In the prompt: e (open in Emacs) SPC narrows; embark-act on a row for
;; the full action set, embark-export for the live table.  C-x b lists
;; windows not yet open in Emacs; t SPC narrows to them.

;; Icons: tmuxel stays free of icon fonts and asks `tmuxel-icon-functions'
;; for them.  Programs map through a short table, then through Emacs's own
;; `interpreter-mode-alist' to a major mode nerd-icons knows (python3 ->
;; python-mode -> its icon), so new interpreters need no entry here.
;; All in `shadow': chrome encodes prominence, and an icon is a hint, not
;; the thing to read.

(defvar zetta-tmuxel-program-icons
  '(("claude" nerd-icons-mdicon "nf-md-robot_outline")
    ("claude.exe" nerd-icons-mdicon "nf-md-robot_outline")
    ("nvim" nerd-icons-devicon "nf-dev-vim")
    ("vim" nerd-icons-devicon "nf-dev-vim")
    ("emacs" nerd-icons-sucicon "nf-custom-emacs")
    ("ssh" nerd-icons-mdicon "nf-md-server_network")
    ("mosh-client" nerd-icons-mdicon "nf-md-server_network")
    ("tmux" nerd-icons-codicon "nf-cod-terminal_tmux")
    ("zsh" nerd-icons-octicon "nf-oct-terminal")
    ("bash" nerd-icons-octicon "nf-oct-terminal")
    ("fish" nerd-icons-octicon "nf-oct-terminal")
    ("sh" nerd-icons-octicon "nf-oct-terminal"))
  "Programs and their icons: (NAME FUNCTION GLYPH-NAME).")

(declare-function nerd-icons-icon-for-mode "nerd-icons")
(defvar nerd-icons-mode-icon-alist)

(defun zetta-tmuxel--program-icon (program)
  "Return the icon of PROGRAM, a command name or path, or nil."
  (when (and program (require 'nerd-icons nil t))
    (let ((name (file-name-nondirectory program)))
      (if-let* ((entry (assoc name zetta-tmuxel-program-icons)))
          (funcall (nth 1 entry) (nth 2 entry) :face 'shadow)
        (when-let* ((mode (cdr (seq-find (lambda (i)
                                           (string-match-p (concat "\\`" (car i) "\\'") name))
                                         interpreter-mode-alist)))
                    ;; nerd-icons falls back to a generic icon for modes it
                    ;; does not know: only ask for those it does.
                    ((assq mode nerd-icons-mode-icon-alist)))
          (nerd-icons-icon-for-mode mode :face 'shadow))))))

(defun zetta-tmuxel--named-with-icon-p (name)
  "Return non-nil when window NAME starts with an icon-font glyph.
tmux-nerd-font-window-name (~/.tmux.conf) names windows \"<icon> program\":
a second icon in front of that would only repeat it."
  (and name (> (length name) 0)
       (let ((c (aref name 0)))
         (or (<= #xE000 c #xF8FF) (<= #xF0000 c #x10FFFD)))))

(defun zetta-tmuxel-icon (kind object)
  "Nerd-icons for tmuxel; see `tmuxel-icon-functions' for KIND and OBJECT."
  (when (require 'nerd-icons nil t)
    (pcase kind
      ('session (nerd-icons-codicon "nf-cod-terminal_tmux" :face 'shadow))
      ('agent-pane (nerd-icons-mdicon "nf-md-robot_outline" :face 'shadow))
      ('window (unless (zetta-tmuxel--named-with-icon-p (tmuxel-window-name object))
                 (zetta-tmuxel--program-icon (tmuxel-window-command object))))
      ('pane (unless (zetta-tmuxel--named-with-icon-p (tmuxel-pane-window-name object))
               (zetta-tmuxel--program-icon (tmuxel-pane-command object))))
      ('task (pcase (plist-get object :kind)
               ("agent" (nerd-icons-mdicon "nf-md-robot_outline" :face 'shadow))
               (_ (nerd-icons-mdicon "nf-md-console" :face 'shadow)))))))

(defun zetta-tmuxel--completion-icon (cand)
  "The icon of tmuxel candidate CAND and a space, for completion UIs."
  (concat (or (tmuxel-candidate-icon cand) " ") " "))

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
  :custom
  ;; The tmux tree is a low-level map of what runs; open it when wanted.
  (tmuxel-sidebar-initially-folded '(tmux))
  ;; At the default 42 the names and the third line were cut short.
  (tmuxel-sidebar-width 58)
  :config
  (tmuxel-mode 1)
  (add-hook 'tmuxel-icon-functions #'zetta-tmuxel-icon)
  ;; One size down, when the sidebar is first made: the mode starts once
  ;; per buffer, so a size you pick yourself survives closing it.
  (add-hook 'tmuxel-sidebar-mode-hook (defun zetta-tmuxel--sidebar-scale ()
                                        "Start the sidebar one text size down."
                                        (text-scale-set -1)))
  ;; Icons beside tmux candidates in C-x b and tmuxel's prompts, through
  ;; all-the-icons-completion (modules/tools/multi-compile.el), which
  ;; asks per completion category.
  (with-eval-after-load 'all-the-icons-completion
    (cl-defmethod all-the-icons-completion-get-icon (cand (_cat (eql 'tmuxel-window)))
      (zetta-tmuxel--completion-icon cand))
    (cl-defmethod all-the-icons-completion-get-icon (cand (_cat (eql 'tmuxel-session)))
      (zetta-tmuxel--completion-icon cand))
    (cl-defmethod all-the-icons-completion-get-icon (cand (_cat (eql 'tmuxel-pane)))
      (zetta-tmuxel--completion-icon cand)))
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
      (kbd "<backtab>") #'tmuxel-sidebar-cycle-levels
      ;; Counts are no use in a read-only list; z is already zoom.
      "1" #'tmuxel-sidebar-show-level-1
      "2" #'tmuxel-sidebar-show-level-2
      "3" #'tmuxel-sidebar-show-level-3
      "^" #'tmuxel-sidebar-up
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
