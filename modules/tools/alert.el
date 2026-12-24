;;; alert.el --- Configure alert -*- lexical-binding: t; -*-

;;;; Notification sound
;;
;; The AppleScript `sound name' clause is deliberately NOT used.  osascript
;; notifications are attributed to Script Editor, and Notification Center
;; drops the sound unless "Play sound for notifications" is enabled for
;; Script Editor under System Settings > Notifications -- a per-app toggle
;; that is not readable from a script on macOS 26, so we cannot detect or
;; repair it.  Playing the file ourselves makes the sound independent of it.
;; The cost is that Notification Center is no longer the one deciding when to
;; stay quiet, so `zetta-notify-respect-focus' has to honour Focus by hand.

(defcustom zetta-notify-sound "Frog"
  "System sound played alongside each desktop notification.
The value is a sound name as found in /System/Library/Sounds or
~/Library/Sounds, without the extension; nil plays nothing."
  :type '(choice (const :tag "Silent" nil) (string :tag "Sound name"))
  :group 'zetta)

(defcustom zetta-notify-respect-focus t
  "When non-nil, stay silent while a macOS Focus mode is active."
  :type 'boolean
  :group 'zetta)

(defconst zetta-notify--focus-db
  (expand-file-name "~/Library/DoNotDisturb/DB/Assertions.json")
  "State file macOS uses to record which Focus modes are asserted.")

(defun zetta-notify--focus-active-p ()
  "Return non-nil when a macOS Focus mode is currently asserted.
Best effort: an unreadable or unparseable state file counts as no Focus,
so a notification is never silently lost to a bad read."
  (ignore-errors
    (with-temp-buffer
      (insert-file-contents zetta-notify--focus-db)
      (goto-char (point-min))
      (let ((data (alist-get 'data (json-parse-buffer :object-type 'alist
                                                      :array-type 'list))))
        (seq-some (lambda (rec) (alist-get 'storeAssertionRecords rec)) data)))))

(defun zetta-notify--sound-file (name)
  "Return a readable sound file for NAME, or nil if there is none."
  (seq-some (lambda (dir)
              (seq-find #'file-readable-p
                        (mapcar (lambda (ext)
                                  (expand-file-name (concat name ext) dir))
                                '(".aiff" ".aif" ".wav" ".m4a" ".caf"))))
            '("/System/Library/Sounds" "~/Library/Sounds")))

(defun zetta-notify--play-sound ()
  "Play `zetta-notify-sound' asynchronously, unless Focus says otherwise."
  (when-let* ((name zetta-notify-sound)
              ((not (and zetta-notify-respect-focus
                         (zetta-notify--focus-active-p))))
              (file (zetta-notify--sound-file name)))
    ;; Async: a notification must never block the command loop.
    (when (executable-find "afplay")
      (start-process "zetta-notify-sound" nil "afplay" file))))

(use-package alert
  :defer t)

;;;; osx-notifier override
;;
;; Deliberately top level in a `with-eval-after-load' rather than inside the
;; `use-package' :config body.  Elpaca *queues* :config forms instead of
;; running them on load, and a form queued from an earlier load can be
;; processed later and quietly reinstall a stale definition over a newer
;; one.  That is not hypothetical: it reverted this function mid-session,
;; putting the `sound name' clause back and making notifications silent
;; again.  At top level the definition is reinstalled by any plain `load'
;; of this file, which is also what makes it re-evaluable from emacsclient.

(with-eval-after-load 'alert
  ;; Only where osascript exists: on Linux the notifier below could
  ;; only fail, so alert's own default (`message') stays in force and
  ;; `zetta-notify' degrades to the echo area.
  (when (executable-find "osascript")
    (setq alert-default-style 'osx-notifier))

  (defun alert-osx-notifier-notify (info)
    ;; Deliberately *not* via `alert-encode-string': that returns a unibyte
    ;; string, so %S renders every non-ASCII char as a \302\267-style escape
    ;; and osascript rejects the whole line with a syntax error.  Titles here
    ;; routinely carry a middle dot ("Claude Code · zetta.d"), so that path
    ;; silently swallowed the notification.  `call-process' encodes the
    ;; argument itself, and %S doubles as the AppleScript string quoter
    ;; (elisp's escaping is a superset of AppleScript's).
    (let ((script (format "display notification %S with title %S"
                          (plist-get info :message)
                          (plist-get info :title))))
      (with-temp-buffer
        ;; Keep stderr: a failing osascript used to be invisible.
        (unless (eq 0 (call-process "osascript" nil t nil "-e" script))
          (message "alert: osascript failed: %s"
                   (string-trim (buffer-string))))))
    (zetta-notify--play-sound)
    (alert-message-notify info)))

;;;; alert's log
;;
;; alert logs every alert through log4e, and makes its logging functions
;; the first time it logs, by calling the macro `log4e:deflogger' from
;; its compiled `alert-log-notify'.  Compiled where log4e was missing (a
;; rebuild, a native compile in another process), that call is a call of
;; a macro as a function: "invalid-function log4e:deflogger", on whatever
;; alert came first, often on coming back to Emacs.  Made here, when alert
;; loads, they are there before it looks, and it never takes that branch.

(with-eval-after-load 'alert
  (when (and (featurep 'log4e) (not (fboundp 'alert--log-info)))
    (with-demoted-errors "zetta: alert's log: %S"
      ;; `eval': expanded now, with log4e loaded, whatever compiles this.
      (eval '(log4e:deflogger "alert" "%t [%l] %m" "%H:%M:%S") t)
      (when (fboundp 'alert--log-set-level)
        (funcall 'alert--log-set-level alert-log-level))
      (when (fboundp 'alert--log-enable-logging)
        (funcall 'alert--log-enable-logging)))))

;;;; Shared notification entry point
;;
;; Anything that needs to interrupt the user from outside the current
;; buffer funnels through `zetta-notify' rather than calling `alert'
;; directly, so the style, sound and title convention live in one place.
;; Callers so far: zmc compile sentinels (multi-compile-executors.el),
;; gptel long responses (tools/ai.el), and Claude Code's hooks, which
;; reach it from the shell via
;;
;;   emacsclient --eval '(zetta-notify "message" "title")'
;;
;; (see ~/.claude/claude-notify.sh).  Defined at top level, not inside
;; the `use-package' body, so the autoload is available the moment this
;; module is loaded; `alert' itself is pulled in on first use.

(defun zetta-notify (message &optional title severity)
  "Raise MESSAGE as a desktop notification titled TITLE.
SEVERITY is an `alert' severity symbol and defaults to `normal'.
Returns MESSAGE, so the form reads usefully over `emacsclient --eval'."
  (require 'alert)
  (alert message
         :title (or title "Emacs")
         :severity (or severity 'normal))
  message)

;;;; Is it in front of the user?

(defun zetta-notify-focused-frame ()
  "Return the frame that has the keyboard focus, or nil."
  (seq-find (lambda (frame) (eq (frame-focus-state frame) t)) (frame-list)))

(defun zetta-notify-in-view-p (predicate)
  "Return non-nil if the focused frame shows a buffer PREDICATE accepts.
No banner is needed for what is already in front of the user."
  (when-let* ((frame (zetta-notify-focused-frame)))
    (seq-some (lambda (window) (funcall predicate (window-buffer window)))
              (window-list frame 'no-minibuffer))))

;;;; Banners gathered into one

(defcustom zetta-notify-gather-seconds 4
  "Seconds `zetta-notify-gathered' waits for more banners of the same kind.
Agents that talk to each other finish turns within seconds of each
other; their banners come as one."
  :type 'number
  :group 'alert)

(defvar zetta-notify--gathered nil
  "Alist of KIND to (TIMER . ITEMS), ITEMS being (TITLE . MESSAGE), latest first.")

(defun zetta-notify-gathered (kind message title)
  "Raise MESSAGE titled TITLE, merged with others of KIND in a short while.
A single one shows as it is.  Several within
`zetta-notify-gather-seconds' show as one banner titled \"KIND · N\",
a line for each.  Returns MESSAGE, as `zetta-notify' does."
  (let ((entry (assoc kind zetta-notify--gathered)))
    (if entry
        (push (cons title message) (cddr entry))
      (push (cons kind (cons (run-at-time zetta-notify-gather-seconds nil
                                          #'zetta-notify--release kind)
                             (list (cons title message))))
            zetta-notify--gathered)))
  message)

(defun zetta-notify--release (kind)
  "Raise the banners gathered under KIND."
  (when-let* ((entry (assoc kind zetta-notify--gathered)))
    (setq zetta-notify--gathered (delq entry zetta-notify--gathered))
    (let ((items (reverse (cddr entry))))
      (if (null (cdr items))
          (zetta-notify (cdar items) (caar items))
        (zetta-notify
         (mapconcat (lambda (item)
                      (format "%s: %s" (car item)
                              (truncate-string-to-width (cdr item) 70 nil nil "…")))
                    items "\n")
         (format "%s · %d" kind (length items)))))))

;;; alert.el ends here
