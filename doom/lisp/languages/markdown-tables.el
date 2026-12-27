;;; markdown-tables.el --- Table display and cell editing for Markdown -*- lexical-binding: t; -*-

(defvar edit-indirect-guess-mode-function)
(defvar edit-indirect-before-commit-hook)

(defun haadi/markdown-table-pretty-at-point-p ()
  "Return non-nil when point is covered by a wrapped table view."
  (seq-some (lambda (ov)
              (overlay-get ov 'markdown-table-wrap-pretty-display))
            (overlays-at (point))))

(defun haadi/markdown-table-valign-source-only (fn &optional force go-to-end)
  "Run Valign FN only on source tables, forwarding FORCE and GO-TO-END."
  (if (and (derived-mode-p 'markdown-mode)
           (haadi/markdown-table-pretty-at-point-p))
      (when go-to-end (goto-char (markdown-table-end)))
    (funcall fn force go-to-end)))

(defun haadi/markdown-table-clear-valign (beg end &rest _)
  "Remove source alignment before rendering the table from BEG to END."
  (when (bound-and-true-p valign-mode)
    (valign--clean-text-property beg end)))

(defun haadi/markdown-table-reveal ()
  "Reveal the current table without modifying its source."
  (when (and (derived-mode-p 'markdown-mode)
             (markdown-table-at-point-p))
    (dolist (ov (overlays-in (markdown-table-begin) (markdown-table-end)))
      (when (overlay-get ov 'markdown-table-wrap-pretty-display)
        (delete-overlay ov)))))

(defun haadi/markdown-table-render ()
  "Render the current table after leaving Insert state."
  (when (and (bound-and-true-p markdown-table-wrap-pretty-mode)
             (markdown-table-at-point-p))
    (save-excursion
      (markdown-table-wrap-pretty-region
       (markdown-table-begin) (markdown-table-end)))))

(defun haadi/markdown-table-before-command ()
  "Reveal table source before navigating or changing its structure."
  (when (or (and (string-prefix-p "markdown-table-" (symbol-name this-command))
                 (not (string-prefix-p "markdown-table-wrap-"
                                       (symbol-name this-command))))
            (memq this-command
                  '(markdown-cycle markdown-shifttab markdown-enter-key
                    haadi/markdown-indent-list-item-or-cycle
                    haadi/markdown-outdent-list-item-or-cycle
                    haadi/markdown-insert-demote-heading-or-tab
                    haadi/markdown-insert-promote-heading-or-shifttab)))
    (haadi/markdown-table-reveal)))

(defun haadi/markdown-tables-setup ()
  "Enable display and editing support for Markdown pipe tables."
  (setq-local markdown-table-align-p t)
  (when (display-graphic-p) (valign-mode 1))
  (markdown-table-wrap-pretty-mode 1)
  (add-hook 'pre-command-hook #'haadi/markdown-table-before-command nil t)
  (add-hook 'evil-insert-state-entry-hook #'haadi/markdown-table-reveal nil t)
  (add-hook 'evil-insert-state-exit-hook #'haadi/markdown-table-render nil t))

(defun haadi/markdown-table-cell-bounds ()
  "Return the unpadded cell bounds at point, respecting escaped pipes."
  (unless (and (markdown-table-at-point-p)
               (not (markdown-table-hline-at-point-p)))
    (user-error "Place point in a table data or header cell"))
  (let ((pos (point)) pipes left-pipes beg end)
    (save-excursion
      (beginning-of-line)
      (while (search-forward "|" (line-end-position) t)
        (let ((pipe (1- (point))))
          (unless (or (eq (char-before pipe) ?\\)
                      (markdown--thing-at-wiki-link pipe))
            (push pipe pipes))))
      (setq pipes (nreverse pipes))
      (unless pipes (user-error "Table needs pipe delimiters"))
      (setq left-pipes
            (if (string-blank-p
                 (buffer-substring-no-properties
                  (1+ (car (last pipes))) (line-end-position)))
                (butlast pipes)
              pipes))
      ;; At a boundary, choose the cell to its right; at the last
      ;; closing pipe, choose the final cell instead.
      (setq beg (or (car (last (seq-filter (lambda (p) (<= p pos))
                                         left-pipes)))
                    (car pipes))
            end (or (seq-find (lambda (p) (> p beg)) pipes)
                    (line-end-position)))
      (goto-char (1+ beg))
      (skip-chars-forward " \t" end)
      (setq beg (point))
      (goto-char end)
      (skip-chars-backward " \t" beg)
      (cons beg (point)))))

(defun haadi/markdown-table-cell-validate ()
  "Reject edits that would split the cell into new rows or columns."
  (save-excursion
    (goto-char (point-min))
    (when (re-search-forward "[\n\r]" nil t)
      (user-error "Use soft wrapping or <br>; a table cell must be one line"))
    (goto-char (point-min))
    (when (re-search-forward "\\(?:\\`\\|[^\\\\]\\)|" nil t)
      (user-error "Escape literal pipes as \\| inside a table cell"))))

(defun haadi/markdown-table-cell-finish (fn beg end)
  "Realign a committed table cell, or let FN finish a code-block edit."
  (save-excursion
    (goto-char beg)
    (if (markdown-table-at-point-p)
        (progn
          (markdown-table-align)
          (haadi/markdown-table-render))
      (funcall fn beg end))))

(defun haadi/markdown-table-edit-cell ()
  "Edit the current cell in a separate soft-wrapped buffer."
  (interactive)
  (require 'edit-indirect)
  (haadi/markdown-table-reveal)
  (let* ((bounds (haadi/markdown-table-cell-bounds))
         (edit-indirect-guess-mode-function
          (lambda (_parent _beg _end) (text-mode)))
         (editor (edit-indirect-region (car bounds) (cdr bounds) t)))
    (with-current-buffer editor
      (visual-line-mode 1)
      (setq-local header-line-format
                  "Table cell: C-c C-c commit · C-c C-k cancel · use <br> for line breaks")
      (add-hook 'edit-indirect-before-commit-hook
                #'haadi/markdown-table-cell-validate nil t))
    editor))
