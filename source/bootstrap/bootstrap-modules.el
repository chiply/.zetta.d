;;; bootstrap-modules.el --- Configure module loading system -*- lexical-binding: t; -*-

;; Module system for zetta.d
;; Provides `zetta-modules!' macro for declaring which modules to load.
;; Also defines user-configurable variables for distro customization.

(require 'cl-lib)

;;; User-configurable variables
;; These can be set in ~/.zetta.el before `zetta-modules!' is called.

(defvar zetta-font "Terminus (TTF)"
  "Default font family.  Set in ~/.zetta.el.
Download Terminus TTF from https://files.ax86.net/terminus-ttf/")

(defvar zetta-theme 'modus-operandi
  "Default color theme to load at startup.  Set in ~/.zetta.el.")

(defvar zetta-literature-dir "~/.lit/"
  "Directory for bibliography files and PDFs.  Set in ~/.zetta.el.")

;; The knowledge base: ONE root, every kb path in the modules derived
;; from it through `zetta-kb-file' (WP-Z9; before it, 40-odd literal
;; "~/kb/..." strings across 20 files were the convention).  A work
;; machine keeps the same path and makes it a local, unsynced tree
;; (work-profile.org Part 3); a different root is one setq here.
(defvar zetta-kb-dir "~/kb/"
  "Root of the knowledge base: the (todo) corpus, notes, wiki, inbox, PDFs.
Set in ~/.zetta.el.  The modules derive every kb path from it through
`zetta-kb-file'; the standalone zettapkg packages read it when bound and
fall back to the same default on their own.")

(defun zetta-kb-file (relative)
  "Absolute name of RELATIVE under `zetta-kb-dir'."
  (expand-file-name relative zetta-kb-dir))

;; name is vestigial (logseq era); points at the kb todo dir since 2026-07
(defvar zetta-logseq-dir (zetta-kb-file "todo/")
  "Directory containing the (todo) corpus.  Set in ~/.zetta.el.
Derived from `zetta-kb-dir' when this file loads; a ~/.zetta.el that
moves the root without setting this is followed by `zetta-kb-follow-root'.")

(defvar zetta--logseq-dir-default zetta-logseq-dir
  "What `zetta-logseq-dir' was before ~/.zetta.el loaded.")

(defun zetta-kb-follow-root ()
  "Re-derive the kb defaults this file computed before ~/.zetta.el loaded.
init.el calls this right after the user file.  `zetta-logseq-dir' was
derived from `zetta-kb-dir' at load time, so a user file that only
moves the root would leave the (todo) corpus behind (measured 2026-09-13
in the WP-Z9 rehearsal); unless the user file set the corpus directory
itself, it follows the root."
  (when (equal zetta-logseq-dir zetta--logseq-dir-default)
    (setq zetta-logseq-dir (zetta-kb-file "todo/"))))

(defvar zetta-use-lockfile t
  "When non-nil, pin packages to versions in elpaca-lock.el.
Set to nil in ~/.zetta.el for bleeding-edge packages.")

;; Apply lockfile preference (elpaca-lock-file is set in bootstrap-elpaca.el)
(unless zetta-use-lockfile
  (setq elpaca-lock-file nil))

;;; Profile and secrets
;; Set in ~/.zetta.el.  init.el reads the backend decision AFTER that file
;; has loaded (bootstrap-secrets.el), so each machine chooses for itself
;; and no personal vault is ever assumed (work-profile.org Part 4).

(defvar zetta-profile 'full
  "Which profile this machine runs: `full', `headless' or `work'.
A marker the templates set and `bin/zetta doctor' reports.  Policy does
not live here but in the module lists of ~/.zetta.el, so modules should
not need to test it.")

(defvar zetta-secrets-backend nil
  "How ~/.private.el and auth-source get their secrets.  Set in ~/.zetta.el.
nil        pick `op' when the `op' binary and `zetta-op-template-file'
           both exist, else `authinfo'.  (The behaviour before this
           variable existed.)
op         1Password CLI: one `op inject' over `zetta-op-template-file'.
command    run `zetta-secrets-command'; it prints KEY=VALUE lines.
authinfo   Emacs's own auth-source files; no cache, no subprocess.
none       no secrets at all: `auth-sources' is nil (CI, the hub).")

(defvar zetta-op-template-file
  (expand-file-name "source/op-secrets.env.tpl" user-emacs-directory)
  "Template `op inject' resolves for the `op' backend.
A work vault points this outside the repo, for example
~/.config/zetta/secrets.env.tpl holding op://<WorkVault>/... references.")

(defvar zetta-secrets-command nil
  "Shell command for the `command' backend.
It must print KEY=VALUE lines, one per secret: `pass show emacs/env', or
a bw / vault / aws secretsmanager call piped through jq -- secrets.md
has one line per vault.")

(defun zetta-secrets-effective-backend ()
  "The secrets backend in force: `zetta-secrets-backend', or the nil rule."
  (or zetta-secrets-backend
      (if (and (executable-find "op")
               (file-exists-p zetta-op-template-file))
          'op
        'authinfo)))

;;; Module system

(defvar zetta-modules-dir (expand-file-name "modules" user-emacs-directory)
  "Directory containing module subdirectories.")

(defvar zetta-modules nil
  "Alist of enabled modules after `zetta-modules!' is called.
Each entry is (CATEGORY . SPEC) where SPEC is t for all files,
a list of symbols to include, or a list with -prefixed symbols
for exclusions.")

(defvar zetta-module-load-order
  '(core completion ui editor lang tools app org term)
  "Order in which module categories are loaded.
Categories not in this list are loaded after those that are,
in the order they appear in the `zetta-modules!' declaration.")

;; Default file ordering per module.
;; When a category is loaded with `t' (all files), files are loaded in
;; this order.  Files present on disk but not listed here are appended
;; alphabetically at the end.
(defvar zetta--default-file-order
  '((core . ("emacs.el" "simple.el" "utility.el" "interface.el" "terminals.el" "desktop.el"
             "remote.el" "security.el" "keys.el" "xref.el" "project.el"
             "persist.el" "smerge-mode.el" "repeat-mode.el" "saveplace.el"
             "savehist.el" "comint.el" "cleanup.el" "buffer.el" "ibuffer.el"
             "bufler.el" "line-utils.el" "helpful.el" "elisp-mode.el" "prose.el"))
    (completion . ("completion.el" "cape.el" "dabbrev.el" "recursion-indicator.el"
                   "helm.el" "marginalia.el" "orderless.el" "embark.el"
                   "embark-consult.el" "consult.el" "tap.el"
                   "vertico.el" "corfu.el" "corfu-terminal.el" "prescient.el" "mono-complete.el"
                   "consult-gh.el" "consult-dash.el" "consult-ls-git.el"))
    (ui . ("display.el" "hud.el" "highlight-indent-guides.el" "ultra-scroll.el"
           "color-identifiers-mode.el" "volatile-highlights.el"
           "display-fill-column-indicator.el" "display-line-numbers.el"
           "face.el" "dimmer.el" "focus.el" "face-remap.el"
           "default-text-scale.el" "hl-line.el"
           "all-the-icons.el" "minimalize.el"
           ;; avy before ace-window before treemacs: each is the next one's
           ;; elpaca dependency, and a dependent declared first queues its
           ;; deps implicitly — the later explicit declaration then hits the
           ;; duplicate-queue warn path (racy dependent-unblock on cold
           ;; builds; see the elfeed/elfeed-protocol precedent).
           "avy.el" "ace-window.el" "treemacs.el"
           "all-the-icons-dired.el" "all-the-icons-ibuffer.el" "theme.el"
           ;; solaire AFTER theme.el: it caches "does this theme define
           ;; solaire-default-face?" the first time it sees a theme, and
           ;; re-asks on load — so it wants the theme already enabled.
           "solaire-mode.el" "window-chrome.el"
           "modern-fringes.el" "rainbow-mode.el" "image-mode.el" "browse-url.el"
           "mermaid-mode.el" "minimap.el" "unicode-fonts.el" "spinner.el"
           "nyan-mode.el" "popper.el" "window.el"
           "rainbow-delimiters.el" "symbol-overlay.el" "hi-lock.el"
           "beacon.el" "outline-indent.el" "hl-todo.el" "svg-line.el" "header-line-svg.el"
           "svg-margin.el"
           "breadcrumb.el" "parrot.el" "hl-block.el" "awesome-tray.el"
           "telephone-line.el" "ef-themes.el" "doric-themes.el"
           "adaptive-wrap.el" "svg-lib.el" "explain-pause-mode.el" "spacetree.el"
           ;; tab-line.el (the system: global-tab-line-mode, keys, faces)
           ;; must precede tab-line-svg.el (the renderer), and the
           ;; alphabetical tail puts them the other way round: hyphen
           ;; sorts before dot, so "tab-line-svg.el" < "tab-line.el".
           ;; Listing the base here is enough -- listed files load before
           ;; every unlisted one.
           "tab-line.el"))
    (editor . ("super-save.el" "editing.el" "smartparens.el" "so-long.el"
               "hungry-delete.el" "vimish-fold.el" "narrow.el" "ov.el" "iedit.el"
               "dumb-jump.el" "snippets.el" "ace-mc.el" "move-text.el"
               "undo-tree.el" "macrostep.el" "highlight.el"
               "windmove.el" "evil.el" "evil-anzu.el" "evil-surround.el"
               "evil-collection.el" "evil-exchange.el" "evil-indent-plus.el"
               "evil-search-highlight-persist.el" "evil-fringe-mark.el"
               "text-manipulation.el" "markdown-toc.el"))
    (lang . ("treesit.el" "csv-mode.el" "python.el" "web-mode.el" "js2-mode.el"
             "rjsx-mode.el" "emmet-mode.el" "sh-script.el" "yaml-mode.el"
             "yaml-path.el" "yaml.el" "yaml-pro.el" "text-mode.el" "jmespath.el"
             "terraform.el" "json-mode.el" "jsonian.el" "typescript-ts-mode.el"
             "typescript-mode.el" "biome.el" "graphviz-dot-mode.el" "svelte.el"
             "sql.el" "sqlite.el" "ein.el" "dbt.el"))
    (tools . ("grep.el" "replace.el" "ag.el" "wgrep.el" "vc.el" "transient.el"
              "magit.el" "forge.el" "git-gutter.el" "agent-diff.el" "docker.el" "dockerfile-mode.el"
              "docker-compose-mode.el" "convention.el" "tree-mode.el" "dap-mode.el"
              "dired.el" "dired-subtree.el" "dired-ranger.el" "tokei.el" "lsp.el"
              ;; consult-lsp AFTER lsp.el: lsp-mode is its elpaca dependency —
              ;; declared dependent-first it queued lsp-mode implicitly and
              ;; tools/lsp.el's declaration became the duplicate.
              "consult-lsp.el"
              "lark.el" "apheleia.el" "flycheck.el" "flycheck-indicator.el"
              "python-pytest.el" "multi-compile.el" "multi-compile-executors.el"
              "multi-compile-targets.el" "compile.el"
              "fancy-compilation.el" "detached.el" "git-link.el"
              "browse-at-remote.el" "git-timemachine.el" "blamer.el" "devdocs.el"
              "color-rg.el" "osx-lib.el" "spotlight.el" "gha.el" "jira.el"
              "pr-review.el" "embark-vc.el" "treesit-fold.el" "kubernetes-el.el"
              "kubel.el" "magneto.el" "know-your-http-well.el" "ai.el" "alert.el"
              "ddp.el" "gnus.el"))
    (app . ("pocket-reader.el" "unidecode.el" "define-word.el" "mw-thesaurus.el"
            "sx.el" "pubmed.el" "helm-wikipedia.el" "bookmark-view.el"
            "bookmark.el" "bookmark+.el" "bookmark-in-project.el" "dogears.el"
            "olivetti.el" "activities.el" "spot4e.el" "elfeed.el" "wombag.el"
            "whisper.el" "say.el" "md4rd.el" "wttrin.el" "nov.el" "eca-emacs.el"
            "mastodon.el" "erc.el" "eww.el" "nano-mu4e.el" "mu4e-dashboard.el"
            "org-msg.el" "flappy-fish.el" "speed-type.el"
            "spray.el" "touchtype.el" "key-quiz.el"))
    ;; org.el first: it defines the (todo) corpus functions and the todo
    ;; source toggle that the agenda, the schema tools and the queue all
    ;; read.  org-super-agenda.el before org-agenda.el, because the
    ;; grouping variables it defines are what the custom commands there
    ;; name.
    (org . ("org.el" "org-todo-schema.el"
            ;; org-ql.el right after org-super-agenda.el (its elpaca
            ;; dependency, so the dependent is not declared first) and
            ;; BEFORE the queue, daylog, decorate and chain modules: the
            ;; zettapkg files those load `(require 'org-ql)', and
            ;; org-decorate's :init requires its package as soon as
            ;; org-capture is up -- with org-ql.el listed after it, batch
            ;; startup failed with "Cannot open load file: org-ql"
            ;; (measured 2026-09-13, ci-test on the dev tree at 422f10d).
            "org-super-agenda.el" "org-ql.el" "org-agenda.el" "org-other-agenda.el"
            ;; org-queue.el before org-gantt.el: the chart takes its
            ;; working-state vocabulary from the queue's, and reads the
            ;; queue's plan history for the planned rail.
            "org-queue.el" "org-gantt.el"
            ;; org-routine.el after org-queue.el: it derives the queue's
            ;; buckets from the routine table.  org-daylog.el after both:
            ;; its day log is drawn in the queue's buffer.
            "org-routine.el" "org-daylog.el" "org-decorate.el" "org-chain.el"
            "org-knowledge.el"
            "org-capture.el" "org-ref.el" "ob-mermaid.el"
            "pdf-tools.el" "biblio.el" "citar.el" "org-remark.el"
            "org-tree-slide.el" "org-transclusion.el"))
    (term . ("shell.el" "foreman.el" "foreman-conf.el" "vterm.el")))
  "Default load order for files within each module category.
Derived from the curated order in init-data.el.  Files on disk
but not listed here are appended alphabetically at the end.")

(defun zetta--module-files (category)
  "Return list of .el filenames in module CATEGORY directory.
Files are returned in the default load order defined in
`zetta--default-file-order', with any unlisted files appended
alphabetically."
  (let* ((dir (expand-file-name (symbol-name category) zetta-modules-dir))
         (default-order (alist-get category zetta--default-file-order))
         (disk-files (when (file-directory-p dir)
                       (cl-remove-if (lambda (f) (string-prefix-p "." f))
                                     (directory-files dir nil "\\.el\\'")))))
    (when disk-files
      (let* ((ordered (cl-remove-if-not (lambda (f) (member f disk-files))
                                        default-order))
             (remaining (cl-remove-if (lambda (f) (member f ordered))
                                      disk-files))
             (remaining-sorted (sort remaining #'string<)))
        (append ordered remaining-sorted)))))

(defun zetta--resolve-module-spec (category spec)
  "Resolve SPEC for CATEGORY into a list of \"category/file.el\" paths.

SPEC can be:
- t — load all .el files in the category directory (in default order)
- A list of symbols — load only those (e.g., (python yaml))
- A list with -prefixed symbols — load all except those (e.g., (-nyan-mode))"
  (let* ((all-files (zetta--module-files category))
         (cat-name (symbol-name category)))
    (cond
     ;; Load all files in default order
     ((eq spec t)
      (mapcar (lambda (f) (concat cat-name "/" f)) all-files))

     ;; Exclusion list (any element starts with -)
     ((and (listp spec)
           (cl-some (lambda (s) (string-prefix-p "-" (symbol-name s))) spec))
      (let ((excludes (mapcar (lambda (s)
                                (concat (substring (symbol-name s) 1) ".el"))
                              (cl-remove-if-not
                               (lambda (s) (string-prefix-p "-" (symbol-name s)))
                               spec))))
        (mapcar (lambda (f) (concat cat-name "/" f))
                (cl-remove-if (lambda (f) (member f excludes)) all-files))))

     ;; Inclusion list (load in specified order)
     ((listp spec)
      (mapcar (lambda (s) (format "%s/%s.el" cat-name (symbol-name s))) spec))

     (t (error "Invalid module spec for %s: %S" category spec)))))

(defun zetta--parse-module-specs (specs)
  "Parse SPECS into an alist of (CATEGORY . SPEC).
SPECS is a plist-like structure: :keyword [optional-list] :keyword ..."
  (let (result current-key)
    (dolist (item specs)
      (cond
       ((keywordp item)
        ;; Previous keyword with no list means \"load all\"
        (when current-key
          (push (cons (intern (substring (symbol-name current-key) 1)) t)
                result))
        (setq current-key item))
       ((listp item)
        ;; This list belongs to the current keyword
        (when current-key
          (push (cons (intern (substring (symbol-name current-key) 1)) item)
                result)
          (setq current-key nil)))
       (t (error "Unexpected element in zetta-modules! spec: %S" item))))
    ;; Handle trailing keyword with no list
    (when current-key
      (push (cons (intern (substring (symbol-name current-key) 1)) t)
            result))
    (nreverse result)))

(defun zetta--resolve-all-modules (module-alist)
  "Resolve MODULE-ALIST into a flat list of file paths to load.
Respects `zetta-module-load-order' for ordering."
  (let (result)
    ;; Load categories in defined order first
    (dolist (category zetta-module-load-order)
      (let ((spec (alist-get category module-alist)))
        (when spec
          (setq result (append result
                               (zetta--resolve-module-spec category spec))))))
    ;; Then load any categories not in the standard load order
    (dolist (entry module-alist)
      (unless (memq (car entry) zetta-module-load-order)
        (setq result (append result
                             (zetta--resolve-module-spec (car entry) (cdr entry))))))
    result))

(defmacro zetta-modules! (&rest specs)
  "Declare which modules to load.

Each argument is either:
- A keyword `:category` — loads all files in that module category
- A keyword `:category` followed by a list — loads only/except those files

Examples:

  ;; Load everything in all categories:
  (zetta-modules!
   :core
   :completion
   :ui
   :editor
   :lang
   :tools
   :app
   :org
   :term)

  ;; Selective loading:
  (zetta-modules!
   :core                          ; all core files
   :completion                    ; all completion files
   :ui (-nyan-mode -treemacs)     ; all ui except nyan-mode and treemacs
   :editor
   :lang (python yaml terraform)  ; only these language configs
   :tools (magit lsp docker)      ; only these tools
   :app (elfeed)                  ; only elfeed
   :org
   :term)"
  `(progn
     (setq zetta-modules (zetta--parse-module-specs ',specs))
     (setq user-files (zetta--resolve-all-modules zetta-modules))))

;;; Init-critical utility functions

(defun zetta--svg-available-p ()
  "Non-nil when this Emacs can render SVG images.
Nil on a build without librsvg (apt's emacs-nox, for one), where every
piece of SVG chrome would fail at its first render."
  (image-type-available-p 'svg))

(defvar zetta-module-conditions
  ;; The SVG chrome stack: mode line, header line, tab bar, tab line and
  ;; the margin gutter are all IMAGES, so a build that cannot render SVG
  ;; has nothing to show for them.  Three of these files use `:wait t',
  ;; which would block the elpaca queue on a package that can never draw.
  ;; The predicate, not a profile exclusion, so the same user config is
  ;; right on the GUI daily driver and on a headless box, and becomes
  ;; right again the day the headless box gets an SVG-capable build.
  (append
   (mapcar (lambda (file) (cons file #'zetta--svg-available-p))
           '("ui/svg-line.el" "ui/svg-lib.el" "ui/svg-margin.el"
             "ui/modeline-svg.el" "ui/header-line-svg.el"
             "ui/tab-bar-svg.el" "ui/tab-line-svg.el" "ui/poimap.el"))
   ;; corfu-terminal draws corfu's popup with overlays where a tty frame
   ;; cannot have a child frame.  Emacs 31 grew tty child frames (the
   ;; `tty-child-frames' feature, which corfu itself tests), and the
   ;; package then warns at load that it is not needed.  Skip it on that
   ;; capability, so CI's nox row (29.3) still exercises it.
   (list (cons "completion/corfu-terminal.el"
               (lambda () (not (featurep 'tty-child-frames))))))
  "Alist of (MODULE-FILE . PREDICATE) for conditionally loaded modules.

MODULE-FILE is the same \"category/file.el\" string used in `user-files'.
PREDICATE is called with no arguments; the module is loaded only when it
returns non-nil, and skipped silently otherwise.

This exists because some modules need a capability the running Emacs may
not have.  Guarding inside the file itself is the obvious alternative and
is wrong here: wrapping a file of definitions in `(when ...)' makes them
non-top-level, at which point `defsubst' stops inlining and
`defvar-local' warns -- and a pixel loop whose helpers stopped inlining
allocates per call, which is exactly the garbage-collection stall the
canvas work went to some trouble to remove.

Test the capability, not `emacs-major-version': it is what actually
decides, it stays correct for a backport, and it needs no revisiting when
the version number moves on.")

(defun zetta-module-supported-p (file)
  "Non-nil if module FILE should be loaded on this Emacs."
  (let ((pred (alist-get file zetta-module-conditions nil nil #'equal)))
    (or (null pred) (funcall pred))))

(defun zetta-load-config-file (file)
  "Load a module FILE relative to `zetta-modules-dir'."
  (interactive)
  (if (not (zetta-module-supported-p file))
      (message "%s (skipped: its capability predicate is nil on this Emacs %s build)"
               file emacs-version)
    (message file)
    (let* ((emacsdir (expand-file-name user-emacs-directory))
           (sourcefile-path (format "%smodules/%s" emacsdir file))
           (file-extension (file-name-extension file))
           (root (file-name-sans-extension file)))
      (cond
       ((string= "el" file-extension)
        ;; `load-file' takes an exact name, so it loaded every module from
        ;; SOURCE and the fresh .elc (and the .eln found through it) beside
        ;; each one went unused: 294 modules, 662 interpreted functions,
        ;; mode-line segments among them (OPTIMIZATIONS.org).  Prefer the
        ;; .elc when it is newer than the source; a stale one means the
        ;; source was edited, and compile-angel recompiles it on this load.
        ;; A bytecode load that signals falls back to the source for THIS
        ;; file only, so one bad module can no longer truncate the sequence.
        ;; What actually stopped the first attempt was not a bad module but
        ;; use-package's compile-time pre-load, which under elpaca turned
        ;; every compiled declaration into an eager load -- see the advice
        ;; and its comment in bootstrap-elpaca.el; the .elc must be built
        ;; with that advice in place (any `bin/zetta sync' or batch init is).
        (let ((elc (concat sourcefile-path "c")))
          (if (and (file-exists-p elc)
                   (file-newer-than-file-p elc sourcefile-path))
              (condition-case err
                  (load elc nil nil t)
                (error
                 (message "zetta: %s failed from bytecode (%S); loading the source"
                          file err)
                 (load sourcefile-path nil nil t)))
            (load sourcefile-path nil nil t))))
       ((string= "org" file-extension)
        (let* ((tanglefile-path (format "%smodules/tangled/%s.el" emacsdir root)))
          (org-babel-tangle-file sourcefile-path tanglefile-path)
          (load-file tanglefile-path)))))))

;; To check which form the modules loaded in (expect :as-elc 294, :as-source 0):
;;   (let ((e 0) (s 0))
;;     (dolist (h load-history)
;;       (when (and (stringp (car h)) (string-match-p "/modules/" (car h)))
;;         (if (string-suffix-p ".elc" (car h)) (cl-incf e) (cl-incf s))))
;;     (list :as-elc e :as-source s))

(defun zetta-touch-maybe (path)
  "Create file or directory at PATH if it doesn't already exist.
If PATH has an extension, creates a file; otherwise creates a directory."
  (if (file-exists-p path)
      (message "{%s} already exists" path)
    (if (string-match-p
         (regexp-quote ".")
         (file-name-nondirectory path))
        (progn
          (make-directory (file-name-directory path) t)
          (with-temp-file path (insert ""))
          (message "Created file: %s" path))
      (progn
        (make-directory path t)
        (message "Created directory: %s" path)))))

(provide 'bootstrap-modules)
;;; bootstrap-modules.el ends here
