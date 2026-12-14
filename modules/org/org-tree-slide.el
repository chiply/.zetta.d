;;; org-tree-slide.el --- Configure org-tree-slide -*- lexical-binding: t; -*-

;; Slides: C-j next heading, C-k previous.  The stock C-< / C-> are
;; removed so Embark keeps them.  While a slideshow plays, the buffer
;; drops its editing furniture (see `zetta-slide-start'); stopping puts
;; it all back.

(defvar zetta-slide-modes
  '(display-line-numbers-mode display-fill-column-indicator-mode
    trailing-newline-indicator-mode svg-margin-mode tab-line-mode)
  "Buffer-local modes switched off while a slideshow plays.")

(defvar-local zetta-slide--restore nil
  "Functions that undo `zetta-slide-start' in this buffer.")

(defun zetta-slide-start ()
  "Strip line numbers, margins, tab and header lines from the slide buffer.
Also remaps `hl-line' without its underline: org-tree-slide draws title,
date and breadcrumbs as one tall line at point, and the hl-line underline
(:extend t) ruled every row of it."
  (dolist (mode zetta-slide-modes)
    (when (and (boundp mode) (symbol-value mode))
      (funcall mode -1)
      (push (lambda () (funcall mode 1)) zetta-slide--restore)))
  (let ((cookie (face-remap-add-relative 'hl-line :underline nil))
        (local (local-variable-p 'header-line-format))
        (header header-line-format))
    (push (lambda ()
            (face-remap-remove-relative cookie)
            (if local
                (setq header-line-format header)
              (kill-local-variable 'header-line-format)))
          zetta-slide--restore))
  (setq-local header-line-format nil))

(defun zetta-slide-stop ()
  "Undo `zetta-slide-start'."
  (mapc #'funcall zetta-slide--restore)
  (setq zetta-slide--restore nil))

(defun zetta-slide--tidy-header (&rest _)
  "Rebuild the slide header: the title, then the parent headings as an outline.
Stock org-tree-slide shows title, date and a one-line `A > B' breadcrumb.
Here each parent is shown as it appears in the buffer, stars, face and
overline included, so the slide's own heading reads as the next line of
that outline.  The overlay also hides the heading's first star and
adds a space in its place; show the star instead.
Ignores the header's BLANK-LINES argument, which only the slide-in
effect varies, so that effect is off."
  (when-let* ((ov org-tree-slide--header-overlay)
              ((and org-tree-slide-header org-tree-slide-breadcrumbs))
              (header (overlay-get ov 'display))
              (title (substring header 0 (string-search "\n" header))))
    (let (parents)
      (save-excursion
        (save-restriction
          (widen)
          (goto-char (overlay-start ov))
          (while (org-up-heading-safe)
            (font-lock-ensure (pos-bol) (pos-eol))
            (push (buffer-substring (pos-bol) (pos-eol)) parents))))
      (overlay-put ov 'display (concat title "\n\n" (mapconcat (lambda (h) (concat h "\n")) parents))))
    (overlay-put ov 'after-string (buffer-substring (overlay-start ov) (overlay-end ov)))))

(use-package org-tree-slide
  :after org
  ;; No slide-in: it re-animates parent headings already on screen
  :custom (org-tree-slide-slide-in-effect nil)
  :hook ((org-tree-slide-play . zetta-slide-start)
         (org-tree-slide-stop . zetta-slide-stop))
  :config
  ;; Title block shouldn't pick up the heading overline it sits on
  (set-face-attribute 'org-tree-slide-header-overlay-face nil
                      :overline nil :underline nil :extend nil)
  (advice-add 'org-tree-slide--set-slide-header :after #'zetta-slide--tidy-header)
  (keymap-unset org-tree-slide-mode-map "C-<" t)
  (keymap-unset org-tree-slide-mode-map "C->" t)
  (keymap-set org-tree-slide-mode-map "C-j" #'org-tree-slide-move-next-tree)
  (keymap-set org-tree-slide-mode-map "C-k" #'org-tree-slide-move-previous-tree)
  ;; Evil's Org keys bind C-j/C-k too; a minor-mode key outranks them,
  ;; but Evil only picks one up when it rebuilds its keymaps, which
  ;; toggling the mode doesn't trigger, so rebuild them ourselves
  (with-eval-after-load 'evil
    (evil-define-minor-mode-key '(normal visual motion) 'org-tree-slide-mode
      (kbd "C-j") #'org-tree-slide-move-next-tree
      (kbd "C-k") #'org-tree-slide-move-previous-tree)
    (add-hook 'org-tree-slide-mode-hook #'evil-normalize-keymaps)))
;;; org-tree-slide.el ends here
