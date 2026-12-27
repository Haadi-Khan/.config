;;; agenda.el --- Agenda views -*- lexical-binding: t; -*-

(defun haadi/org-agenda-daily ()
  "Open the org agenda and switch to the daily view."
  (interactive)
  (org-agenda nil "a")
  (org-agenda-day-view))
