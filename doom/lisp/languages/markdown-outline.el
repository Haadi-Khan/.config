;;; markdown-outline.el --- Org-style headings, indentation and lists for Markdown -*- lexical-binding: t; -*-

(defvar jit-lock-start)
(defvar jit-lock-end)

(defvar-local haadi/markdown-indent-per-level
    (if (boundp 'org-indent-indentation-per-level)
        org-indent-indentation-per-level
      2)
  "Width of each virtual Markdown outline level.")

(defun haadi/markdown-heading-level-at-point ()
  "Return the Markdown heading level at point, or nil."
  (when (markdown-heading-at-point)
    (markdown-outline-level)))

(defun haadi/markdown-containing-heading-level ()
  "Return the level of the heading containing point."
  (or (haadi/markdown-heading-level-at-point)
      (save-excursion
        (let ((change (previous-single-property-change
                       (line-beginning-position) 'markdown-heading
                       nil (point-min))))
          (when (> change (point-min))
            (goto-char (1- change))
            (haadi/markdown-heading-level-at-point))))))

(defun haadi/markdown-strip-indent-prefix (prefix)
  "Remove our virtual indentation from PREFIX."
  (if (and (stringp prefix)
           (> (length prefix) 0)
           (get-text-property 0 'haadi/markdown-indent prefix))
      (substring prefix
                 (or (next-single-property-change
                      0 'haadi/markdown-indent prefix)
                     (length prefix)))
    prefix))

(defun haadi/markdown-indent-region (beg end)
  "Visually indent Markdown from BEG to END like `org-indent-mode'."
  (save-match-data
    (save-excursion
      (save-restriction
        (widen)
        (goto-char beg)
        (forward-line 0)
        (setq beg (point))
        (goto-char end)
        (unless (bolp) (forward-line 1))
        (setq end (point))
        (goto-char beg)
        (let ((level (haadi/markdown-containing-heading-level)))
          (with-silent-modifications
            (while (< (point) end)
              (let* ((heading-level (haadi/markdown-heading-level-at-point))
                     (_ (when heading-level (setq level heading-level)))
                     ;; Markdown # is the title; ## maps to Org's *,
                     ;; ### to **, and so on.
                     (columns
                      (if (not markdown-hide-markup)
                          0
                        (if heading-level
                            (* (max 0 (- level 2))
                               (max 0 (1- haadi/markdown-indent-per-level)))
                          (* (max 0 (1- (or level 1)))
                             haadi/markdown-indent-per-level))))
                     (indent (propertize (make-string columns ?\s)
                                        'haadi/markdown-indent t))
                     (old-wrap (haadi/markdown-strip-indent-prefix
                                (get-text-property (point) 'wrap-prefix)))
                     (next-line (line-beginning-position 2)))
                (add-text-properties
                 (point) next-line
                 `(line-prefix ,indent
                   wrap-prefix ,(if (stringp old-wrap)
                                    (concat indent old-wrap)
                                  indent)))
                (goto-char next-line)))))))))

(defun haadi/markdown-indent-extend-region (start end _old-len)
  "Extend refontification through the next heading after END."
  (when markdown-hide-markup
    (save-excursion
      (goto-char (or (bound-and-true-p jit-lock-end) end))
      (while (and (re-search-forward markdown-regex-header nil t)
                  (markdown-code-block-at-pos (match-beginning 0))))
      (when (match-beginning 0)
        (setq jit-lock-start
              (min (or (bound-and-true-p jit-lock-start) start) start)
              jit-lock-end (line-beginning-position 2))))))

(defun haadi/markdown-enable-org-indentation ()
  "Enable Org-style virtual indentation in the current Markdown buffer."
  (add-hook 'jit-lock-after-change-extend-region-functions
            #'haadi/markdown-indent-extend-region t t)
  ;; Register after font-lock and adaptive-wrap so we can preserve its
  ;; continuation prefix while adding the outline indentation.
  (add-hook 'jit-lock-functions #'haadi/markdown-indent-region t t)
  (jit-lock-register #'haadi/markdown-indent-region)
  (font-lock-flush))

(defun haadi/markdown-indent-list-item-or-cycle ()
  "Indent the list item at point, or run the usual Markdown TAB action."
  (interactive)
  (if (markdown-list-item-at-point-p)
      (markdown-demote-list-item)
    (markdown-cycle)))

(defun haadi/markdown-outdent-list-item-or-cycle ()
  "Outdent the list item at point, or run the usual Markdown Shift-TAB action."
  (interactive)
  (if (markdown-list-item-at-point-p)
      (markdown-promote-list-item)
    (markdown-shifttab)))

(defun haadi/markdown-atx-heading-level-on-line ()
  "Return the ATX heading level of the current line, or nil."
  (save-excursion
    (beginning-of-line)
    (when (and (looking-at "[ ]\\{0,3\\}\\(#\\{1,6\\}\\)\\(?:[ \t]+\\|$\\)")
               (not (markdown-code-block-at-point-p)))
      (length (match-string-no-properties 1)))))

(defun haadi/markdown-continue-heading ()
  "Insert a sibling after the ATX heading's subtree at point.
Outside an ATX heading, insert a normal Markdown-aware newline."
  (interactive)
  (let ((normal-state-p (eq (bound-and-true-p evil-state) 'normal)))
    (if-let ((level (haadi/markdown-atx-heading-level-on-line)))
        (progn
          ;; A sibling belongs after all deeper headings nested beneath the
          ;; current one, and before the next heading at this level or above.
          (forward-line 1)
          (while (and (not (eobp))
                      (let ((next-level
                             (haadi/markdown-atx-heading-level-on-line)))
                        (or (null next-level) (> next-level level))))
            (forward-line 1))
          (unless (bolp)
            (newline))
          (insert (make-string level ?#) " ")
          (unless (eobp)
            (save-excursion (insert "\n"))))
      (markdown-enter-key))
    (when normal-state-p
      (evil-insert-state))))

(defun haadi/markdown-insert-demote-heading-or-tab ()
  "Demote the current heading, or perform the usual Markdown TAB action."
  (interactive)
  (if-let ((level (haadi/markdown-atx-heading-level-on-line)))
      (when (< level 6)
        (save-excursion
          (beginning-of-line)
          (skip-chars-forward " ")
          (insert "#")))
    (haadi/markdown-indent-list-item-or-cycle)))

(defun haadi/markdown-insert-promote-heading-or-shifttab ()
  "Promote the current heading, or perform the usual Markdown Shift-TAB action."
  (interactive)
  (if-let ((level (haadi/markdown-atx-heading-level-on-line)))
      (when (> level 1)
        (save-excursion
          (beginning-of-line)
          (skip-chars-forward " ")
          (delete-char 1)))
    (haadi/markdown-outdent-list-item-or-cycle)))

(defun haadi/markdown-fontify-heading-icon-a (fn last)
  "Show an Org-style level icon when FN fontifies a heading before LAST."
  (when (funcall fn last)
    (when (and markdown-hide-markup
               (match-beginning 4))
      (let ((level (markdown-outline-level)))
        ;; Level one is the document title; Org-style heading icons begin
        ;; with level two.
        (when (> level 1)
          (let ((icon (nth (min (- level 2)
                                (1- (length haadi/heading-icons)))
                           haadi/heading-icons)))
            (add-text-properties
             (match-beginning 4) (match-end 4)
             `(display ,(concat icon " ")
               face ,(intern (format "markdown-header-face-%d" level))))))))
    t))
