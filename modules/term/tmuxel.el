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
;;          section starts folded; icons and fonts are below.  Command status needs the zsh hook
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
  '(("claude" nerd-icons-mdicon "nf-md-robot")
    ("claude.exe" nerd-icons-mdicon "nf-md-robot")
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

;; States are one family of round badges, told apart by what is in them,
;; so the column reads as a column; their colours are tmuxel's faces'.
(defvar zetta-tmuxel-kind-icons
  '((blocked nerd-icons-mdicon "nf-md-alert_circle")
    (failed nerd-icons-mdicon "nf-md-close_circle")
    (done nerd-icons-mdicon "nf-md-check_circle")
    (ok nerd-icons-mdicon "nf-md-check_circle_outline")
    (bell nerd-icons-mdicon "nf-md-bell_ring")
    (working nerd-icons-mdicon "nf-md-play_circle")
    (running nerd-icons-mdicon "nf-md-play_circle_outline")
    (serving nerd-icons-mdicon "nf-md-access_point")
    (agent nerd-icons-mdicon "nf-md-help_circle_outline")
    (activity nerd-icons-mdicon "nf-md-circle_medium")
    (idle nerd-icons-mdicon "nf-md-checkbox_blank_circle_outline")
    (fold-open nerd-icons-codicon "nf-cod-chevron_down")
    (fold-closed nerd-icons-codicon "nf-cod-chevron_right")
    ;; Before their numbers in the tmux heading.
    (sessions nerd-icons-mdicon "nf-md-layers_outline")
    (windows nerd-icons-mdicon "nf-md-window_maximize")
    (panes nerd-icons-mdicon "nf-md-view_split_vertical"))
  "Icons of tmuxel's states, fold markers and counts: (KIND FUNCTION NAME).")

(defun zetta-tmuxel--icon (fn name &optional face)
  "Return the glyph nerd-icons FN has for NAME, in FACE and no font.
Without a family of its own the sidebar's font draws it, on its grid
\(see `zetta-tmuxel-fonts'); elsewhere the frame's icon font does."
  (when-let* ((icon (ignore-errors (funcall fn name))))
    (let ((glyph (substring-no-properties icon)))
      (if face (propertize glyph 'face face) glyph))))

(declare-function nerd-icons-icon-for-mode "nerd-icons")
(defvar nerd-icons-mode-icon-alist)

(defun zetta-tmuxel--program-icon (program)
  "Return the icon of PROGRAM, a command name or path, or nil without one.
A program with no icon of its own gets a cog, so that names stay in
their column."
  (when (and program (require 'nerd-icons nil t))
    (let ((name (file-name-nondirectory program)))
      (if-let* ((entry (assoc name zetta-tmuxel-program-icons)))
          (zetta-tmuxel--icon (nth 1 entry) (nth 2 entry) 'shadow)
        (if-let* ((mode (cdr (seq-find (lambda (i)
                                           (string-match-p (concat "\\`" (car i) "\\'") name))
                                         interpreter-mode-alist)))
                    ;; nerd-icons falls back to a generic icon for modes it
                    ;; does not know: only ask for those it does.
                    ((assq mode nerd-icons-mode-icon-alist)))
            (nerd-icons-icon-for-mode mode :face 'shadow)
          (zetta-tmuxel--icon 'nerd-icons-mdicon "nf-md-cog_outline" 'shadow))))))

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
      ('session (zetta-tmuxel--icon 'nerd-icons-codicon "nf-cod-terminal_tmux" 'shadow))
      ;; An agent is filled in; what it sends off to work is an outline.
      ('agent-pane (zetta-tmuxel--icon 'nerd-icons-mdicon "nf-md-robot" 'shadow))
      ('window (unless (zetta-tmuxel--named-with-icon-p (tmuxel-window-name object))
                 (zetta-tmuxel--program-icon (tmuxel-window-command object))))
      ('pane (unless (zetta-tmuxel--named-with-icon-p (tmuxel-pane-window-name object))
               (zetta-tmuxel--program-icon (tmuxel-pane-command object))))
      ('task (pcase (plist-get object :kind)
               ("agent" (zetta-tmuxel--icon 'nerd-icons-mdicon "nf-md-robot_outline" 'shadow))
               (_ (zetta-tmuxel--icon 'nerd-icons-mdicon "nf-md-console_line" 'shadow))))
      (_ (when-let* ((entry (assq kind zetta-tmuxel-kind-icons)))
           (zetta-tmuxel--icon (nth 1 entry) (nth 2 entry)))))))

;;; What is on screen: bars in the svg-margin gutter

;; tmuxel can draw these in its first columns itself; here they go where
;; the other line markers are, left of the line numbers, and the text
;; gets the columns back.  tmuxel marks the rows and says when it has
;; redrawn (`tmuxel-shown', `tmuxel-companion', `tmuxel-sidebar-redraw-hook').

(defvar tmuxel-sidebar-bars)
(defvar svg-margin--providers)
(defvar svg-margin-min-left-columns)
(defvar svg-margin-min-right-columns)
(declare-function svg-margin-mode "svg-margin")
(declare-function svg-margin--text-scale "svg-margin")
(declare-function svg-rectangle "svg")

(defun zetta-tmuxel--margin-bar (share)
  "Return a drawer of a bar that fills SHARE of its cell's width.
It is as tall as the line, so the bars of one row's lines join up."
  (lambda (svg x y w h color)
    (svg-rectangle svg x y (max 1 (round (* w share))) h :fill color)))

(defun zetta-tmuxel-margin-bars (buffer)
  "Bars at the lines of sidebar BUFFER whose buffers are on screen.
The outer column is the terminal's, wide for the one you are in and thin
for the others; the inner one is its agent-diff's."
  (with-current-buffer buffer
    (let ((terminal (face-foreground 'tmuxel-sidebar-shown nil 'default))
          (diff (face-foreground 'tmuxel-sidebar-companion nil 'default))
          out)
      (save-excursion
        (goto-char (point-min))
        (while (not (eobp))
          (when-let* ((shown (get-text-property (point) 'tmuxel-shown)))
            (push (list :pos (point) :column 1 :color terminal
                        :draw (zetta-tmuxel--margin-bar (if (eq shown 'selected) 0.6 0.25))
                        :help (if (eq shown 'selected) "The terminal you are in"
                                "Terminal on screen"))
                  out))
          (when (get-text-property (point) 'tmuxel-companion)
            (push (list :pos (point) :column 0 :color diff
                        :draw (zetta-tmuxel--margin-bar 0.6)
                        :help "Its diff is on screen")
                  out))
          (forward-line 1)))
      out)))

(defun zetta-tmuxel--margin-draw ()
  "Draw the sidebar's gutter now.
svg-margin would by itself, a moment after the text: the bars would blink
at every tick of an agent's clock."
  (when (bound-and-true-p svg-margin-mode)
    (svg-margin--text-scale)))

(defun zetta-tmuxel-margin-setup ()
  "Show what is on screen in the gutter of this sidebar, not in its text.
Where svg-margin cannot draw, in a terminal, tmuxel's own bars stay."
  (let ((gutter (and (fboundp 'svg-margin-mode) (display-graphic-p))))
    (setq tmuxel-sidebar-bars (not gutter))
    (when gutter
      ;; Only these: the providers for files (long lines, trailing
      ;; whitespace, the symbol at point) have no business here.
      (setq-local svg-margin--providers
                  (list (list 'tmuxel :fn #'zetta-tmuxel-margin-bars :side 'left))
                  ;; Both columns always, so that nothing moves sideways
                  ;; when a diff opens.
                  svg-margin-min-left-columns 2
                  svg-margin-min-right-columns 0)
      (add-hook 'tmuxel-sidebar-redraw-hook #'zetta-tmuxel--margin-draw nil t)
      (svg-margin-mode 1))))

;;; Fonts: the sidebar is set in Monaspace

;; Monaspace's five families share one set of metrics -- width, ascent and
;; descent are equal in all of them at every size, bold and italic too --
;; so a row can change voice midway and still line up.  They share nothing
;; with Terminus, so the whole sidebar changes over (`tmuxel-sidebar' is
;; its default face).  Each family has one job:
;;
;;   Xenon    slab serif   what holds others: headings, sessions
;;   Argon    humanist     agents
;;   Radon    handwriting  what an agent handed on: subagents
;;   Krypton  mechanical   facts a machine counted: ages, costs, commands
;;   Neon     plain        the rest

(defvar zetta-tmuxel-fonts
  '((tmuxel-sidebar "Monaspace Neon NF")
    (tmuxel-sidebar-heading "Monaspace Xenon NF" :weight bold)
    (tmuxel-sidebar-session "Monaspace Xenon NF" :weight bold)
    (tmuxel-sidebar-agent "Monaspace Argon NF" :weight bold)
    (tmuxel-sidebar-subagent "Monaspace Radon NF")
    (tmuxel-sidebar-number "Monaspace Krypton NF")
    (tmuxel-sidebar-command "Monaspace Krypton NF"))
  "Fonts of the tmuxel sidebar: (FACE FAMILY ATTRIBUTE VALUE ...).")

(defvar zetta-tmuxel--fontset nil
  "The fontset that has Monaspace draw the sidebar's icons, once made.")

(defun zetta-tmuxel--monaspace-fontset ()
  "Return the name of a fontset whose icons are Monaspace's own.
Emacs asks the fontset, not the face's family, who draws an icon, and
the frame's says Terminess (core/interface.el): a different cell, so the
icons came out small and off the grid."
  (or zetta-tmuxel--fontset
      (let ((name "fontset-tmuxel"))
        (unless (query-fontset name)
          (create-fontset-from-fontset-spec
           (concat "-*-Monaspace Neon NF-medium-normal-normal-*-*-*-*-*-*-*-" name)))
        (dolist (range '((#xe000 . #xf8ff) (#xf0000 . #xfffff)))
          (set-fontset-font name range (font-spec :family "Monaspace Neon NF")))
        (setq zetta-tmuxel--fontset name))))

(defun zetta-tmuxel-line-number-font ()
  "Set this sidebar's line numbers in Monaspace too, as machine's figures."
  (when (and (display-graphic-p) (find-font (font-spec :family "Monaspace Krypton NF")))
    (dolist (face '(line-number line-number-current-line
                    line-number-major-tick line-number-minor-tick))
      (face-remap-add-relative face :family "Monaspace Krypton NF"))))

(defun zetta-tmuxel-style ()
  "Give the tmuxel sidebar its fonts, and its colours from the theme.
Colours are steps of the brushup ladder: names in ink, figures back a
few steps, the tree barely there."
  (when (and (facep 'tmuxel-sidebar) (display-graphic-p)
             (find-font (font-spec :family "Monaspace Neon NF")))
    (pcase-dolist (`(,face ,family . ,attributes) zetta-tmuxel-fonts)
      (apply #'set-face-attribute face nil :family family attributes))
    (set-face-attribute 'tmuxel-sidebar nil :fontset (zetta-tmuxel--monaspace-fontset)))
  (when (and (facep 'tmuxel-sidebar) (boundp 'brushup-fg))
    (set-face-attribute 'tmuxel-sidebar-heading nil :foreground brushup-fg-1 :inherit nil)
    (set-face-attribute 'tmuxel-sidebar-heading-line nil :background brushup-bg-1 :extend t)
    (set-face-attribute 'tmuxel-sidebar-tree nil :foreground brushup-bg-4 :inherit nil)
    (set-face-attribute 'tmuxel-sidebar-fold nil :foreground brushup-fg-5 :inherit nil)
    (set-face-attribute 'tmuxel-sidebar-detail nil :foreground brushup-fg-5 :inherit nil)
    (set-face-attribute 'tmuxel-sidebar-model nil :foreground brushup-fg-3 :inherit nil)
    ;; As quiet as the icons that are not part of a name.
    (set-face-attribute 'tmuxel-sidebar-name-icon nil :inherit 'shadow)
    ;; Bold is an agent with a window of its own, whoever started it.
    ;; What runs inside one stays back.
    (set-face-attribute 'tmuxel-sidebar-subagent nil :foreground brushup-fg-4 :weight 'normal)
    (set-face-attribute 'tmuxel-sidebar-command nil :foreground brushup-fg-4 :weight 'normal)
    ;; Prominence, not hue: waiting stands out, shared files whisper.
    (set-face-attribute 'tmuxel-sidebar-link-waits nil :foreground brushup-fg-1 :inherit nil)
    (set-face-attribute 'tmuxel-sidebar-link-message nil :foreground brushup-fg-4 :inherit nil)
    (set-face-attribute 'tmuxel-sidebar-link-files nil :foreground brushup-fg-5 :inherit nil)
    ;; The bars are images, with the old theme's colours in them.
    (when-let* ((sidebar (get-buffer "*tmuxel-sidebar*")))
      (with-current-buffer sidebar (zetta-tmuxel--margin-draw)))))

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
  ;; Half cells make that 20 levels; a narrow sidebar gets fewer cells.
  (tmuxel-sidebar-gauge 10)
  ;; One left edge for an agent's three lines, its figures in columns, and
  ;; nothing said twice: no robot on rows that are all agents, no session
  ;; while there is one, no state in the tmux section as well.
  (tmuxel-sidebar-columns t)
  (tmuxel-sidebar-agent-icons nil)
  (tmuxel-sidebar-short-location t)
  (tmuxel-sidebar-count-idle t)
  (tmuxel-sidebar-repeat-agent-state nil)
  (tmuxel-sidebar-one-line-sessions t)
  ;; "8 done" on one row.
  (tmuxel-sidebar-group-done 2)
  ;; Whatever is working spins: a pie filling up, nf-md-circle_slice_1 to
  ;; _8, as wide and high as the icons.  Four frames a second cost no
  ;; measurable CPU; twelve cost some.
  (tmuxel-sidebar-spinner (mapcar #'char-to-string (number-sequence #xF0A9E #xF0AA5)))
  (tmuxel-sidebar-spinner-interval 0.25)
  ;; Who waits for whom, who wrote to whom, and who edits the same files
  ;; (modules/tools/agent-diff.el), as rails beside the agents.
  (tmuxel-sidebar-links 4)
  ;; The arrow is in the sidebar's font, if not in the frame's.
  (tmuxel-sidebar-link-kinds
   '((waits :face tmuxel-sidebar-link-waits :heavy t :arrow "◂")
     (message :face tmuxel-sidebar-link-message :arrow "◂" :relatives nil)
     (files :face tmuxel-sidebar-link-files)))
  :config
  (tmuxel-mode 1)
  (add-hook 'tmuxel-icon-functions #'zetta-tmuxel-icon)
  (with-eval-after-load 'tmuxel-sidebar
    (if (fboundp 'zetta-when-graphic-frame)
        (zetta-when-graphic-frame #'zetta-tmuxel-style)
      (zetta-tmuxel-style))
    (add-to-list 'brushup-styles '(zetta-tmuxel-style) t))
  ;; Two sizes down, when the sidebar is first made: Monaspace is wider
  ;; than Terminus, and this gives it as many columns as Terminus has at
  ;; one.  The mode starts once per buffer, so a size you pick yourself
  ;; survives closing it.
  (add-hook 'tmuxel-sidebar-mode-hook #'zetta-tmuxel-margin-setup)
  (add-hook 'tmuxel-sidebar-mode-hook #'zetta-tmuxel-line-number-font)
  (add-hook 'tmuxel-sidebar-mode-hook (defun zetta-tmuxel--sidebar-scale ()
                                        "Start the sidebar two text sizes down."
                                        (text-scale-set -2)))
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
      ;; From agent to agent and session to session; avy for the rest.
      "J" #'tmuxel-sidebar-next-top
      "K" #'tmuxel-sidebar-previous-top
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
