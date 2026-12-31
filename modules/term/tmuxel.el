;;; tmuxel.el --- tmux sessions and windows in ghostel buffers -*- lexical-binding: t; -*-

;; tmuxel puts tmux's PREFIX w tree in the minibuffer (Consult preview
;; and narrowing, Marginalia columns, Embark actions) and opens each tmux
;; window in a ghostel buffer of its own, named after the window.
;;
;; Source: https://github.com/chiply/tmuxel (develop in ~/source_code/tmuxel).
;; Not pinned in elpaca-lock.el (`zetta-unpinned-packages'): it tracks
;; main.  M-x elpaca-update RET tmuxel pulls the latest.
;;
;; Keys: , RET is a new shell, at the end of tmux session 0, in the
;; directory you are in (`tmuxel-terminal').
;; , O is the text of this terminal in an editable Org buffer, at the same
;; place, and from there back to the terminal (`tmuxel-to-org').
;; An agent's follows the agent as it writes, and C-c C-c below its last
;; line sends what you write there.  , T v shows it at a level of detail
;; (everything, no-tools, conversation), , T S keeps it in a file under
;; `tmuxel-org-keep-directory' (the kb's notes/agents/ where there is a
;; kb, else ~/org/agents/) that Org Remark can mark up, and , T e exports
;; it at a level with the highlights.  A highlight in a kept chat becomes
;; a note in `tmuxel-org-notes-directory' (the kb's notes/from-agents/,
;; else ~/org/agent-notes/), linked both ways.
;; , T is the prefix (`tmuxel-command-map'):
;;   , T w  tree (like PREFIX w)    , T s  sessions    , T p  panes
;;   , T a  act on a target         , T r/R rename window/session
;;   , T c/C new window/session     , T < / >  move window left/right
;;   , T l  live table of windows   , T j  this project's session
;;   , T x  send region/line        , T X  send typed text
;;   , T t  pick the pane to send to
;;   , T y  pane output as a searchable buffer (next-error works)
;;   , T P  yank a tmux paste buffer, T Y  copy region to tmux
;;   , T i  tmuxinator project: open its session, starting it if need be
;;          (tmux's own PREFIX P, with the project's file as preview)
;;   , T d  tidy the dictated prompt below the line (gptel; see below)
;;   , T I  one agent in a panel (I on its sidebar row): state, last turn,
;;          note, changes, tasks, kept chats (source/zettapkg/agent-panel)
;;   , T n  jump to the agent that wants you (blocked, then done)
;;   , T N  one-line note on this agent, such as whom you wait for (i in
;;          the sidebar; empty takes it away)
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
    (note nerd-icons-mdicon "nf-md-note_text_outline")
    (left-off nerd-icons-mdicon "nf-md-bookmark_outline")
    (fold-open nerd-icons-codicon "nf-cod-chevron_down")
    (fold-closed nerd-icons-codicon "nf-cod-chevron_right")
    ;; Before their numbers in the tmux heading.
    (sessions nerd-icons-mdicon "nf-md-layers_outline")
    (windows nerd-icons-mdicon "nf-md-window_maximize")
    (panes nerd-icons-mdicon "nf-md-view_split_vertical"))
  "Icons of tmuxel's states, fold markers and counts: (KIND FUNCTION NAME).")

(declare-function tmuxel-companion-exact-text "tmuxel-companion" (beg end &optional loose))
(declare-function ghostel-copy-mode-exit "ghostel")
(defvar tmuxel--home)

(defun zetta-tmuxel--exact-copy (copy)
  "Copy the region as the agent of this tmuxel buffer wrote it, else by COPY.
Around `ghostel-copy-mode-copy': on screen, a line the agent's program
wrapped and a line break look alike; its transcript tells them apart
\(see `tmuxel-companion-exact-text').  Not found there, ghostel copies it."
  (let ((found (and (use-region-p) (bound-and-true-p tmuxel--home)
                    (fboundp 'tmuxel-companion-exact-text)
                    (ignore-errors (tmuxel-companion-exact-text
                                    (region-beginning) (region-end))))))
    (if (not (cdr found))
        (funcall copy)
      (kill-new (car found))
      (message "Copied, as the agent wrote it")
      (ghostel-copy-mode-exit))))

(with-eval-after-load 'ghostel
  (advice-add 'ghostel-copy-mode-copy :around #'zetta-tmuxel--exact-copy))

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

(declare-function tmuxel-buffer-window "tmuxel-terminal")
(declare-function tmuxel-window-command "tmuxel-tmux")
(defvar zetta-line-buffer-glyph-functions)
(defvar tmuxel--home)

(defun zetta-tmuxel-buffer-glyph ()
  "The icon of what runs in this tmuxel buffer's window, or nil.
For its tab and mode line, which would otherwise show every terminal
alike: an agent gets the robot, a shell the terminal.  From the window
as tmuxel last saw it, so drawing a tab never asks tmux."
  (when-let* (((bound-and-true-p tmuxel--home))
              ;; Newer than some tmuxel checkouts: without it, no glyph.
              ((fboundp 'tmuxel-buffer-window))
              (window (tmuxel-buffer-window)))
    (zetta-tmuxel--program-icon (tmuxel-window-command window))))

(with-eval-after-load 'tmuxel-terminal
  (add-hook 'zetta-line-buffer-glyph-functions #'zetta-tmuxel-buffer-glyph))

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
               ;; An MCP server: a plug for a process of the agent's own,
               ;; a cloud for one it reaches over the network.
               ("mcp" (zetta-tmuxel--icon 'nerd-icons-mdicon
                                          (if (plist-get object :local)
                                              "nf-md-power_plug_outline"
                                            "nf-md-cloud_outline")
                                          'shadow))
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
for the others; the middle one is its live chat's (`, T O'), and the
inner one its agent-diff's."
  (with-current-buffer buffer
    (let ((terminal (face-foreground 'tmuxel-sidebar-shown nil 'default))
          ;; An older tmuxel has no chat face, and marks no chat rows.
          (chat (and (facep 'tmuxel-sidebar-chat)
                     (face-foreground 'tmuxel-sidebar-chat nil 'default)))
          (diff (face-foreground 'tmuxel-sidebar-companion nil 'default))
          out)
      (save-excursion
        (goto-char (point-min))
        (while (not (eobp))
          (when-let* ((shown (get-text-property (point) 'tmuxel-shown)))
            (push (list :pos (point) :column 2 :color terminal
                        :draw (zetta-tmuxel--margin-bar (if (eq shown 'selected) 0.6 0.25))
                        :help (if (eq shown 'selected) "The terminal you are in"
                                "Terminal on screen"))
                  out))
          (when (get-text-property (point) 'tmuxel-chat)
            (push (list :pos (point) :column 1 :color chat
                        :draw (zetta-tmuxel--margin-bar 0.6)
                        :help "Its live chat is on screen")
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
                  ;; All three columns always, so that nothing moves
                  ;; sideways when a chat or a diff opens.
                  svg-margin-min-left-columns 3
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
;;   Radon    handwriting  what an agent handed on: subagents; your notes
;;   Krypton  mechanical   facts a machine counted: ages, costs, commands
;;   Neon     plain        the rest

(defvar zetta-tmuxel-fonts
  '((tmuxel-sidebar "Monaspace Neon NF")
    (tmuxel-sidebar-heading "Monaspace Xenon NF" :weight bold)
    (tmuxel-sidebar-session "Monaspace Xenon NF" :weight bold)
    (tmuxel-sidebar-agent "Monaspace Argon NF" :weight bold)
    (tmuxel-sidebar-subagent "Monaspace Radon NF")
    (tmuxel-sidebar-note "Monaspace Radon NF")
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
  "Set this sidebar's line numbers and states in Monaspace too."
  (when (and (display-graphic-p) (find-font (font-spec :family "Monaspace Krypton NF")))
    (dolist (face '(line-number line-number-current-line
                    line-number-major-tick line-number-minor-tick))
      (face-remap-add-relative face :family "Monaspace Krypton NF"))
    ;; The agent states inherit the theme's `warning' and so on, and those
    ;; inherit `bold', which fontaine gives the frame's family.
    (face-remap-add-relative 'bold :family "Monaspace Neon NF")))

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
    ;; What you wrote yourself, in ink.
    (set-face-attribute 'tmuxel-sidebar-note nil :foreground brushup-fg-1 :inherit nil)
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

;;; The sidebar's masthead: a robot with your agents' mood on its face

;; The usual header line is breadcrumbs, a project and a path: things a
;; sidebar of every tmux session does not have.  In their place, one icon,
;; centred and two rows high like the tab bar's masthead, drawn by the same
;; engine at the same size as the header lines beside it, so the windows'
;; first lines stay level.  The robot's face is the state of the agent
;; most in need of you, and its ink a step on the prominence ladder.

(defvar zetta-tmuxel-masthead-moods
  '(("blocked" "nf-md-robot_confused" brushup-fg-1 "waiting for you")
    ("done" "nf-md-robot_happy" brushup-fg-2 "finished, not yet looked at")
    ("working" "nf-md-robot" brushup-fg-3 "working")
    ("idle" "nf-md-robot_outline" brushup-fg-5 "idle"))
  "The masthead's faces, most pressing first: (STATE ICON INK WORDS).
The first STATE any agent is in picks the ICON (a Material Design
nerd-icons name) and INK (a brushup variable); WORDS describe it in the
tooltip.")

(defun zetta-tmuxel--masthead-mood ()
  "Return the entry of `zetta-tmuxel-masthead-moods' for the agents now.
With no agents, the last."
  (let ((states (and (fboundp 'tmuxel-sidebar-agent-states)
                     (tmuxel-sidebar-agent-states))))
    (or (seq-find (lambda (m) (assoc (car m) states)) zetta-tmuxel-masthead-moods)
        (car (last zetta-tmuxel-masthead-moods)))))

(defun zetta-tmuxel--masthead-icon ()
  "The glyph of the masthead's robot."
  (and (featurep 'nerd-icons)
       (ignore-errors
         (substring-no-properties (nerd-icons-mdicon (nth 1 (zetta-tmuxel--masthead-mood)))))))

(defun zetta-tmuxel--masthead-help ()
  "The masthead's tooltip: how many agents are in each state."
  (let ((states (and (fboundp 'tmuxel-sidebar-agent-states)
                     (tmuxel-sidebar-agent-states))))
    (if (null states)
        "No agents"
      (mapconcat (pcase-lambda (`(,state ,_ ,_ ,words))
                   (when-let* ((n (alist-get state states nil nil #'equal)))
                     (format "%d %s" n words)))
                 zetta-tmuxel-masthead-moods "\n"))))

(defvar zetta-header-line-svg-font-size)
(defvar zetta-header-line-svg-line-pad)
(defvar zetta-header-line-svg-background)
(defvar zetta-header-line-svg-pad-y)
(defvar zetta-header-line-svg-margin-y)
(defvar zetta-tab-bar-svg-icon-scale)
(declare-function svg-line--window-width "svg-line")
(declare-function svg-line--text-scale "svg-line")
(declare-function svg-line--render-zetta-tmuxel-masthead "svg-line")

(with-eval-after-load 'header-line-svg
  (svg-line-define 'zetta-tmuxel-masthead
    :target 'header-line
    :layout 'lines
    :width 'window
    ;; Two empty rows: the height of the breadcrumbs, and nothing in it
    ;; but the icon.
    :content (lambda () (list (cons nil nil) (cons nil nil)))
    :font (lambda () (zetta-svg-line-font-for :header-line))
    :font-size (lambda () zetta-header-line-svg-font-size)
    :line-pad (lambda () zetta-header-line-svg-line-pad)
    :background (lambda () zetta-header-line-svg-background)
    :pad-y (lambda () zetta-header-line-svg-pad-y)
    :margin-y (lambda () zetta-header-line-svg-margin-y)
    ;; The icon is centred in the width it reserves: reserve all of it.
    ;; The engine scales the number by the text scale, so undo that here.
    :icon-width (lambda () (round (/ (svg-line--window-width) (svg-line--text-scale))))
    :icon #'zetta-tmuxel--masthead-icon
    :icon-color (lambda () (symbol-value (nth 2 (zetta-tmuxel--masthead-mood))))
    :icon-scale (lambda () (or (bound-and-true-p zetta-tab-bar-svg-icon-scale) 1.9))
    :foreground (lambda () (or (bound-and-true-p brushup-fg-3) "#cccccc"))))

(defun zetta-tmuxel--masthead-refresh (_snap)
  "Redraw the sidebar's masthead, its agents having changed perhaps.
After the sidebar's own reconcile, which takes in the new snapshot."
  (when-let* ((sidebar (get-buffer "*tmuxel-sidebar*")))
    (with-current-buffer sidebar (force-mode-line-update))))

(defun zetta-tmuxel-masthead-setup ()
  "Give this sidebar the robot masthead for its header line."
  (when (fboundp 'svg-line--render-zetta-tmuxel-masthead)
    (setq-local header-line-format
                '((:eval (propertize (svg-line--render-zetta-tmuxel-masthead)
                                     'help-echo (zetta-tmuxel--masthead-help)))))))

;;; Agents in gptel's words: turn summaries and tidied prompts
;;
;; When an agent's turn ends, Haiku writes one line on what it did:
;; tmuxel shows it under the agent in the sidebar and puts it at the
;; end of the turn in the agent's Org buffer (`tmuxel-summary-function').
;; , T d tidies the prompt you dictated, below the line of an agent's
;; Org buffer, through `gptel-rewrite': the tidied text shows over yours
;; until you accept it (C-c C-a), diff it (C-c C-d) or reject it
;; (C-c C-k); C-c C-c will not send while it waits.

(defcustom zetta-tmuxel-summary-backend "Claude"
  "The gptel backend, by name, that writes the summaries of agents' turns."
  :type 'string :group 'zetta)

(defcustom zetta-tmuxel-summary-model 'claude-haiku-4-5-20251001
  "The model that writes the summaries of agents' turns: a cheap one."
  :type 'symbol :group 'zetta)

(defvar zetta-tmuxel--summary-system
  "You summarize one turn of a coding agent's work for its user, who runs \
several agents and glances at a sidebar to tell them apart.  Reply with two \
lines and nothing else.  Line 1: at most 12 words saying what the turn did \
or found, past tense, no subject (\"Moved the lint check into a hook; 3 \
files\").  Name files or features, not tools.  Line 2: where things stand \
now, in 2 to 5 short words (30 characters at most), so the user can pick up \
where the agent left off: what is pending, what it waits on the user for, or \
the next step, never what was finished (\"waits on key choice\", \"tests \
pass, not pushed\", \"next: sidebar wiring\").  No labels, quotes or Markdown, no full stops."
  "What the summary model is told.")

(declare-function gptel-request "gptel")
(declare-function gptel--suffix-rewrite "gptel-rewrite")
(defvar gptel--known-backends)
(defvar gptel--rewrite-directive)
;; Special, so the let below binds gptel's own settings even when this
;; file is compiled before gptel is loaded.
(defvar gptel-backend)
(defvar gptel-model)
(defvar gptel-use-tools)
(defvar gptel-use-context)
(defvar gptel-stream)
(defvar gptel-include-reasoning)
(defvar tmuxel-org--prompt-start)

(defun zetta-tmuxel-summarize (turn callback)
  "Have `zetta-tmuxel-summary-model' summarize TURN; give CALLBACK the lines.
The summary of the turn, and where the agent left off: one request.
A failed request gives it nil, and says nothing: the sidebar goes on
without a summary."
  (condition-case nil
      (progn
        (require 'gptel)
        (let ((backend (alist-get zetta-tmuxel-summary-backend gptel--known-backends
                                  nil nil #'equal)))
          (when backend
            (with-current-buffer (get-buffer-create " *zetta-tmuxel-summary*")
              (let ((gptel-backend backend)
                    (gptel-model zetta-tmuxel-summary-model)
                    (gptel-use-tools nil)
                    (gptel-use-context nil)
                    (gptel-stream nil)
                    (gptel-include-reasoning nil))
                (gptel-request turn
                  :system zetta-tmuxel--summary-system
                  :callback (lambda (response _info)
                              ;; The first line is the summary, the second
                              ;; where the agent left off.
                              (let ((lines (and (stringp response)
                                                (split-string response "\n" t "[ \t]+"))))
                                (funcall callback (nth 0 lines) (nth 1 lines))))))))))
    (error (funcall callback nil))))

(defvar zetta-tmuxel--tidy-directive
  "You tidy a prompt that a developer dictated by voice to a coding agent.  \
Fix what speech recognition got wrong, and remove filler, false starts and \
repetition.  Keep every request, question, constraint, name, path, number \
and example, the developer's first person and their way of putting things; \
keep the order unless it is muddled.  Add nothing, answer nothing.  Plain \
text with paragraphs; no line may start with an asterisk.  Reply with the \
tidied prompt only."
  "What `zetta-tmuxel-tidy-prompt' tells the model.")

(defun zetta-tmuxel-tidy-prompt ()
  "Tidy the prompt below the line of this agent's Org buffer, with gptel.
The tidied text shows over yours until you accept, diff or reject it, as
in `gptel-rewrite'; it uses gptel's backend and model."
  (interactive)
  (unless (bound-and-true-p tmuxel-org--prompt-start)
    (user-error "Not in an agent's Org buffer"))
  (let ((beg (save-excursion (goto-char tmuxel-org--prompt-start)
                             (skip-chars-forward " \t\n") (point)))
        (end (save-excursion (goto-char (point-max))
                             (skip-chars-backward " \t\n") (point))))
    (when (>= beg end) (user-error "Nothing to tidy: write it below the line first"))
    (require 'gptel-rewrite)
    (goto-char end)
    (push-mark beg t t)
    (let ((gptel--rewrite-directive zetta-tmuxel--tidy-directive))
      (gptel--suffix-rewrite "Tidy this dictated prompt."))
    (deactivate-mark)
    (message "Tidying… then C-c C-a accepts, C-c C-d diffs, C-c C-k rejects")))

;;; tmuxinator projects

(declare-function consult--read "consult")
(declare-function consult--file-preview "consult")
(declare-function tmuxel-snapshot "tmuxel-tmux")
(declare-function tmuxel-snapshot-sessions "tmuxel-tmux")
(declare-function tmuxel-session-name "tmuxel-tmux")
(declare-function tmuxel-session-id "tmuxel-tmux")
(declare-function tmuxel-open "tmuxel-terminal")

(defun zetta-tmuxinator--directories ()
  "Return the directories tmuxinator reads projects from, existing ones."
  (seq-filter #'file-directory-p
              (delq nil (list (getenv "TMUXINATOR_CONFIG")
                              (expand-file-name "tmuxinator" (or (getenv "XDG_CONFIG_HOME")
                                                                 "~/.config"))
                              (expand-file-name "~/.tmuxinator")))))

(defun zetta-tmuxinator--field (file key)
  "Return the value of top-level KEY in project FILE, or nil."
  (with-temp-buffer
    (insert-file-contents file)
    (when (re-search-forward
           (concat "^" (regexp-quote key) ":[ \t]*[\"']?\\([^\"'#\n]+\\)") nil t)
      (string-trim (match-string 1)))))

(defun zetta-tmuxinator--projects ()
  "Return the tmuxinator projects, as (NAME . FILE).
NAME is what `tmuxinator start' takes: the file's, below its directory."
  (seq-uniq
   (mapcan (lambda (dir)
             (mapcar (lambda (file)
                       (cons (file-name-sans-extension (file-relative-name file dir)) file))
                     (directory-files-recursively dir "\\`[^.].*\\.ya?ml\\'")))
           (zetta-tmuxinator--directories))
   (lambda (a b) (equal (car a) (car b)))))

(defun zetta-tmuxinator--session (project)
  "Return the id of the running tmux session of PROJECT, (NAME . FILE), or nil."
  ;; tmux has no `.' or `:' in the names of sessions.
  (let ((name (replace-regexp-in-string
               "[.:]" "_" (or (zetta-tmuxinator--field (cdr project) "name") (car project)))))
    (when-let* ((session (seq-find (lambda (s) (equal (tmuxel-session-name s) name))
                                   (tmuxel-snapshot-sessions (tmuxel-snapshot)))))
      (tmuxel-session-id session))))

(defun zetta-tmuxinator--start (project)
  "Start PROJECT, (NAME . FILE), without attaching, and open its session."
  (let ((buffer (get-buffer-create "*tmuxinator*"))
        ;; Inside tmux tmuxinator would switch that client over.
        (process-environment (append '("TMUX" "TMUX_PANE") process-environment)))
    (with-current-buffer buffer (erase-buffer))
    (message "Starting %s..." (car project))
    (make-process
     :name "tmuxinator" :buffer buffer :noquery t :connection-type 'pipe
     :command (list "tmuxinator" "start" (car project) "--no-attach"
                    "--suppress-tmux-version-warning")
     :sentinel
     (lambda (process _event)
       (unless (process-live-p process)
         (if-let* (((eql (process-exit-status process) 0))
                   (session (zetta-tmuxinator--session project)))
             (progn (message "Starting %s...done" (car project))
                    (tmuxel-open session))
           (message "tmuxinator could not start %s" (car project))
           (display-buffer buffer)))))))

(defun zetta-tmuxinator (project)
  "Open the tmux session of tmuxinator PROJECT, starting it if need be.
PROJECT is (NAME . FILE).  In the prompt, projects that run already say
so, and the preview is the project's file; nothing starts before RET."
  (interactive
   (progn
     (require 'tmuxel)
     (let* ((projects (or (zetta-tmuxinator--projects)
                          (user-error "No tmuxinator projects in %s"
                                      (or (zetta-tmuxinator--directories) "~/.config/tmuxinator"))))
            (annotate (lambda (name)
                        (when-let* ((project (assoc name projects)))
                          (concat (propertize " " 'display '(space :align-to 24))
                                  (propertize
                                   (string-join
                                    (delq nil (list (if (zetta-tmuxinator--session project)
                                                        "running" "       ")
                                                    (zetta-tmuxinator--field (cdr project) "root")))
                                    "  ")
                                   'face 'shadow)))))
            (name (if (require 'consult nil t)
                      (consult--read projects
                                     :prompt "tmuxinator: " :require-match t :sort nil
                                     :category 'zetta-tmuxinator
                                     :history 'zetta-tmuxinator-history
                                     :annotate annotate
                                     :state (let ((preview (consult--file-preview)))
                                              (lambda (action name)
                                                (funcall preview action
                                                         (cdr (assoc name projects))))))
                    (completing-read "tmuxinator: " projects nil t nil
                                     'zetta-tmuxinator-history))))
       (list (assoc name projects)))))
  (require 'tmuxel)
  (if-let* ((session (zetta-tmuxinator--session project)))
      (tmuxel-open session)
    (unless (executable-find "tmuxinator") (user-error "tmuxinator is not installed"))
    (zetta-tmuxinator--start project)))

(defvar zetta-tmuxinator-history nil "Projects picked with `zetta-tmuxinator'.")

(use-package tmuxel
  :ensure (:host github :repo "chiply/tmuxel")
  :commands (tmuxel-switch tmuxel-switch-session tmuxel-switch-pane tmuxel-act
             tmuxel-list tmuxel-project tmuxel-send-dwim tmuxel-yank tmuxel-terminal
             tmuxel-to-org)
  :general
  ;; Bound to the symbol, not general's (:keymap ... :package ...) form:
  ;; tmuxel's autoloads declare `tmuxel-command-map' a keymap autoload, so
  ;; Emacs loads tmuxel the first time , T is typed.  general's lazy
  ;; form rebinds `this-command-keys' (", T") inside launch-map, where ","
  ;; is ace-window, and fails with "starts with non-prefix key ,".
  (:keymaps 'launch-map
   "T" '(tmuxel-command-map :which-key "tmux")
   "RET" '(tmuxel-terminal :which-key "new terminal")
   "O" '(tmuxel-to-org :which-key "terminal text <-> org"))
  :init
  ;; At init, not :config: C-x b should list tmux windows before any
  ;; tmuxel command has loaded the package.
  (with-eval-after-load 'consult
    (require 'tmuxel-consult)
    (add-to-list 'consult-buffer-sources 'tmuxel-consult-source 'append))
  :custom
  ;; Kept agent chats go to the kb, but only on a machine that has one:
  ;; a work machine keeps them out of it.
  ;; A highlight in a kept chat becomes a note of its own (the passage,
  ;; and a link to its turn): in the kb where there is one, else locally.
  (tmuxel-org-notes-directory (if (file-directory-p zetta-kb-dir)
                                  (zetta-kb-file "notes/from-agents/")
                                "~/org/agent-notes/"))
  ;; One line on each agent turn, by Haiku (above).
  (tmuxel-summary-function #'zetta-tmuxel-summarize)
  (tmuxel-org-keep-directory (if (file-directory-p zetta-kb-dir)
                                 (zetta-kb-file "notes/agents/")
                               "~/org/agents/"))
  ;; Where , RET opens a shell.
  (tmuxel-terminal-session "0")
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
  (keymap-set tmuxel-command-map "i" #'zetta-tmuxinator)
  (keymap-set tmuxel-command-map "d" #'zetta-tmuxel-tidy-prompt)
  (with-eval-after-load 'org-remark
    (advice-add 'org-remark-highlight-mark :after #'tmuxel-org-note-on-highlight))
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
  (add-hook 'tmuxel-sidebar-mode-hook #'zetta-tmuxel-masthead-setup)
  (add-hook 'tmuxel-reconcile-functions #'zetta-tmuxel--masthead-refresh 90)
  ;; No line highlight: hl-line underlines (modules/ui/hl-line.el), which
  ;; on a row of three lines drew three rules; they also stayed when you
  ;; went to a terminal, which has no highlight of its own to replace them.
  ;; The cursor says which row.
  (add-hook 'tmuxel-sidebar-mode-hook (defun zetta-tmuxel--no-hl-line ()
                                        "Turn `global-hl-line-mode' off here."
                                        (setq-local global-hl-line-mode nil)))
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
      "i" #'tmuxel-sidebar-note
      "x" #'tmuxel-sidebar-send
      "v" #'tmuxel-sidebar-capture
      "R" #'tmuxel-sidebar-respawn
      ;; Your own terminals beside the agent at point.
      "t" #'tmuxel-sidebar-new-terminal
      "T" #'tmuxel-sidebar-terminals
      "?" #'tmuxel-sidebar-help
      "q" #'quit-window))
  (with-eval-after-load 'project
    (add-to-list 'project-switch-commands '(tmuxel-project "tmux") t)))

;;; One agent in a panel, drawn with vui

(declare-function agent-panel-show "agent-panel")

(defun zetta-tmuxel-action-panel (target)
  "Show the panel of the agent in tmux TARGET, a window or pane."
  (require 'agent-panel)
  (let* ((snap (tmuxel-snapshot))
         (panes (if (string-prefix-p "%" target)
                    (seq-filter (lambda (p) (equal (tmuxel-pane-id p) target))
                                (tmuxel-snapshot-panes snap))
                  (when-let* ((w (car (tmuxel--window-of target snap))))
                    (tmuxel-snapshot-window-panes snap (tmuxel-window-session-id w)
                                                  (tmuxel-window-id w))))))
    (agent-panel-show (or (seq-find #'tmuxel-pane-agent panes)
                          (user-error "No agent in %s" (tmuxel--label target))))))

(declare-function zetta-agent-diff--show-beside "agent-diff")
(declare-function zetta-agent-diff-diagnostics "agent-diff")

(use-package agent-panel
  :ensure nil
  :load-path "source/zettapkg/agent-panel"
  :commands (agent-panel agent-panel-at-point)
  :init
  (with-eval-after-load 'tmuxel
    (keymap-set tmuxel-command-map "I" #'agent-panel))
  ;; The sidebar's I, on any window or pane: in Embark and the menu.
  (with-eval-after-load 'tmuxel-actions
    (when (fboundp 'tmuxel-actions-add)
      (tmuxel-actions-add '((window "I" zetta-tmuxel-action-panel "agent panel")
                            (pane "I" zetta-tmuxel-action-panel "agent panel")))))
  (with-eval-after-load 'tmuxel-sidebar
    (keymap-set tmuxel-sidebar-mode-map "I" #'agent-panel-at-point)
    (with-eval-after-load 'evil
      (evil-define-key* '(normal motion) tmuxel-sidebar-mode-map
        "I" #'agent-panel-at-point)))
  :config
  ;; agent-diff's own: errors and warnings per file, and the diff beside.
  (setq agent-panel-file-notes-function
        (lambda (file) (and (fboundp 'zetta-agent-diff-diagnostics)
                            (zetta-agent-diff-diagnostics file)))
        agent-panel-diff-function
        (lambda (pane) (and (fboundp 'zetta-agent-diff--show-beside)
                            (zetta-agent-diff--show-beside pane)))))

;;; Is a tmux window in front of you?  Asked by the notifiers

;; ~/.tmux/scripts/pane-in-view asks this over emacsclient before
;; notify-done or claude-notify.sh raise a banner: a window you are
;; watching in a tmuxel buffer needs none.

(defvar tmuxel--drift)

(defun zetta-tmuxel-window-in-view-p (window-id)
  "Return t if a tmuxel buffer showing tmux WINDOW-ID is on the focused frame."
  (and (boundp 'tmuxel--home)
       (fboundp 'zetta-notify-in-view-p)
       (zetta-notify-in-view-p
        (lambda (buffer)
          (and (equal (cdr (buffer-local-value 'tmuxel--home buffer)) window-id)
               (not (buffer-local-value 'tmuxel--drift buffer)))))
       t))

;;; tmuxel.el ends here
