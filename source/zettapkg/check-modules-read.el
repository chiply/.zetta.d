;;; check-modules-read.el --- Every module reads as Lisp to its end -*- lexical-binding: t; -*-

;; Run from the repository's root by run-tests.sh:
;;
;;   emacs -Q --batch -l source/zettapkg/check-modules-read.el
;;
;; smoke-modules.el loads only the org modules; a paren left open in
;; any other shows only when Emacs starts.  This reads every form of
;; every file under modules/ and exits 1, naming the files, when one
;; does not read to its end.

;;; Code:

(let ((dir (or (pop command-line-args-left) "modules"))
      bad)
  (dolist (file (directory-files-recursively dir "\\.el\\'"))
    (with-temp-buffer
      (insert-file-contents file)
      ;; So that `forward-comment' knows a ; comment.
      (set-syntax-table emacs-lisp-mode-syntax-table)
      (goto-char (point-min))
      (let ((start (point)))
        (condition-case err
            (while t
              (forward-comment (buffer-size))
              (setq start (point))
              (read (current-buffer)))
          ;; At the end, or inside a form left open: then where that
          ;; form began is not the end.
          (end-of-file (unless (= start (point-max)) (push file bad)))
          (error (push (format "%s: %S" file err) bad))))))
  (if bad
      (progn (princ (format "%d not read: %s\n" (length bad) (string-join (nreverse bad) ", ")))
             (kill-emacs 1))
    (princ "all read\n")))

;;; check-modules-read.el ends here
