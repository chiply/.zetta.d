;;; agent-panel.el --- One coding agent, all of it, in a buffer -*- lexical-binding: t; -*-

;; Author: Charlie Holland
;; Package-Requires: ((emacs "29.1") (vui "1.3") (tmuxel "0.1"))
;; Keywords: tools, processes

;;; Commentary:

;; The tmuxel sidebar gives each agent a row of three lines.  This gives
;; one agent a buffer: what it is doing and costs, what its last turn
;; did, your note on it (edited in place), the files it changed with
;; their errors, its subagents and background commands, and the chats
;; you kept of it, with buttons to its terminal, Org buffer and diff.
;;
;; It is drawn with vui (a React-style library on Emacs widgets).  tmux
;; owns the data, so the agent comes in as a prop: `agent-panel--data'
;; describes it as a plist, and after each tmuxel reconcile every open
;; panel gets the new one (`vui-update'), which vui draws as a change to
;; the buffer rather than a new one.  What is the panel's own -- which
;; sections are folded -- is component state, and survives.
;;
;; vui's `vui-collapsible' and indented `vui-vstack's are not used: an
;; indented vstack inside another vstack renders nothing (vui 1.3 and
;; 1.4), and a collapsible's body is one.  The sections fold themselves.
;;
;; `agent-panel' asks which agent; `agent-panel-at-point' takes the one
;; on the sidebar row at point.  agent-diff, when loaded, adds the
;; change counts and the diff button.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'vui)
(require 'tmuxel)
(require 'tmuxel-summary)

(declare-function agent-diff-pane-totals "agent-diff" (pane))
(declare-function agent-diff-pane-repositories "agent-diff" (pane))
(declare-function agent-diff-unreviewed "agent-diff" ())
(declare-function agent-diff-show-agent "agent-diff" (root sid &optional baseline))
(defvar tmuxel-sidebar--snap)

(defgroup agent-panel nil
  "One coding agent in a buffer."
  :group 'tmuxel)

(defcustom agent-panel-task-count 8
  "How many of an agent's tasks the panel lists, running ones first."
  :type 'natnum)

(defcustom agent-panel-file-count 12
  "How many of the files an agent changed the panel lists, latest first."
  :type 'natnum)

(defcustom agent-panel-file-notes-function nil
  "A function given a file's name, returning a note on it or nil.
Such as its errors and warnings: \"2 errors · 1 warning\"."
  :type '(choice (const nil) function))

(defcustom agent-panel-diff-function nil
  "A function given a `tmuxel-pane', showing its agent's diff, or nil.
Nil shows it with `agent-diff-show-agent', when agent-diff is loaded."
  :type '(choice (const nil) function))

(defface agent-panel-title '((t :inherit tmuxel-sidebar-agent :height 1.2))
  "Face of the agent's name.")

(defface agent-panel-heading '((t :inherit tmuxel-sidebar-heading))
  "Face of a section's title.")

(defface agent-panel-detail '((t :inherit tmuxel-sidebar-detail))
  "Face of what is said about something.")

(defface agent-panel-number '((t :inherit tmuxel-sidebar-number))
  "Face of counts, costs and ages.")

(defface agent-panel-summary '((t :inherit tmuxel-sidebar-summary))
  "Face of the summary of the agent's last turn.")

(defface agent-panel-note '((t :inherit tmuxel-sidebar-note))
  "Face of your note.")

;;;; What the panel shows

(defvar agent-panel--cache (make-hash-table :test #'equal)
  "Files already read, by name: (STAMP . WHAT WAS MADE OF THEM).")

(defun agent-panel--cached (file fn)
  "Return FN of FILE, made again only when FILE changes."
  (when-let* ((attrs (and file (file-attributes file))))
    (let ((stamp (list (file-attribute-size attrs)
                       (file-attribute-modification-time attrs)))
          (hit (gethash (cons file fn) agent-panel--cache)))
      (if (equal (car hit) stamp)
          (cdr hit)
        (let ((value (funcall fn file)))
          (puthash (cons file fn) (cons stamp value) agent-panel--cache)
          value)))))

(defun agent-panel--blocks (entry)
  "Return the content blocks of transcript ENTRY, as a list."
  (let ((content (plist-get (plist-get entry :message) :content)))
    (cond ((vectorp content) (append content nil))
          ((listp content) content))))

(defun agent-panel--edited (entries)
  "Return the files ENTRIES edited, the latest first, each once."
  (let (files)
    (dolist (entry entries)
      (dolist (block (agent-panel--blocks entry))
        (when (and (listp block)
                   (equal (plist-get block :type) "tool_use")
                   (member (plist-get block :name) '("Edit" "MultiEdit" "Write" "NotebookEdit")))
          (when-let* ((input (plist-get block :input))
                      (file (or (plist-get input :file_path) (plist-get input :notebook_path))))
            (setq files (cons file (delete file files)))))))
    files))

(defun agent-panel--transcript (file)
  "Return what the panel shows of transcript FILE.
A plist: :prompt (your last prompt), :edited (the files changed, latest
first)."
  (let* ((entries (tmuxel-summary--entries file))
         (turn (tmuxel-summary-turn entries)))
    (list :prompt (car turn) :edited (agent-panel--edited entries))))

(defun agent-panel--tasks (file)
  "Return the tasks in FILE, running ones first, then the latest.
Only those with something to call them by."
  (let ((tasks (seq-filter (lambda (task)
                             (seq-some (lambda (k) (let ((v (plist-get task k)))
                                                     (and (stringp v) (not (string-blank-p v)))))
                                       '(:desc :cmd :type)))
                           (tmuxel-sidebar--read-tasks file))))
    (seq-take
     (sort tasks (lambda (a b)
                   (let ((ra (equal (plist-get a :status) "running"))
                         (rb (equal (plist-get b :status) "running")))
                     (if (eq ra rb)
                         (> (or (plist-get a :end) (plist-get a :at) 0)
                            (or (plist-get b :end) (plist-get b :at) 0))
                       ra))))
     agent-panel-task-count)))

(defun agent-panel--kept-chats (transcript)
  "Return the kept chats following TRANSCRIPT, the latest first."
  (let ((dir (bound-and-true-p tmuxel-org-keep-directory))
        (line (concat "#+tmuxel_transcript: " transcript)))
    (when (and dir (file-directory-p dir))
      (sort (seq-filter
             (lambda (file)
               (with-temp-buffer
                 (insert-file-contents file nil 0 4096)
                 (search-forward line nil t)))
             (directory-files dir t "\\.org\\'"))
            (lambda (a b) (string> (file-name-nondirectory a) (file-name-nondirectory b)))))))

(defun agent-panel--repo-unreviewed (path)
  "Return the unreviewed counts of the repository at PATH, or nil."
  (when (and path (fboundp 'agent-diff-unreviewed))
    (seq-find (lambda (r) (string-prefix-p (plist-get r :root) (file-name-as-directory path)))
              (agent-diff-unreviewed))))

(defun agent-panel--data (pane)
  "Describe the agent in tmuxel PANE for the panel, as a plist."
  (let* ((id (tmuxel-pane-id pane))
         (transcript (tmuxel-summary--option id "@agent_transcript"))
         (turn (agent-panel--cached transcript #'agent-panel--transcript))
         (tasks-file (tmuxel-pane-agent-tasks pane)))
    (list :id id
          :name (or (tmuxel-pane-agent-session pane) (tmuxel-pane-spawned-name pane)
                    (tmuxel-pane-window-name pane) id)
          :agent (tmuxel-pane-agent-name pane)
          :state (tmuxel-pane-agent pane)
          :at (tmuxel-pane-agent-at pane)
          :model (tmuxel-pane-agent-model pane)
          :effort (tmuxel-pane-agent-effort pane)
          :cost (tmuxel-pane-agent-cost pane)
          :ctx (tmuxel-pane-agent-ctx pane)
          :note (tmuxel-pane-agent-note pane)
          :summary (tmuxel-pane-agent-summary pane)
          :path (tmuxel-pane-path pane)
          :transcript transcript
          :prompt (plist-get turn :prompt)
          :edited (mapcar (lambda (f) (cons f (and agent-panel-file-notes-function
                                                   (ignore-errors
                                                     (funcall agent-panel-file-notes-function f)))))
                          (seq-take (plist-get turn :edited) agent-panel-file-count))
          :tasks (and tasks-file (agent-panel--cached tasks-file #'agent-panel--tasks))
          :totals (and (fboundp 'agent-diff-pane-totals) (agent-diff-pane-totals id))
          ;; Each repository it changed, when more than one.
          :repos (and (fboundp 'agent-diff-pane-repositories)
                      (cdr (agent-diff-pane-repositories id))
                      (agent-diff-pane-repositories id))
          :unreviewed (agent-panel--repo-unreviewed (tmuxel-pane-path pane))
          :chats (and transcript (agent-panel--kept-chats transcript)))))

;;;; Drawing it

(defun agent-panel--join (&rest parts)
  "Join the non-empty PARTS with a middle dot."
  (string-join (delq nil (mapcar (lambda (p) (and p (not (equal p "")) p)) parts)) " · "))

(defun agent-panel--changes (counts)
  "Say COUNTS, (ADDED REMOVED FILES), as \"+12 -3 in 2 files\"."
  (pcase counts
    (`(,added ,removed ,files)
     (format "+%d -%d in %d file%s" added removed files (if (= files 1) "" "s")))))

(defun agent-panel--section (key title folded on-toggle &rest body)
  "Return the section KEY called TITLE, BODY under it unless FOLDED.
ON-TOGGLE is called with KEY when its title is pressed."
  (vui-fragment
   (vui-button (format "%s %s" (if folded "▸" "▾") title)
     :key key :no-decoration t :face 'agent-panel-heading :help-echo nil
     :on-click (lambda () (funcall on-toggle key)))
   (unless folded
     (vui-fragment (vui-newline) (apply #'vui-vstack (delq nil body))))))

(defun agent-panel--file-button (file &optional label)
  "Return a button visiting FILE, saying LABEL or its name."
  (vui-button (or label (abbreviate-file-name file))
    :no-decoration t :face 'link :help-echo file
    :on-click (lambda () (find-file-other-window file))))

(defun agent-panel--set-note (id note)
  "Put NOTE on pane ID, or take its note away when NOTE is empty."
  (let ((note (string-trim (replace-regexp-in-string "[[:cntrl:][:space:]]+" " " note))))
    (if (string-empty-p note)
        (tmuxel--run "set-option" "-pu" "-t" id tmuxel-agent-note-option)
      (tmuxel--run "set-option" "-p" "-t" id "--" tmuxel-agent-note-option
                   (replace-regexp-in-string ";\\'" "\\\\;" note)))
    (agent-panel-refresh)))

(defun agent-panel--show-diff (data)
  "Show the diff of the agent DATA describes."
  (let ((pane (agent-panel--pane (plist-get data :id))))
    (cond
     ((and agent-panel-diff-function pane) (funcall agent-panel-diff-function pane))
     ((and (fboundp 'agent-diff-show-agent) (plist-get data :totals))
      (let ((totals (plist-get data :totals)))
        (agent-diff-show-agent (plist-get totals :root) (plist-get totals :sid) 'turn)))
     (t (user-error "No diff for this agent")))))

(defun agent-panel--actions (data)
  "Return the row of buttons for the agent DATA describes."
  (let ((id (plist-get data :id)))
    (vui-hstack
     (vui-button "Terminal" :on-click (lambda () (tmuxel-open id)))
     (vui-button "Org" :on-click (lambda () (pop-to-buffer (tmuxel-org-show id))))
     (vui-button "Keep chat"
       :on-click (lambda () (with-current-buffer (tmuxel-org-show id) (tmuxel-org-keep))
                   (agent-panel-refresh)))
     (when (or agent-panel-diff-function (plist-get data :totals))
       (vui-button "Diff" :on-click (lambda () (agent-panel--show-diff data)))))))

(defun agent-panel--task-line (task)
  "Return the line of TASK."
  (vui-hstack
   (vui-text (pcase (plist-get task :status)
               ("running" "◐") ("done" "✓") ("failed" "✗") (_ "·"))
             :face 'agent-panel-detail)
   (vui-text (truncate-string-to-width
              (replace-regexp-in-string "[\n\t ]+" " " (tmuxel-sidebar--task-label task))
              90 nil nil "…"))
   (vui-text (substring-no-properties (tmuxel-sidebar--task-detail task))
             :face 'agent-panel-number)))

(vui-defcomponent agent-panel-view (data)
  "The panel of the agent DATA describes."
  :state ((folded nil))
  :render
  (let* ((toggle (lambda (key)
                   (vui-set-state :folded (lambda (f) (if (member key f) (remove key f) (cons key f))))))
         (folded-p (lambda (key) (member key folded)))
         (id (plist-get data :id))
         (totals (plist-get data :totals))
         (unreviewed (plist-get data :unreviewed)))
    (if (null id)
        (vui-text "This agent's pane is gone." :face 'agent-panel-detail)
      (vui-vstack
       :spacing 1
       (vui-vstack
        (vui-text (plist-get data :name) :face 'agent-panel-title)
        (vui-text (agent-panel--join
                   (concat (or (plist-get data :state) "no agent")
                           (and (plist-get data :at)
                                (concat " " (tmuxel-sidebar--age (plist-get data :at)))))
                   (agent-panel--join (plist-get data :model) (plist-get data :effort))
                   (and (plist-get data :cost)
                        (format "$%.2f" (string-to-number (plist-get data :cost))))
                   (and (plist-get data :ctx) (format "context %s%%" (plist-get data :ctx))))
                  :face 'agent-panel-detail)
        (and (plist-get data :summary)
             (vui-text (concat "↳ " (plist-get data :summary)) :face 'agent-panel-summary))
        (and (plist-get data :path)
             (vui-text (abbreviate-file-name (plist-get data :path)) :face 'agent-panel-detail)))
       (agent-panel--actions data)
       (agent-panel--section
        "note" "Note" (funcall folded-p "note") toggle
        (vui-field :key "note" :value (or (plist-get data :note) "") :size 60
                   :placeholder "a line of your own; RET puts it on the agent"
                   :face 'agent-panel-note
                   :on-submit (lambda (value) (agent-panel--set-note id value))))
       (and (plist-get data :prompt)
            (agent-panel--section
             "prompt" "Your last prompt" (funcall folded-p "prompt") toggle
             (vui-text (truncate-string-to-width
                        (string-trim (plist-get data :prompt)) 1200 nil nil "…"))))
       (and (or totals unreviewed (plist-get data :edited))
            (agent-panel--section
             "changes" "Changes" (funcall folded-p "changes") toggle
             (and totals
                  (vui-text (mapconcat
                             (lambda (e)
                               (agent-panel--join
                                (and (plist-get data :repos)
                                     (file-name-nondirectory
                                      (directory-file-name (plist-get e :root))))
                                (and (plist-get e :turn)
                                     (concat "this turn " (agent-panel--changes (plist-get e :turn))))
                                (and (plist-get e :session)
                                     (concat "this session "
                                             (agent-panel--changes (plist-get e :session))))))
                             (or (plist-get data :repos) (list totals))
                             "\n")
                            :face 'agent-panel-number))
             (and unreviewed
                  (vui-text (format "%d line%s in the repository not reviewed"
                                    (plist-get unreviewed :lines)
                                    (if (= (plist-get unreviewed :lines) 1) "" "s"))
                            :face 'agent-panel-number))
             (and (plist-get data :edited)
                  (vui-list (plist-get data :edited)
                            (lambda (entry)
                              (vui-hstack
                               (agent-panel--file-button (car entry))
                               (and (cdr entry) (not (equal (cdr entry) ""))
                                    (vui-text (cdr entry) :face 'agent-panel-detail))))
                            #'car))))
       (and (plist-get data :tasks)
            (agent-panel--section
             "tasks" "Subagents and background commands" (funcall folded-p "tasks") toggle
             (vui-list (plist-get data :tasks) #'agent-panel--task-line
                       (lambda (task) (plist-get task :id)))))
       (agent-panel--section
        "chats" "Kept chats" (funcall folded-p "chats") toggle
        (if (plist-get data :chats)
            (vui-list (plist-get data :chats)
                      (lambda (file) (agent-panel--file-button file (file-name-base file)))
                      #'identity)
          (vui-text "None yet: Keep chat makes one." :face 'agent-panel-detail)))))))

;;;; Buffers

(defvar agent-panel--buffers (make-hash-table :test #'equal)
  "The open panels, by pane id.")

(defvar-local agent-panel--pane-id nil
  "The pane of the agent this panel shows.")

(defun agent-panel--snapshot ()
  "Return the latest tmuxel snapshot, the sidebar's when there is one."
  (or (and (boundp 'tmuxel-sidebar--snap) tmuxel-sidebar--snap)
      (tmuxel-snapshot)))

(defun agent-panel--pane (id &optional snap)
  "Return the pane ID in SNAP, or in the latest snapshot."
  (seq-find (lambda (p) (equal (tmuxel-pane-id p) id))
            (tmuxel-snapshot-panes (or snap (agent-panel--snapshot)))))

(defun agent-panel--update (buffer data)
  "Show DATA in panel BUFFER, if it is not what it shows already."
  (when-let* ((instance (vui-get-instance buffer)))
    (unless (equal (plist-get (vui-instance-props instance) :data) data)
      (with-current-buffer buffer
        (vui-update instance (list :data data))))))

(defun agent-panel--on-reconcile (snap)
  "Bring every open panel up to date with SNAP."
  (maphash (lambda (id buffer)
             (if (not (buffer-live-p buffer))
                 (remhash id agent-panel--buffers)
               (let ((pane (agent-panel--pane id snap)))
                 (agent-panel--update buffer (and pane (agent-panel--data pane))))))
           agent-panel--buffers)
  (when (zerop (hash-table-count agent-panel--buffers))
    (remove-hook 'tmuxel-reconcile-functions #'agent-panel--on-reconcile)))

(defun agent-panel-refresh (&rest _)
  "Bring this panel, or every open one, up to date now."
  (interactive)
  (agent-panel--on-reconcile (tmuxel-snapshot)))

(defun agent-panel-show (pane)
  "Show the panel of the agent in tmuxel PANE; return its buffer."
  (let* ((id (tmuxel-pane-id pane))
         (data (agent-panel--data pane))
         (name (format "*agent: %s*" (plist-get data :name)))
         (buffer (gethash id agent-panel--buffers)))
    (if (buffer-live-p buffer)
        (agent-panel--update buffer data)
      (vui-mount (vui-component 'agent-panel-view :data data) name)
      (setq buffer (get-buffer name))
      (with-current-buffer buffer
        (setq agent-panel--pane-id id)
        (setq-local revert-buffer-function #'agent-panel-refresh)
        (face-remap-add-relative 'default 'tmuxel-sidebar)
        (add-hook 'kill-buffer-hook (lambda () (remhash id agent-panel--buffers)) nil t))
      (puthash id buffer agent-panel--buffers)
      (add-hook 'tmuxel-reconcile-functions #'agent-panel--on-reconcile 90))
    (pop-to-buffer buffer)
    buffer))

(defun agent-panel--agents ()
  "Return the panes with an agent, each once."
  (seq-uniq (seq-filter #'tmuxel-pane-agent (tmuxel-snapshot-panes (tmuxel-snapshot)))
            (lambda (a b) (equal (tmuxel-pane-id a) (tmuxel-pane-id b)))))

;;;###autoload
(defun agent-panel (pane)
  "Show the panel of the agent in PANE, asked for by name."
  (interactive
   (let* ((agents (or (agent-panel--agents) (user-error "No agents")))
          (names (mapcar (lambda (p)
                           (cons (format "%s  %s" (or (tmuxel-pane-agent-session p)
                                                      (tmuxel-pane-window-name p))
                                         (tmuxel-pane-agent p))
                                 p))
                         agents)))
     (list (cdr (assoc (completing-read "Agent: " names nil t) names)))))
  (agent-panel-show pane))

(defun agent-panel--row-pane ()
  "Return the pane of the sidebar row at point, or of the agent it is under."
  (let ((target (get-text-property (point) 'tmuxel-target))
        (snap (agent-panel--snapshot)))
    (save-excursion
      (while (and target (string-prefix-p "task:" target) (zerop (forward-line -1)))
        (setq target (get-text-property (point) 'tmuxel-target))))
    (cond
     ((null target) nil)
     ((string-prefix-p "%" target) (agent-panel--pane target snap))
     (t (when-let* ((window (car (tmuxel--window-of target snap))))
          (let ((panes (tmuxel-snapshot-window-panes
                        snap (tmuxel-window-session-id window) (tmuxel-window-id window))))
            (or (seq-find #'tmuxel-pane-agent panes)
                (seq-find #'tmuxel-pane-active panes))))))))

;;;###autoload
(defun agent-panel-at-point ()
  "Show the panel of the agent on the sidebar row at point."
  (interactive)
  (let ((pane (or (agent-panel--row-pane) (user-error "No pane on this row"))))
    (unless (tmuxel-pane-agent pane)
      (user-error "No agent in this pane"))
    (agent-panel-show pane)))

(provide 'agent-panel)
;;; agent-panel.el ends here
