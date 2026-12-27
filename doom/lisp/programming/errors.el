;;; errors.el --- Keep Flycheck popups out of the way -*- lexical-binding: t; -*-

;; Yes this is very hacky. Yes I wasted 30 minutes of my time fighting with this
;; setting so I asked Chat to make it so the variable can never change. Fight me
(defun haadi/disable-flycheck-popup-tip-mode (&rest _)
  "Prevent `flycheck-popup-tip-mode' from being enabled."
  (when flycheck-popup-tip-mode
    (flycheck-popup-tip-mode -1)))
