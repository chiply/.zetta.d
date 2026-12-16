;;; hyperbole.el --- Configure GNU Hyperbole -*- lexical-binding: t; -*-

;; GNU Hyperbole: hypertextual information management — implicit buttons,
;; the Koutliner, HyRolo, smart keys, etc.  Installed from GNU ELPA via elpaca.
;;
;; We keep Hyperbole's FULL default key setup (`hkey-init' = t: shift-mouse
;; Smart Keys, the C-c bindings, etc.) but relocate the two bindings that
;; would clash with this distro:
;;
;;   * The minibuffer menu, default {C-h h}, is moved to {C-h H} so the stock
;;     {C-h h} (view-hello-file) and the which-key/embark `C-h' prefix help are
;;     left untouched.
;;   * The keyboard Action Key, default {M-RET} (which org-mode wants for
;;     `org-meta-return'), is moved to {s-H}.  The Assist Key is the prefixed
;;     variant {C-u s-H}.  The shift-mouse Smart Keys keep their defaults.

;; --- Fix HyRolo's consult-grep handoff for directory search paths ---
;; When `hyrolo-file-list' contains a directory, the interactive grep
;; commands (`hyrolo-grep'/`hyrolo-fgrep') read input through consult, which
;; runs ripgrep *inside* that directory and so reports bare file names
;; relative to it.  `hyrolo-grep-input' hands those names back, and HyRolo
;; then re-expands them against the invocation `default-directory' (not the
;; search dir), producing non-existent paths -- so the assembled *HyRolo*
;; buffer shows "No matching entries" even though consult found matches.
;; Re-root the names against `hyrolo-file-list' so only the matched files are
;; assembled (fast) and the consult front-end is left untouched.

(defun zetta-hyrolo--search-roots ()
  "Directory roots to resolve consult-relative HyRolo file names against.
Each entry of `hyrolo-file-list' contributes its own directory (a
directory entry contributes itself; a file or wildcard entry contributes
its parent directory)."
  (delq nil
        (mapcar (lambda (p)
                  (let ((ep (hpath:expand p)))
                    (if (file-directory-p ep)
                        (file-name-as-directory ep)
                      (file-name-directory ep))))
                hyrolo-file-list)))

(defun zetta-hyrolo--reroot (files roots)
  "Resolve each name in FILES to an existing path under one of ROOTS.
Absolute names are kept if they exist; search-relative names (as returned
by `consult-grep', which runs inside the search directory) are expanded
against ROOTS.  Unresolvable names are dropped."
  (delq nil
        (mapcar (lambda (f)
                  (if (file-name-absolute-p f)
                      (and (file-exists-p f) f)
                    (seq-some (lambda (root)
                                (let ((cand (expand-file-name f root)))
                                  (and (file-exists-p cand) cand)))
                              roots)))
                files)))

(defun zetta-hyrolo-fix-consult-handoff (result)
  "Re-root consult-grep's relative file names in RESULT for HyRolo's assembler.
`hyrolo-grep-input' returns (PATTERN MATCHING-FILES) when driven through
consult.  consult runs ripgrep inside the search directory, so
MATCHING-FILES are bare names relative to it; HyRolo would otherwise
re-expand them against the wrong `default-directory' and find nothing.
Resolve them against `hyrolo-file-list' so only the matched files are
assembled, leaving the consult front-end untouched.  If nothing resolves,
return RESULT unchanged so the assembler does not fall back to scanning
every file."
  (if (and (consp result) (consp (cdr result)) (cadr result))
      (let ((rerooted (zetta-hyrolo--reroot (cadr result)
                                            (zetta-hyrolo--search-roots))))
        (if rerooted
            (list (car result) rerooted)
          result))
    result))

;; --- HyRolo: retrieve matches WITH their ancestors ---
;; HyRolo retrieval is downward-only: a match pulls in its entry plus all
;; descendants, never the ancestor headings above it (verified empirically,
;; 2026-08-06).  The logical-search engine can do better: with its
;; INCLUDE-SUB-ENTRIES flag, `hyrolo-fgrep-logical' evaluates the query over
;; each entry's whole subtree starting from the top level, so a deep match
;; causes the top-level ancestor to match and the entire hierarchy is
;; emitted -- ancestors, descendants, and siblings within that tree.  No
;; defcustom exposes this, and the interactive spec feeds the same prefix
;; arg to both COUNT-ONLY and INCLUDE-SUB-ENTRIES (so {C-u} gets you a
;; count, not the hierarchy) -- hence this wrapper.  Caveat: unlike the
;; consult-driven greps (ripgrep), the logic engine loads and scans every
;; rolo file in elisp, so a search over the full ~/kb file list blocks for
;; a while -- expect seconds, not instant.


;;; --- HyRolo over the (todo) corpus -------------------------------------
;;
;; The rolo reads the same (todo) files the agenda and `org-queue' do, and
;; it has to follow the same test/real switch: `zetta-org-toggle-todo-source'
;; rebuilds `org-agenda-files' from scratch precisely so the two corpora can
;; never both be live, and a rolo still pointed at ~/kb/todo/ during a test
;; session would reopen exactly that hole.
;;
;; In test mode the list is the fixture ALONE -- not the fixture plus the
;; usual notes and wiki roots.  A search run while testing should not be
;; able to surface real notes, the same reasoning that keeps
;; `zetta-extra-agenda-files' out of a test session.  The cost is that the
;; rolo stops being a general knowledge search until you toggle back, which
;; is the intended trade.
;;
;; Defined at top level, not in `:config': `use-package hyperbole' is
;; `:defer 1', so its config runs a second AFTER the modules finish loading.
;; A toggle in between would otherwise be silently overwritten -- so the
;; toggle and the config call the same function, and whichever runs last
;; produces the same answer.

(defvar zetta-org-todo-source)
(declare-function zetta-org-todo-dir "org")
(declare-function zetta-logseq-todo-files "org")
(declare-function hyrolo-fgrep "hyrolo")
(declare-function hyrolo-grep "hyrolo")

(defcustom zetta-hyrolo-base-file-list
  (list "~/.rolo.org"
        (zetta-kb-file "notes/") (zetta-kb-file "wiki/") (zetta-kb-file "inbox.org")
        (zetta-kb-file "readwise/") (zetta-kb-file "org-remark/"))
  "Rolo sources that are not the (todo) corpus.
`zetta-hyrolo-update-file-list' appends the active (todo) directory to
these to produce `hyrolo-file-list'."
  :type '(repeat string) :group 'zetta)

(defun zetta-hyrolo-todo-dir ()
  "Return the active (todo) directory as a rolo path."
  (file-name-as-directory
   (if (fboundp 'zetta-org-todo-dir) (zetta-org-todo-dir) (zetta-kb-file "todo/"))))

(defun zetta-hyrolo-update-file-list ()
  "Rebuild `hyrolo-file-list' from the active (todo) corpus.
Returns the new list.

In real mode this is the base list, the (todo) directory, and
`zetta-extra-agenda-files' -- the project files ~/.private.el adds to the
agenda.  Those are agenda files, so the queue and every agenda command
already read them; a rolo that did not was quietly answering a different
question from everything else (measured: a day search for 2026-03-01
returned nothing while blog-posts.org carried `SCHEDULED: <2026-03-01 Sun>').

The capture inbox needs no special case here: `zetta-hyrolo-base-file-list'
has carried ~/kb/inbox.org since it was written, so the rolo has always
read it.  That is the opposite of the agenda, which was blind to the inbox
until `zetta-org-inbox-file' was added to the real corpus -- worth knowing
before adding it in both places and searching the file twice.

In test mode it is the fixture alone -- the extras follow the real kb and
stay out of a test session, the same rule `zetta-logseq-update-agenda-files'
applies."
  (setq hyrolo-file-list
        (if (and (boundp 'zetta-org-todo-source) (eq zetta-org-todo-source 'test))
            (list (zetta-hyrolo-todo-dir))
          (append zetta-hyrolo-base-file-list
                  (list (zetta-hyrolo-todo-dir))
                  (seq-filter #'file-exists-p
                              (bound-and-true-p zetta-extra-agenda-files))))))

(defun zetta-org-todo-rolo-open-regexp ()
  "Return a regexp matching any heading in a not-done state."
  (concat "^\\*+ +"
          (regexp-opt (or (and (boundp 'org-todo-keywords-1)
                               (boundp 'org-done-keywords)
                               (seq-difference org-todo-keywords-1
                                               org-done-keywords))
                          '("TODO" "PROG" "WAIT" "QUES" "HOLD" "IDEA"))
                      t)))

;;;###autoload
(defun zetta-org-todo-rolo (&optional all)
  "Search the active (todo) corpus with HyRolo.

Assembles matching entries from every agenda file into `*HyRolo*', with
each entry's sub-entries under it.  The scope is `org-agenda-files' --
the same set `org-queue' harvests and every agenda command reads, so a
browse and a plan can never disagree about what exists.  `e' there opens the entry in its own
file -- the display buffer is read-only, so this browses and jumps rather
than editing in place.

With ALL (\\[universal-argument]), skip the prompt and assemble every
entry in a not-done state: the whole open backlog, including HOLD and
IDEA, since this is a view rather than a plan.

The term is read through HyRolo's own input function, so this gets the
same live consult/vertico ripgrep -- completion, narrowing, preview --
that `M-x hyrolo-fgrep' gets, scoped to these files.

The file list is passed explicitly rather than through `hyrolo-file-list',
so this always reads the corpus the toggle currently selects even if
something else has rebound that variable."
  (interactive "P")
  (require 'hyrolo)
  (require 'hsys-consult nil t)
  (let ((files (org-agenda-files)))
    (unless files
      (user-error "No files in the %s corpus"
                  (if (boundp 'zetta-org-todo-source) zetta-org-todo-source "current")))
    (if all
        (hyrolo-grep (zetta-org-todo-rolo-open-regexp) nil files)
      ;; Route the prompt through `hyrolo-grep-input' rather than reading a
      ;; string ourselves.  With consult and vertico active -- which they
      ;; are here -- that runs a live ripgrep with completion and preview
      ;; over the files given, instead of a bare `read-string' with no
      ;; candidates; it is also the function `zetta-hyrolo-fix-consult-handoff'
      ;; above is advised onto, so calling it the other way silently opted
      ;; out of that repair too.  Mirrors `hyrolo-fgrep''s own interactive
      ;; spec, differing only in passing a scoped PATH-LIST.
      (let* ((input (hyrolo-grep-input #'read-string "Find rolo string" files))
             (matched (mapcar #'expand-file-name (or (cadr input) files))))
        (hyrolo-fgrep (car input) current-prefix-arg matched nil nil nil t)))))

(declare-function zetta-logseq--ordinal-suffix "org")
(declare-function hyrolo-expand-path-list "hyrolo")
(declare-function hyrolo-grep-input "hyrolo")

(defun zetta-hyrolo-day-regexp (time)
  "Return a regexp matching TIME's date the way this kb actually writes it.

Measured across the kb rather than assumed, because the two halves of it
disagree and share no substring:

  ~/kb/todo/   org timestamps, always ISO -- <2026-09-08 Tue>,
               [2026-09-08 Sun 11:59:56], SCHEDULED:/DEADLINE: lines.  A
               bare ISO date matches every one of those, brackets and
               planning keyword included, so it is not worth enumerating
               them.
  ~/kb/notes/  Logseq journal links -- [[Aug 12th, 2026]].  Month
               abbreviation and an ORDINAL day, so nothing about it
               resembles the ISO form and it has to be matched in its own
               right.  Built with `zetta-logseq--ordinal-suffix', the same
               function `zetta-logseq--format-date' uses to write them.

The two are alternated, so one day search covers both halves."
  (let* ((iso (format-time-string "%Y-%m-%d" time))
         (day (string-to-number (format-time-string "%d" time)))
         (journal (format "[[%s %d%s, %s]]"
                          (format-time-string "%b" time)
                          day
                          (if (fboundp 'zetta-logseq--ordinal-suffix)
                              (zetta-logseq--ordinal-suffix day)
                            "")
                          (format-time-string "%Y" time))))
    (concat "\\(" (regexp-quote iso) "\\|" (regexp-quote journal) "\\)")))

;;;###autoload
(defun zetta-hyrolo-day (&optional wide)
  "Assemble every entry mentioning a given day into `*HyRolo*'.

Prompts with `org-read-date', so the day can be given as a weekday name
\(\"tue\" -- the coming Tuesday, \"-tue\" the last one), \"today\",
an offset (\"+2\"), or a full date.  The date is then matched in both
forms this kb writes dates in; see `zetta-hyrolo-day-regexp'.

Searches the active (todo) corpus by default.  With WIDE
\(\\[universal-argument]) it searches the whole rolo corpus instead --
which is where the journal links are, and currently where nearly all the
dates are: the (todo) files carry 2 SCHEDULED and 6 DEADLINE between
them, so a day search over them alone will usually come back empty until
they are migrated."
  (interactive "P")
  (require 'hyrolo)
  (let* ((time (org-read-date nil t nil "Rolo day: "))
         (regexp (zetta-hyrolo-day-regexp time))
         (files (if wide
                    (hyrolo-expand-path-list hyrolo-file-list)
                  (org-agenda-files))))
    (unless files
      (user-error "No files to search in the %s corpus"
                  (if (boundp 'zetta-org-todo-source) zetta-org-todo-source
                    "current")))
    (message "%s across %d file%s"
             (format-time-string "%A %-d %B %Y" time)
             (length files) (if (= 1 (length files)) "" "s"))
    (hyrolo-grep regexp nil files)))

(declare-function ibut:create "hbut")

(defun zetta-hyperbole-quiet-ibut-probe (fn &rest args)
  "Run FN -- Hyperbole's implicit-button probe -- without org-element noise.

Pressing the Action Key runs every registered ibtype at point, and several
of them look for Org links in buffers that are not in Org mode; that is
deliberate (`org-link-outside-org-mode' exists for exactly that).  Org
answers by calling `display-warning' from `org-element-at-point', so a
single keypress in *HyRolo* emits

  Warning (org-element): `org-element-at-point' cannot be used in
  non-Org buffer #<buffer *HyRolo*> (hyrolo-mode)

Upstream tried to silence this -- `hsys-org-link-at-p' wraps its parse in
`with-suppressed-warnings ((org-element))' with a comment saying it works
outside Org mode anyway -- but that macro only affects the BYTE COMPILER.
It does nothing about a `display-warning' call at runtime, which is what
this is.  So suppress the display for the duration of the probe: the
warning is still logged to *Warnings*, it just stops interrupting."
  (let ((warning-suppress-types (cons '(org-element) warning-suppress-types)))
    (apply fn args)))

(defun zetta-hyperbole-ibtype-ignore-invalid-regexp (fn &rest args)
  "Run ibtype FN, treating an invalid regexp as \"no button here\".

`ibut:create' calls every ibtype inside a handler that does this:

  (error (progn (message \"%S: %S\" itype err) (debug)))

-- it pops the DEBUGGER on any error an ibtype signals, whatever
`debug-on-error' is set to.  So an ibtype that chokes on the text under
point does not fail quietly, it drops you into a backtrace.

`ibtypes::pathname' does choke: it builds a regexp out of text at point,
and some buffer contents produce (invalid-regexp \"Unmatched ) or \\\\)\").
An unparseable regexp built from arbitrary buffer text means \"this is not
a path\", which is a normal answer for a predicate, not a defect worth a
backtrace.  Other error classes are left alone so genuine breakage still
surfaces."
  (condition-case err
      (apply fn args)
    (invalid-regexp
     (message "Hyperbole ibtype skipped: %s" (error-message-string err))
     nil)))

(defvar hyrolo-auto-mode-alist)

(defun zetta-hyrolo-use-real-org-mode ()
  "Stop HyRolo opening .org files in `hyrolo-org-mode'.

HyRolo prepends `hyrolo-auto-mode-alist' to `auto-mode-alist' while it
reads files, so an .org file it opens gets `hyrolo-org-mode' -- an
`outline-mode' derivative that exists, in upstream's words, to avoid \"the
time-consuming initializations\" of the real major mode.  The let-binding
is scoped to the read, but THE BUFFER IS NOT: your (todo) files stay open
in that mode afterwards.

That breaks everything downstream, silently and confusingly, because
hyrolo does `(put 'hyrolo-org-mode 'derived-mode-parent 'org-mode)' -- so
`derived-mode-p' answers yes while none of Org's buffer-locals exist.
`org-todo-line-regexp' is nil there, and the first org function to touch
such a buffer dies on `(looking-at nil)'.

Measured, after one `,-o-V' search over the real corpus: 13 buffers left
in `hyrolo-org-mode', 3 of them agenda files, and both `org-queue-harvest'
and `org-other-agenda' then failed with (wrong-type-argument stringp nil).

The rolo reads the same files the agenda and the queue do, so they have to
agree about what mode those files are in.  Markdown and .otl keep the fast
path -- nothing else here reads those."
  (setq hyrolo-auto-mode-alist
        (seq-remove (lambda (cell) (eq (cdr cell) 'hyrolo-org-mode))
                    hyrolo-auto-mode-alist)))

;;;###autoload
(defun zetta-hyrolo-restore-org-buffers ()
  "Put agenda-file buffers left in `hyrolo-org-mode' back into `org-mode'.

A repair for buffers poisoned before `zetta-hyrolo-use-real-org-mode' ran
-- or by any other path that opens an agenda file through HyRolo.  Only
touches buffers that visit a file in `org-agenda-files'; leaves HyRolo's
own scratch reads alone."
  (interactive)
  (let ((agenda (mapcar #'expand-file-name (org-agenda-files)))
        (fixed 0))
    (dolist (buffer (buffer-list))
      (with-current-buffer buffer
        (when (and (eq major-mode 'hyrolo-org-mode)
                   (buffer-file-name)
                   (member (expand-file-name (buffer-file-name)) agenda))
          (org-mode)
          (setq fixed (1+ fixed)))))
    (when (called-interactively-p 'interactive)
      (message "%d agenda buffer%s restored to org-mode" fixed
               (if (= fixed 1) "" "s")))
    fixed))

(defcustom zetta-hyrolo-org-minor-modes
  '(org-fragtog-mode parrot-mode)
  "Org minor modes to switch off in the HyRolo display buffer.

Anything this config hangs on `org-mode-hook' belongs here, because the
display buffer passes through `org-mode' and does not come back out
clean; see `zetta-hyrolo-drop-org-minor-modes'."
  :type '(repeat symbol) :group 'zetta)

(defun zetta-hyrolo-drop-org-minor-modes ()
  "Turn off Org minor modes left behind in the HyRolo display buffer.

`hyrolo-mode' sets `major-mode' by hand and never calls
`kill-all-local-variables' (hyrolo.el, near \"setq major-mode
'hyrolo-mode\"), while the display buffer passes THROUGH `org-mode' as it
gathers entries from .org files -- upstream marks one of its own cache
variables `permanent-local' specifically to survive those mode changes.
So every buffer-local org-mode leaves behind lives on in the finished
buffer, including the minor modes `org-mode-hook' switched on.

`org-fragtog' is the one that shows.  Its `post-command-hook' entry calls
`org-element-context' on every keystroke, and org-element refuses to parse
a buffer that is not in Org mode, so moving point in *HyRolo* streams

  Warning (org-element): `org-element-at-point' cannot be used in
  non-Org buffer #<buffer *HyRolo*> (hyrolo-mode)

into the echo area.  `parrot-mode' is hooked to `org-mode' here too and
leaks the same way -- harmless, but a mode-line animation has no business
in a read-only match buffer.

Upstream anticipated exactly this class of bug: `hyrolo-mode' nullifies
`add-log-current-defun-function', `imenu-generic-expression',
`imenu-create-index-function' and `which-func-mode', with a comment saying
they would otherwise call `org-element-at-point' outside Org mode.  It
cannot know which minor modes a given config hangs on `org-mode-hook',
which is why this is here rather than there."
  (dolist (mode zetta-hyrolo-org-minor-modes)
    (when (and (boundp mode) (symbol-value mode) (fboundp mode))
      (funcall mode -1))))

(add-hook 'hyrolo-mode-hook #'zetta-hyrolo-drop-org-minor-modes)

(general-define-key
 :keymaps 'menu-org-map
 "V" 'zetta-org-todo-rolo
 "d" 'zetta-hyrolo-day)

(defun zetta-hyrolo-grep-with-ancestors (term)
  "HyRolo search for TERM, retrieving the full hierarchy around each match.
Unlike `hyrolo-grep'/`hyrolo-fgrep', whose results show only the matching
entry and its descendants, this emits the entire top-level record tree
containing each match, ancestor headings included.  TERM is a plain string;
multi-word terms match as an exact phrase."
  (interactive "sFind rolo term (with ancestors): ")
  (hyrolo-fgrep-logical (format "(and %S)" term) nil t))

;; --- HyWiki: make sure a WikiWord always has a real page file on disk ---
;; HyWiki writes a page file when it first creates the page, but a WikiWord can
;; end up registered in its referent hash with no file behind it -- the hash and
;; the on-disk pages drift apart, or the file is deleted later.  Then the Action
;; Key only opens an empty, file-less buffer that reports "no changes to save",
;; so nothing is written and the WikiWord stops being highlighted after a
;; restart.  Every follow/create path funnels through `hywiki-display-page', so
;; seed a missing (or empty, not-yet-open) page file with an Org title there.

(defun zetta-hywiki-ensure-page-file (&optional wikiword file-name)
  "Ensure the HyWiki page file for WIKIWORD/FILE-NAME is a real, titled file.
Advised onto `hywiki-display-page' as `:before'.  Writes the page file with an
Org `#+title:' line when it is missing, or when it exists but is empty and not
already open in a buffer -- so following a WikiWord always lands in a real,
non-empty page, even if HyWiki's referent hash and the on-disk pages have
drifted apart.  Any #section:Lnum:Cnum suffix is stripped first so we seed the
real page rather than a `WikiWord#Section' stub.  Files with content, or already
open in a buffer, are untouched."
  ;; Resolve (and seed) the *page* file: strip any #section:Lnum:Cnum suffix
  ;; first, because `hywiki-get-page-file' otherwise appends it to the file name
  ;; (e.g. `HyWikiWord.org#Description') and we would create that stub instead of
  ;; the real page -- so following `WikiWord#Section' opens an empty buffer
  ;; rather than the section.  As a final guard, never seed a name still carrying
  ;; a `#'.
  (let* ((reference (or file-name wikiword))
         (page (and reference (hywiki-word-strip-suffix reference)))
         (file (and page (ignore-errors (hywiki-get-page-file page)))))
    (when (and (stringp file)
               (not (string-search "#" (file-name-nondirectory file)))
               (file-writable-p file)
               (not (get-file-buffer file))
               (or (not (file-exists-p file))
                   (let ((size (file-attribute-size (file-attributes file))))
                     (and size (zerop size)))))
      (let ((title (file-name-sans-extension (file-name-nondirectory file))))
        (write-region (format "#+title: %s\n\n" title) nil file nil 0)))))

;; HyWiki's frame-wide WikiWord re-highlight walks every window with a
;; `sit-for 0' redisplay each -- with SVG tab/mode/header lines that is a
;; visible whole-frame flash plus cursor churn (`with-selected-window').
;; It fires per `post-self-insert' lookup while typing capital-letter
;; words, and on every `hywiki-directory' mtime change (lockfiles,
;; autosaves, the .hywiki.eld cache, syncthing deliveries -- the wiki now
;; lives in the synced ~/kb tree).  The original empty-hash skip
;; (#98) only masked the zero-pages case; with real pages the pass ran
;; raw again.  Debounce instead: coalesce every trigger into ONE pass,
;; run after Emacs has been idle -- never mid-keystroke.  The empty-hash
;; skip is preserved.  (Upstream Hyperbole issue; guarded here.)
(defvar zetta--hywiki-rehighlight-pending nil
  "Cons of (ORIG . ARGS) for the most recent coalesced re-highlight call.")
(defvar zetta--hywiki-rehighlight-timer nil)
(defun zetta-hywiki-debounce-frame-rehighlight (orig &rest args)
  "Coalesce HyWiki frame-wide re-highlights into one idle-time pass.
Around advice for `hywiki-maybe-highlight-wikiwords-in-frame'.  Skips
entirely while the referent hash is empty (nothing to highlight);
otherwise defers ORIG until 0.7s of idle time, collapsing bursts of
triggers (typing, directory mtime churn) into a single repaint."
  (unless (and (boundp 'hywiki--referent-hasht)
               (hash-table-p hywiki--referent-hasht)
               (zerop (hash-table-count hywiki--referent-hasht)))
    (setq zetta--hywiki-rehighlight-pending (cons orig args))
    (unless (timerp zetta--hywiki-rehighlight-timer)
      (setq zetta--hywiki-rehighlight-timer
            (run-with-idle-timer
             0.7 nil
             (lambda ()
               (setq zetta--hywiki-rehighlight-timer nil)
               (when zetta--hywiki-rehighlight-pending
                 ;; Upstream's pass forces a redisplay per window via
                 ;; `sit-for 0' ("display buffer before font-locking") —
                 ;; meaningless at idle in already-displayed windows, and
                 ;; the source of the residual once-per-burst flash.
                 ;; Neutralize it for this deferred invocation only.
                 (cl-letf (((symbol-function 'sit-for) #'ignore))
                   (apply (car zetta--hywiki-rehighlight-pending)
                          (cdr zetta--hywiki-rehighlight-pending))))))))))

;; HyWiki completion offers a bogus `zsh#no matches found...' candidate.
;; `hywiki-completion-at-point' lists page candidates by globbing `./PREFIX*.org'
;; through `shell-command-to-string', and discards the glob's no-match error --
;; but only in its POSIX form (`grep: ...: No such file or directory').  When
;; `shell-file-name' is zsh, an unmatched glob aborts with `zsh: no matches
;; found: ...' *before* grep runs, so that text slips past HyWiki's filter and
;; shows up as a completion candidate.  Run the command under a POSIX shell so
;; the no-match degrades to the error HyWiki already handles.
(defun zetta-hywiki-completion-posix-shell (orig &rest args)
  "Run `hywiki-completion-at-point' under a POSIX shell.
Around advice: bind `shell-file-name'/`shell-command-switch' to a POSIX `sh'
so HyWiki's page-name glob yields the `No such file or directory' no-match
error it filters, instead of zsh's unfiltered `no matches found' -- which would
otherwise appear as a bogus `zsh#...' completion candidate."
  (let ((shell-file-name (or (executable-find "sh") "/bin/sh"))
        (shell-command-switch "-c"))
    (apply orig args)))

;; HyWiki's referent cache (`hywiki-cache-default-file', .hywiki.eld in
;; `hywiki-directory') is written as one literal `(setq hyperb:version
;; "..." hywiki-directory ... hywiki--referent-alist ...)' form and read
;; back with `eval' by `hywiki-make-referent-hasht', which hywiki.el
;; calls at top level while loading.  Every load therefore overwrites
;; the `hyperb:version' constant with whatever version WROTE the cache,
;; and the next `hywiki-cache-save' writes that stale value back -- so
;; after an upgrade Hyperbole keeps reporting the old version forever
;; (observed 2026-09-27: a fresh 9.2.0 build reported 9.0.2pre until
;; ~/kb/wiki/.hywiki.eld was hand-edited).  Restore the true value
;; around the rebuild.  Installed at top level, NOT in `:config':
;; hyperbole.el's load-time `hyperb:init' enables `hywiki-mode', which
;; loads hywiki and evaluates the cache before `:config' runs.  Advising
;; a not-yet-defined function is fine; the advice attaches on definition.
(defvar hyperb:version)
(defun zetta-hywiki-keep-hyperb-version (orig &rest args)
  "Call ORIG with ARGS, then undo any change the HyWiki cache made to `hyperb:version'.
Around advice for `hywiki-make-referent-hasht'."
  (let ((version (and (boundp 'hyperb:version) hyperb:version)))
    (prog1 (apply orig args)
      (when (and version (not (equal hyperb:version version)))
        (setq hyperb:version version)))))
;; Disabled for the EmacsConf 2026 stock setup; see disabled/hyperbole-zetta.el.
;; (advice-add 'hywiki-make-referent-hasht :around #'zetta-hywiki-keep-hyperb-version)

;; STOCK SETUP for EmacsConf 2026 (switched 2026-12-06).  The customized
;; block -- s-H Action Key, C-h H menu, ~/kb/wiki, single-letter WikiWords,
;; HyRolo over the kb, the advice -- is saved verbatim in
;; modules/app/disabled/hyperbole-zetta.el.  Restore it after the talk.
;;
;; Tracks `master', which is ahead of the maintainer's `rsw' branch as of
;; 2026-12-06 (master 9.3.3 vs rsw 9.3.1).  The lockfile :ref still decides
;; what gets installed; bump it in elpaca-lock.el to upgrade.
(use-package hyperbole
  :ensure (hyperbole :host github :repo "rswgnu/hyperbole" :branch "master")
  :defer 1
  :config
  (hyperbole-mode 1)
  ;; Talk setup, the only two departures from stock:
  ;; - WikiWords active in every buffer, not just pages in `hywiki-directory'.
  ;;   Under the stock :pages scope a new WikiWord in an ordinary Org file is
  ;;   not a button, so the Action Key falls through to `org-meta-return'.
  ;; - Action Key on {s-H} (Cmd-Shift-H); Assist Key is {C-u s-H}.  {M-RET}
  ;;   keeps its stock behaviour.
  (hywiki-mode :all)
  (hkey-set-key (kbd "s-H") #'hkey-either)
  ;; HyRolo over the Sherlock Holmes canon (one Org file per story, one
  ;; heading per paragraph).  `setopt', not `setq': the setter precomputes
  ;; the expanded file list.  Keep two or more entries -- with a lone
  ;; directory, consult hands back names relative to it and HyRolo looks
  ;; for them in the wrong place.
  (setopt hyrolo-file-list '("~/.rolo.org" "~/canon/org/"))
  ;; WikiWords in EPUBs, HyRolo results and Embark collect/export buffers
  ;; (embark-collect, occur, grep) too: all special modes, which HyWiki
  ;; skips unless listed.  EPUBs and HyRolo redraw their whole buffer (per
  ;; chapter, per search), so re-highlight after each redraw; HyWiki itself
  ;; highlights Embark's buffers when they are first shown.
  (dolist (mode '(nov-mode hyrolo-mode embark-collect-mode occur-mode grep-mode))
    (add-to-list 'hypb:include-major-modes mode))
  (add-hook 'nov-post-html-render-hook #'hywiki-maybe-highlight-references)
  (add-hook 'hyrolo-display-hook #'hywiki-maybe-highlight-references)
  (add-hook 'hyrolo-display-hook #'zetta-hyrolo-style)
  (add-hook 'hyrolo-display-hook #'zetta-hyrolo-fold-drawers)
  (add-hook 'post-command-hook #'zetta-hyrolo-reapply)
  (add-hook 'hywiki-display-referent-hook #'zetta-hywiki-insert-title)
  ;; Aliases for HyWiki pages.  Kept in a subdirectory so the module loader
  ;; does not load it at startup, before Hyperbole is on the `load-path'.
  (load (expand-file-name "modules/app/emacsconf/hywiki-aka" user-emacs-directory)))

;; A terminal link can show a label and carry its address out of sight
;; (OSC 8); ghostel keeps the address in `help-echo'.  Where the text is
;; the address itself Hyperbole's own types know it, unless it wraps.
(declare-function url-unhex-string "url-util")
(with-eval-after-load 'hyperbole
  (eval
   '(defib zetta-terminal-link ()
      "Follow the labelled link at point in a ghostel terminal."
      (when-let* (((derived-mode-p 'ghostel-mode))
                  (address (get-text-property (point) 'help-echo))
                  ((stringp address))
                  (start (if (or (bobp) (not (equal address (get-text-property
                                                             (1- (point)) 'help-echo))))
                             (point)
                           (previous-single-property-change (point) 'help-echo
                                                            nil (point-min))))
                  (end (next-single-property-change (point) 'help-echo nil (point-max)))
                  (label (buffer-substring-no-properties start end))
                  ((not (equal address label))))
        (cond
         ((string-match "\\`file://[^/]*\\(/[^#]*\\)\\(?:#L?\\([0-9]+\\)\\)?" address)
          (let ((line (match-string 2 address))
                (file (match-string 1 address)))
            (require 'url-util)
            (setq file (decode-coding-string (url-unhex-string file) 'utf-8))
            (ibut:label-set label start end)
            (if line
                (hact 'link-to-file-line file (string-to-number line))
              (hact 'link-to-file file))))
         ((string-match-p "\\`https?:" address)
          (ibut:label-set label start end)
          (hact 'www-url address)))))
   t))

(defvar-local zetta-hyrolo--styled nil
  "Non-nil once `zetta-hyrolo-style' has run in this buffer.
Not permanent: a major-mode switch clears it, which is how
`zetta-hyrolo-reapply' notices one.")

(defun zetta-hyrolo-style ()
  "Colour HyRolo's file banners and dim entry headings in its results.
Headings are Org/outline stars or Markdown hashes followed by a space, so
this works whichever rolo format a match came from.  Faces are appended
text properties, so HyRolo's match highlight and WikiWord colours win."
  (with-silent-modifications
    (save-excursion
      (goto-char (point-min))
      (while (re-search-forward "^\\(?:\\(===.*\\|@loc> .*\\)\\|[*#]+[ \t].*\\)$" nil t)
        (add-face-text-property (match-beginning 0) (match-end 0)
                                (if (match-beginning 1) 'outline-1 'shadow) t))))
  (setq zetta-hyrolo--styled t))

(defun zetta-hyrolo-reapply ()
  "Re-style *HyRolo* and restore its tab line after HyRolo resets the buffer.
Moving through results (TAB, show/hide subtree) switches the buffer into
each entry's source mode and back inside `delay-mode-hooks', and turns
font-lock off: that strips the styling's text properties and the
buffer-local `tab-line-mode', and the hooks that would restore them never
run.  Runs from `post-command-hook', before redisplay, so nothing flashes."
  (when (and (derived-mode-p 'hyrolo-mode) (not zetta-hyrolo--styled))
    (zetta-hyrolo-style)
    (unless (bound-and-true-p tab-line-mode)
      (ignore-errors (tab-line-mode--turn-on)))))

(defun zetta-hyrolo-fold-drawers ()
  "Show each property drawer in HyRolo results as one dimmed line.
org-remark notes carry long drawers that bury the excerpts.  Overlays,
not Org folding: *HyRolo* is not an Org buffer, and overlays survive the
mode switches HyRolo makes as you move through results."
  (remove-overlays nil nil 'zetta-drawer t)
  (save-excursion
    (goto-char (point-min))
    (while (re-search-forward "^[ \t]*:PROPERTIES:[ \t]*\n\\(?:.*\n\\)*?[ \t]*:END:[ \t]*$" nil t)
      (let ((ov (make-overlay (match-beginning 0) (match-end 0))))
        (overlay-put ov 'zetta-drawer t)
        (overlay-put ov 'display (propertize ":PROPERTIES:…" 'face 'shadow))))))

(defun zetta-hywiki-insert-title ()
  "Give a new, empty HyWiki page an Org `#+title:' of its WikiWord.
Runs from `hywiki-display-referent-hook', which leaves the displayed page
as the current buffer.  Pages that already have content are untouched."
  (let ((file (buffer-file-name)))
    (when (and file
               (derived-mode-p 'org-mode)
               (= (buffer-size) 0)
               (file-in-directory-p file hywiki-directory))
      (insert (format "#+title: %s\n\n"
                      (file-name-sans-extension (file-name-nondirectory file))))
      (save-buffer))))

;;; hyperbole.el ends here
