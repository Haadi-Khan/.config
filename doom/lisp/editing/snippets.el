;;; snippets.el --- Automatic snippet expansion -*- lexical-binding: t; -*-

(defvar yas-buffer-local-condition)

(defun haadi/yas-try-expanding-auto-snippets ()
  "Expand the snippet before point if it is marked `auto'."
  (when yas-minor-mode
    (let ((yas-buffer-local-condition ''(require-snippet-condition . auto)))
      (yas-expand))))
