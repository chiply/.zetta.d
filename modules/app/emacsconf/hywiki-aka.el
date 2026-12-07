;;; hywiki-aka.el --- HyWiki pages, also known as...  -*- lexical-binding: t -*-
(require 'hyperbole)

(defun hywiki-aka-alist ()
  "Return ((ALIAS . WIKIWORD) ...) from the * Aliases heading of every page."
  (let (alist)
    ;; Skip dotfiles, e.g. Emacs lock files like .#Page.org
    (dolist (page (directory-files hywiki-directory t "\\`[^.#].*\\.org\\'") alist)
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

(defib hywiki-aka ()
  "Action Key on an alias opens its HyWiki page."
  (let ((alist (hywiki-aka-alist)) (case-fold-search t))
    (when (and alist (thing-at-point-looking-at (hywiki-aka-regexp alist) 80))
      (let ((alias (string-join (split-string (match-string-no-properties 0)) " ")))
        (ibut:label-set alias (match-beginning 0) (match-end 0))
        (hact 'hywiki-find-referent (cdr (assoc-string alias alist t)))))))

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
       (let ((case-fold-search t)) (re-search-forward hywiki-aka--regexp limit t))))

(defun hywiki-aka-fontify ()
  "Highlight aliases in this buffer like WikiWords."
  (font-lock-add-keywords nil '((hywiki-aka--match 0 hywiki-word-face prepend)))
  (font-lock-flush))

;; EPUBs (nov-mode) keep their own styling, so font-lock would wipe it, and
;; HyRolo results run without font-lock; use overlays in both.  Face is a list so HyWiki's cleanup, which matches the bare
;; face symbol, leaves these overlays alone.
(defun hywiki-aka-overlay ()
  "Highlight aliases in this buffer with overlays."
  (remove-overlays nil nil 'hywiki-aka t)
  (when hywiki-aka--regexp
    (save-excursion
      (goto-char (point-min))
      (let ((case-fold-search t))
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
            ((derived-mode-p 'nov-mode 'hyrolo-mode) (hywiki-aka-overlay))))))

(hkey-set-key (kbd "s-H") #'hywiki-aka-action-key)
(add-hook 'text-mode-hook #'hywiki-aka-fontify)    ; Org derives from text-mode
(add-hook 'nov-post-html-render-hook #'hywiki-aka-overlay) ; each EPUB chapter
(add-hook 'hyrolo-display-hook #'hywiki-aka-overlay)        ; each rolo search
(add-hook 'after-save-hook #'hywiki-aka-refresh)   ; e.g. a page's * Aliases changed
(hywiki-aka-refresh)
;;; hywiki-aka.el ends here
