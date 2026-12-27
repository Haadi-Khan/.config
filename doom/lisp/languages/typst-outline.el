;;; typst-outline.el --- Org-style headings, indentation and folding for Typst -*- lexical-binding: t; -*-

(defvar jit-lock-start)
(defvar jit-lock-end)

(defvar-local haadi/typst-heading-icons-p t
  "Whether to show heading icons in place of = markers.")

(defun haadi/typst-update-heading-icon (level)
  "Refresh the icon on the current line, a heading of LEVEL or nil."
  (let ((pos (line-beginning-position))
        (eol (line-end-position)))
    (while (setq pos (text-property-any pos eol 'haadi/typst-icon t))
      (let ((next (next-single-property-change pos 'haadi/typst-icon nil eol)))
        (remove-text-properties pos next '(display nil haadi/typst-icon nil))
        (setq pos next)))
    (when (and level haadi/typst-heading-icons-p)
      (save-excursion
        (beginning-of-line)
        (when (looking-at "[ \t]*\\(=+[ \t]+\\)")
          (add-text-properties
           (match-beginning 1) (match-end 1)
           `(display ,(concat (nth (min (1- level)
                                        (1- (length haadi/heading-icons)))
                                   haadi/heading-icons)
                              " ")
             haadi/typst-icon t
             rear-nonsticky (display haadi/typst-icon))))))))

(defun haadi/typst-fontify-heading (level)
  "Apply LEVEL's heading face to all of the current line.
The mode skips quotes and markup inside headings, leaving them body-sized."
  (let ((pos (line-beginning-position))
        (eol (line-end-position))
        (face (intern (format "typst-ts-markup-header-face-%d" (min level 6))))
        (marker (intern (format "typst-ts-markup-header-indicator-face-%d"
                                (min level 6)))))
    (while (< pos eol)
      (let ((next (next-single-property-change pos 'face nil eol))
            (current (ensure-list (get-text-property pos 'face))))
        ;; Relative heights multiply, so never apply the face twice.
        (unless (or (memq face current) (memq marker current))
          (add-face-text-property pos next face t))
        (setq pos next)))))

(defun haadi/typst-toggle-heading-icons ()
  "Toggle between heading icons and the raw = markers."
  (interactive)
  (setq haadi/typst-heading-icons-p (not haadi/typst-heading-icons-p))
  (jit-lock-refontify))

(defvar haadi/typst-indent-per-level 2
  "Width of each virtual Typst outline level.")

(defun haadi/typst-heading-level-on-line ()
  "Return the Typst heading level of the current line, or nil.
Ignores lines starting with = in math, raw blocks and comments."
  (save-excursion
    (beginning-of-line)
    (when (looking-at "[ \t]*\\(=+\\)[ \t]")
      (let ((beg (match-beginning 1))
            (level (- (match-end 1) (match-beginning 1))))
        (when (equal (treesit-node-type
                      (treesit-node-parent (treesit-node-at beg 'typst)))
                     "heading")
          level)))))

(defun haadi/typst-containing-heading-level ()
  "Return the level of the heading containing the current line, or 0."
  (save-excursion
    (beginning-of-line)
    (let ((level (haadi/typst-heading-level-on-line)))
      (while (and (not level)
                  (re-search-backward "^[ \t]*=+[ \t]" nil t))
        (setq level (haadi/typst-heading-level-on-line)))
      (or level 0))))

(defun haadi/typst-indent-region (beg end)
  "Visually indent Typst from BEG to END like `org-indent-mode'."
  (save-match-data
    (save-excursion
      (save-restriction
        (widen)
        (goto-char end)
        (unless (bolp) (forward-line 1))
        (setq end (point))
        (goto-char beg)
        (forward-line 0)
        (let ((level (haadi/typst-containing-heading-level)))
          (with-silent-modifications
            (while (< (point) end)
              (let* ((heading (haadi/typst-heading-level-on-line))
                     (_ (when heading (setq level heading)))
                     ;; One column less per level than the body, as in Org.
                     (columns (if heading
                                  (* (1- level)
                                     (1- haadi/typst-indent-per-level))
                                (* level haadi/typst-indent-per-level)))
                     (indent (propertize (make-string columns ?\s)
                                         'haadi/typst-indent t))
                     (wrap (get-text-property (point) 'wrap-prefix))
                     ;; Keep adaptive-wrap's prefix, minus any indentation
                     ;; we added on an earlier pass.
                     (wrap (if (stringp wrap)
                               (substring wrap
                                          (or (text-property-any
                                               0 (length wrap)
                                               'haadi/typst-indent nil wrap)
                                              (length wrap)))
                             ""))
                     (next-line (line-beginning-position 2)))
                (haadi/typst-update-heading-icon heading)
                (when heading (haadi/typst-fontify-heading heading))
                (add-text-properties
                 (point) next-line
                 `(line-prefix ,indent wrap-prefix ,(concat indent wrap)))
                (goto-char next-line)))))))))

(defun haadi/typst-indent-extend-region (start end _old-len)
  "Extend refontification from START through the next heading after END."
  (save-excursion
    (goto-char (max end (or (bound-and-true-p jit-lock-end) end)))
    (forward-line 1)
    (while (and (not (eobp))
                (not (haadi/typst-heading-level-on-line)))
      (forward-line 1))
    (setq jit-lock-start (min start (or (bound-and-true-p jit-lock-start) start))
          jit-lock-end (point))))

(defun haadi/typst-enable-org-indentation ()
  "Enable Org-style virtual indentation in the current Typst buffer."
  (add-hook 'jit-lock-after-change-extend-region-functions
            #'haadi/typst-indent-extend-region t t)
  ;; Run after adaptive-wrap so its continuation prefix is preserved.
  (add-hook 'jit-lock-functions #'haadi/typst-indent-region 100 t)
  (jit-lock-register #'haadi/typst-indent-region))

(defun haadi/typst-outline-search (&optional bound move backward looking-at)
  "Find Typst headings for outline folding; see `outline-search-function'.
Unlike the mode's regexp, skips = lines in math, raw blocks and comments."
  (if looking-at
      (and (haadi/typst-heading-level-on-line)
           (looking-at "[ \t]*=+[ \t]"))
    (let ((start (point))
          found)
      (while (and (not found)
                  (if backward
                      (re-search-backward "^[ \t]*=+[ \t]" bound t)
                    (re-search-forward "^[ \t]*=+[ \t]" bound t)))
        (setq found (save-match-data (haadi/typst-heading-level-on-line))))
      (cond (found t)
            (move (goto-char (or bound (if backward (point-min) (point-max))))
                  nil)
            (t (goto-char start) nil)))))

(defun haadi/typst-enable-folding ()
  "Make outline folding use real Typst headings."
  (setq-local outline-search-function #'haadi/typst-outline-search
              outline-level (lambda ()
                              (or (haadi/typst-heading-level-on-line) 1))))

(defun haadi/typst-cycle ()
  "Fold the heading at point, or run the usual Typst TAB action."
  (interactive)
  (if (haadi/typst-heading-level-on-line)
      (outline-cycle)
    (call-interactively #'typst-ts-editing-cycle)))
