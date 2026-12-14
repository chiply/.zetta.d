;;; hywiki-aka.el --- HyWiki pages, also known as...  -*- lexical-binding: t -*-
(require 'hyperbole)

(defmacro hywiki-aka--searching (&rest body)
  "Run BODY ignoring case, with standard word boundaries.
Org and text modes count ' as part of a word, so an alias in 'Rache' or
Holmes's had no word boundary to match at."
  `(let ((case-fold-search t)) (with-syntax-table (standard-syntax-table) ,@body)))

(defun hywiki-aka-alist ()
  "Return ((ALIAS . WIKIWORD) ...) from the * Aliases heading of every page.
Each page's own name is an alias too, so it also matches in any case."
  (let (alist)
    ;; Skip dotfiles, e.g. Emacs lock files like .#Page.org
    (dolist (page (directory-files hywiki-directory t "\\`[^.#].*\\.org\\'") alist)
      (push (cons (file-name-base page) (file-name-base page)) alist)
      (with-temp-buffer
        (ignore-errors (insert-file-contents page))
        (when (re-search-forward "^\\* Aliases$" nil t)
          (let ((end (save-excursion (or (re-search-forward "^\\*" nil t) (point-max)))))
            (while (re-search-forward "^- \\(.+\\)$" end t)
              (push (cons (match-string 1) (file-name-base page)) alist))))))))

(defun hywiki-aka-regexp (alist)
  "Match any alias in ALIST, longest first; a space also matches a line break."
  (concat "\\<\\(?:" (mapconcat (lambda (a) (string-replace " " "[[:space:]]+" (regexp-quote a)))
                                (sort (mapcar #'car alist) (lambda (a b) (> (length a) (length b))))
                                "\\|")
          "\\)\\>"))

(defun hywiki-aka-create (text)
  "Open TEXT's page, e.g. \"brain-attic\" -> BrainAttic, and list TEXT as an alias."
  (deactivate-mark)
  (setq text (string-join (split-string text) " "))
  (hywiki-find-referent (mapconcat #'upcase-initials (split-string text "[^[:alnum:]]+" t) ""))
  (goto-char (point-min))
  (unless (re-search-forward (concat "^- " (regexp-quote text) "$") nil t)
    (if (re-search-forward "^\\* Aliases$" nil t)
        (org-end-of-subtree t)
      (goto-char (point-max))
      (insert (if (bolp) "" "\n") "* Aliases"))
    (insert "\n- " text)
    (save-buffer)))

(defun hywiki-aka-at-point (alist)
  "Return the ALIST alias at point, spaces normalised, or nil; sets match data."
  (hywiki-aka--searching
    (when (and alist (thing-at-point-looking-at (hywiki-aka-regexp alist) 80))
      (string-join (split-string (match-string-no-properties 0)) " "))))

(defib hywiki-aka ()
  "Action Key on an alias opens its HyWiki page."
  (let* ((alist (hywiki-aka-alist)) (alias (hywiki-aka-at-point alist)))
    (when alias
      (ibut:label-set alias (match-beginning 0) (match-end 0))
      (hact 'hywiki-find-referent (cdr (assoc-string alias alist t))))))

(defun hywiki-aka-rolo (word)
  "Show HyRolo entries that mention WORD or any of its aliases, in any case.
WORD is this HyWiki page's, else the alias or WikiWord at point."
  (interactive
   (let ((alist (hywiki-aka-alist)))
     (list (or (and (hywiki-in-page-p) (file-name-base buffer-file-name))
               (cdr (assoc-string (hywiki-aka-at-point alist) alist t))
               (hywiki-word-at-point)
               (user-error "No HyWiki page, WikiWord or alias here")))))
  (let ((re (hywiki-aka-regexp
             (cons (list word) (seq-filter (lambda (a) (equal (cdr a) word))
                                           (hywiki-aka-alist))))))
    ;; HyRolo searches each file in its own Org buffer, where ' is a word
    ;; character, so swap \< \> for non-alphanumeric bounds ('Rache' too).
    ;; Last arg t: an Emacs regexp, so skip the ripgrep prefilter.
    (hyrolo-grep (concat "\\(?:^\\|[^[:alnum:]]\\)" (substring re 2 -2) "\\(?:[^[:alnum:]]\\|$\\)")
                 nil nil nil nil nil t)))

(defun hywiki-aka-action-key ()
  "With a selection, make it a HyWiki page; otherwise press the Action Key."
  (interactive)
  (if (use-region-p)
      (hywiki-aka-create (buffer-substring-no-properties (region-beginning) (region-end)))
    (call-interactively #'hkey-either)))

;; Highlight with font-lock, not overlays: HyWiki deletes overlays in its
;; face as you type, and font-lock re-highlights new text as you type.
(defvar hywiki-aka--regexp nil "Regexp matching every alias, or nil.")

(defun hywiki-aka--match (limit)
  "Font-lock matcher: find the next alias before LIMIT."
  (and hywiki-aka--regexp
       (hywiki-aka--searching (re-search-forward hywiki-aka--regexp limit t))))

(defun hywiki-aka-fontify ()
  "Highlight aliases in this buffer like WikiWords.
Runs after the mode's own rules, adding to their faces: run first, and
Org won't style a heading that already has an alias styled in it."
  (font-lock-add-keywords nil '((hywiki-aka--match 0 hywiki-word-face prepend)) 'append)
  (font-lock-flush))

;; EPUBs (nov) and web pages (eww) keep their own styling, so font-lock
;; would wipe it, and HyRolo results run without font-lock; use overlays
;; in all three.  Face is a list so HyWiki's cleanup, which matches the
;; bare face symbol, leaves these overlays alone.
(defun hywiki-aka-overlay ()
  "Highlight aliases in this buffer with overlays."
  (remove-overlays nil nil 'hywiki-aka t)
  (when hywiki-aka--regexp
    (save-excursion
      (goto-char (point-min))
      (hywiki-aka--searching
        (while (re-search-forward hywiki-aka--regexp nil t)
          (let ((ov (make-overlay (match-beginning 0) (match-end 0))))
            (overlay-put ov 'hywiki-aka t)
            (overlay-put ov 'face (list hywiki-word-face))))))))

(defun hywiki-aka-refresh (&rest _)
  "Re-read every page's aliases and re-highlight every buffer that shows them."
  (setq hywiki-aka--regexp (when-let* ((alist (hywiki-aka-alist))) (hywiki-aka-regexp alist)))
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (cond ((derived-mode-p 'org-mode 'text-mode) (hywiki-aka-fontify))
            ((derived-mode-p 'nov-mode 'eww-mode 'hyrolo-mode 'embark-collect-mode
                             'occur-mode 'grep-mode)
             (hywiki-aka-overlay))))))

(defun hywiki-aka-overlay-when-shown ()
  "Highlight aliases each time this buffer is shown in a window.
Embark fills its collect and export buffers before showing them."
  (add-hook 'window-buffer-change-functions (lambda (_) (hywiki-aka-overlay)) nil t))

(hkey-set-key (kbd "s-H") #'hywiki-aka-action-key)
(add-hook 'text-mode-hook #'hywiki-aka-fontify)    ; Org derives from text-mode
(add-hook 'nov-post-html-render-hook #'hywiki-aka-overlay) ; each EPUB chapter
(add-hook 'eww-after-render-hook #'hywiki-aka-overlay 90) ; each page, after eww-readable
(add-hook 'hyrolo-display-hook #'hywiki-aka-overlay)        ; each rolo search
(dolist (hook '(embark-collect-mode-hook occur-mode-hook grep-mode-hook)) ; Embark
  (add-hook hook #'hywiki-aka-overlay-when-shown))
(add-hook 'after-save-hook #'hywiki-aka-refresh)   ; e.g. a page's * Aliases changed
(hywiki-aka-refresh)
;;; hywiki-aka.el ends here
