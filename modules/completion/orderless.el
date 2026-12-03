;;; orderless.el --- Configure orderless -*- lexical-binding: t; -*-

(use-package orderless
  :init
  ;; style dispatchers
  ;; All accept the dispatcher character as either prefix OR suffix of
  ;; the component, mirroring orderless's built-in `orderless-affix-dispatch'.

  (defun flex-if-twiddle (pattern _index _total)
    (cond
     ((string-prefix-p "~" pattern)
      `(orderless-flex . ,(substring pattern 1)))
     ((string-suffix-p "~" pattern)
      `(orderless-flex . ,(substring pattern 0 -1)))))

  (defun annotation-if-at (pattern _index _total)
    "Annotation-match `@P' or `P@'; flex-annotation-match `@~P', `~P@',
`@P~', or `P~@' (the inner `~' may also sit at either end)."
    (let ((rest
           (cond
            ((string-prefix-p "@" pattern) (substring pattern 1))
            ((string-suffix-p "@" pattern) (substring pattern 0 -1)))))
      (when rest
        (cond
         ((string-prefix-p "~" rest)
          (let ((re (mapconcat (lambda (c) (regexp-quote (char-to-string c)))
                               (string-to-list (substring rest 1)) ".*")))
            `(orderless-annotation . ,re)))
         ((string-suffix-p "~" rest)
          (let ((re (mapconcat (lambda (c) (regexp-quote (char-to-string c)))
                               (string-to-list (substring rest 0 -1)) ".*")))
            `(orderless-annotation . ,re)))
         (t `(orderless-annotation . ,rest))))))

  (defun my/orderless-dispatcher-initialism (pattern _index _total)
    (cond
     ((string-prefix-p "`" pattern)
      `(orderless-initialism . ,(substring pattern 1)))
     ((string-suffix-p "`" pattern)
      `(orderless-initialism . ,(substring pattern 0 -1)))))

  (defun without-if-bang (pattern _index _total)
    (cond
     ((equal "!" pattern)
      '(orderless-literal . ""))
     ((string-prefix-p "!" pattern)
      `(orderless-without-literal . ,(substring pattern 1)))
     ((string-suffix-p "!" pattern)
      `(orderless-without-literal . ,(substring pattern 0 -1)))))

  ;; NOTE important for things like search candidates with whitespace
  ;; or annotations with whitespace -- note that if the default " " is
  ;; used, it's more difficult to match patterns that contain
  ;; spaces. "," is safe as it is rarely if ever used in search
  ;; strings
  ;; Spaces around the comma belong to the separator: "foo, @bar" is
  ;; "foo" and "@bar", not "foo" and " @bar" (which would match the
  ;; candidate for a literal " @bar" and empty the list).  Spaces
  ;; inside a component still match literally.
  (setq orderless-component-separator " *, *")
  ;; orderless config
  (setq orderless-matching-styles '(orderless-regexp)
        ;; annotation-if-at must precede flex-if-twiddle: with suffix
        ;; support added, a compound like `@PATTERN~' (annotation+flex)
        ;; would otherwise fire flex on the trailing `~' before
        ;; annotation gets a chance to claim the leading `@'.
        orderless-style-dispatchers '(my/orderless-dispatcher-initialism
                                      annotation-if-at
                                      flex-if-twiddle
                                      without-if-bang)
        completion-styles '(orderless basic)
        completion-category-defaults nil
        completion-category-overrides '((file (styles basic partial-completion))))
  ;; to plase corfu
  (add-to-list 'completion-styles-alist
               '(tab completion-basic-try-completion ignore
                     "Completion style which provides TAB completion only."))
  ;; NOTE also gets set in prescient
  (setq completion-styles '(tab orderless basic))

  ;; Highlight "@" (annotation) matches in the annotation itself.
  ;; Orderless filters on annotations but only highlights the
  ;; candidate; this colours the annotation Vertico shows, with the
  ;; same faces, re-dispatching each component through
  ;; `annotation-if-at' so the highlight follows the matching rules.
  (defun zetta-orderless--annotation-regexps (input)
    "Return (INDEX . REGEXP) for INPUT's annotation (\"@\") components.
INDEX is the component's position in INPUT, which picks its face."
    (cl-loop for comp in (split-string input orderless-component-separator t)
             for i from 0
             for res = (annotation-if-at comp i 0)
             when (and (eq (car-safe res) 'orderless-annotation)
                       (not (string-empty-p (cdr res))))
             collect (cons i (cdr res))))

  (defun zetta-orderless--highlight-annotation (str regexps)
    "Return a copy of STR with each match of REGEXPS highlighted.
REGEXPS holds (INDEX . REGEXP) pairs."
    (let ((str (copy-sequence str))
          (n (length orderless-match-faces)))
      (cl-loop for (i . re) in regexps do
               (let ((case-fold-search
                      ;; Smart case, as orderless matches.
                      (let ((case-fold-search nil))
                        (not (string-match-p "[[:upper:]]" re))))
                     (start 0))
                 (ignore-errors          ; a half-typed regexp
                   (while (and (< start (length str))
                               (string-match re str start))
                     (let ((b (match-beginning 0)) (e (match-end 0)))
                       (when (< b e)
                         (add-face-text-property
                          b e (aref orderless-match-faces (mod i n)) nil str))
                       (setq start (max e (1+ b))))))))
      str))

  (defun zetta-orderless--affixate-highlight (rows)
    "Highlight annotation matches in Vertico's affixated ROWS."
    (if-let* (((minibufferp))
              (regexps (zetta-orderless--annotation-regexps
                        (minibuffer-contents-no-properties))))
        (mapcar (lambda (row)
                  (pcase-let ((`(,cand ,prefix ,suffix) row))
                    (list cand prefix
                          (zetta-orderless--highlight-annotation suffix regexps))))
                rows)
      rows))

  (with-eval-after-load 'vertico
    (advice-add 'vertico--affixate :filter-return
                #'zetta-orderless--affixate-highlight))
  )
;;; orderless.el ends here
