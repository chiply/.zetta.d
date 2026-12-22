;;; face.el --- Configure face and frame settings -*- lexical-binding: t; -*-

(add-to-list 'default-frame-alist '(fullscreen . maximized))
(setq initial-frame-alist (quote ((fullscreen . maximized))))

;;; Frame padding -- the `spacious-padding' look, without the package.
;;
;; Prot's spacious-padding gets its spacing from three places: this frame
;; border, a wide right divider (see window.el) and a `:box' on the mode-line
;; and header-line faces.  The first two are plain frame parameters and are
;; taken here; the third is NOT usable in this config -- those bars are single
;; full-window-width SVG images, and a face box would eat horizontal space the
;; image does not know about, clipping the right-aligned segments.  Their
;; padding is done inside the renderers instead (`:pad'/`:pad-y' on each
;; svg-line spec), which is also the only way to pad the tab line at all,
;; since it draws through the `tab-line' face rather than the per-tab faces
;; spacious-padding boxes.
;;
;; Set through `default-frame-alist' rather than applied per frame: that
;; covers frames the daemon makes later (emacsclient, `make-frame') by
;; construction, which is the lifecycle a package would otherwise hand-roll
;; with `after-make-frame-functions' + `server-after-make-frame-hook'.
;; `frame-inner-width' excludes this border, so the frame-width SVG tab bar
;; still sizes correctly against it.

(defcustom zetta-frame-internal-border 15
  "Pixels of padding between the frame edge and its text area.
Emacs defaults to 2.  Also applied to existing frames when set through
`zetta-set-frame-internal-border'."
  :type 'integer :group 'zetta)

(defun zetta-set-frame-internal-border (&optional width)
  "Apply WIDTH (default `zetta-frame-internal-border') to new and live frames."
  (interactive (list (read-number "Internal border: " zetta-frame-internal-border)))
  (let ((w (or width zetta-frame-internal-border)))
    (setq zetta-frame-internal-border w)
    (setf (alist-get 'internal-border-width default-frame-alist) w)
    (dolist (f (frame-list))
      (set-frame-parameter f 'internal-border-width w))))

(zetta-set-frame-internal-border)

;; The border is painted with the `internal-border' face; unstyled it can fall
;; back to a colour that reads as a frame outline rather than as padding.
(add-to-list 'brushup-styles
             '(when (facep 'internal-border)
                (set-face-attribute 'internal-border nil :background brushup-bg))
             t)

;;; Hover -- a faint purple wash, whatever the theme
;;
;; Everything that lights up under the mouse goes through `highlight': the
;; tmuxel sidebar, the svg-line tab and mode lines, svg-margin, every
;; `mouse-face'.  Themes make it loud (ef-light: a mint green, #aaeccf), so
;; it is recomputed from the page on every theme change: the theme's ground
;; moved a few steps of lightness (darker on a light page, lighter on a dark
;; one) and tinted purple.  The text on it keeps its own colours.

(defcustom zetta-hover-hue 300.0
  "Hue of the hover wash, in degrees of CIE LCh (300 is a soft purple)."
  :type 'float :group 'zetta)

(defcustom zetta-hover-chroma 14.0
  "How coloured the hover wash is; 0 is a plain grey step."
  :type 'float :group 'zetta)

(defcustom zetta-hover-step '(5.0 . 9.0)
  "How far the hover wash is from the page, in L*, as (LIGHT . DARK).
A dark page needs the larger step to show the same difference."
  :type '(cons float float) :group 'zetta)

(defun zetta-hover--rgb (colour)
  "COLOUR as three 0..1 floats.
Hex is parsed by hand: without a GUI frame (batch, a tty frame on the
hub) `color-name-to-rgb' snaps every colour to the terminal's palette."
  (if (string-match "\\`#\\([[:xdigit:]]\\{2\\}\\)\\([[:xdigit:]]\\{2\\}\\)\\([[:xdigit:]]\\{2\\}\\)\\'" colour)
      (mapcar (lambda (i) (/ (string-to-number (match-string i colour) 16) 255.0))
              '(1 2 3))
    (color-name-to-rgb colour)))

(defun zetta-hover-colour (bg dark)
  "The hover wash for page colour BG, a dark page when DARK."
  (require 'color)
  (let* ((lab (apply #'color-srgb-to-lab (zetta-hover--rgb bg)))
         (l (if dark (+ (car lab) (cdr zetta-hover-step))
              (- (car lab) (car zetta-hover-step))))
         (rgb (apply #'color-lab-to-srgb
                     (color-lch-to-lab (max 0.0 (min 100.0 l)) zetta-hover-chroma
                                       (degrees-to-radians zetta-hover-hue)))))
    (apply #'color-rgb-to-hex
           (append (mapcar (lambda (v) (max 0.0 (min 1.0 v))) rgb) '(2)))))

(defun zetta-hover-style ()
  "Make `highlight' the faint purple wash for the current theme."
  (when-let* ((bg (or (bound-and-true-p brushup-bg)
                      (face-background 'default nil t)))
              ((zetta-hover--rgb bg)))
    (set-face-attribute 'highlight nil
                        :background (zetta-hover-colour bg (bound-and-true-p brushup-dark-p))
                        :foreground 'unspecified
                        :distant-foreground 'unspecified)))

(add-to-list 'brushup-styles '(zetta-hover-style) t)

(defun transparency (value)
  (interactive "nTransparency Value 0 - 100 opaque:")
  (set-frame-parameter (selected-frame) 'alpha value))
(transparency 93)

(defun zetta-theme-brushup ()
  (interactive)
  (setq prefix-help-command 'repeatable--versatile-C-h)
  (when debug-on-error
    (toggle-debug-on-error)
    (message "Debug-on-error is off"))
  (when (fboundp 'brushup)
    (brushup)))

(general-define-key
 :keymaps 'menu-theme-map
 "T" (** zetta-theme-brushup))

(general-define-key
 :keymaps 'menu-window-map
 "t" 'menu-theme-map
 "T" (** transparency))

(add-hook 'help-mode-hook (lambda () (text-scale-set -2)))
(add-hook 'Info-mode-hook (lambda () (text-scale-set -2)))
(add-hook 'calendar-mode-hook (lambda () (text-scale-set 2)))
;;; face.el ends here
