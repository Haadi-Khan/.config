;;; agenda.el --- Agenda views -*- lexical-binding: t; -*-

(defun haadi/org-agenda-daily ()
  "Open the org agenda and switch to the daily view."
  (interactive)
  (org-agenda nil "a")
  (org-agenda-day-view))

(defun haadi/org-refresh-agenda-files (&rest _)
  "Set `org-agenda-files' to top-level Org files and any with open items.
Opening every file under `org-directory' would be slow, so let rg pick them."
  (let ((directory (expand-file-name org-directory)))
    (setq org-agenda-files
          (delete-dups
           (append
            (directory-files directory t "\\`[^.].*\\.org\\'")
            (process-lines-ignore-status
             "rg" "--files-with-matches" "--no-ignore" "--glob" "*.org"
             (concat "^\\*+ (TODO|PROJ|LOOP|STRT|WAIT|HOLD|IDEA|\\[[ ?-]\\]) "
                     "|(SCHEDULED|DEADLINE):|<\\d{4}-\\d\\d-\\d\\d")
             directory))))))
