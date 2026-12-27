;;; editing.el --- List indentation and emphasis -*- lexical-binding: t; -*-

(defun haadi/org-indent-list-item-or-cycle ()
  "Indent the list item at point, or run the usual Org TAB action."
  (interactive)
  (if-let ((item (org-in-item-p)))
      (save-excursion
        (goto-char item)
        (org-indent-item-tree))
    (org-cycle)))

(defun haadi/org-outdent-list-item-or-cycle ()
  "Outdent the list item at point, or run the usual Org Shift-TAB action."
  (interactive)
  (if-let ((item (org-in-item-p)))
      (save-excursion
        (goto-char item)
        (org-outdent-item-tree))
    (org-shifttab)))

(defun haadi/org-emphasize-word (char)
  "Wrap the word at point in the Org marker CHAR."
  (er/mark-word)
  (org-emphasize char))
