;;; formatting.el --- Pick the right formatter -*- lexical-binding: t; -*-

(defun haadi/format-buffer ()
  "Format the buffer with Ruff in Python, and with the language server elsewhere."
  (interactive)
  (if (derived-mode-p 'python-base-mode)
      (haadi/ruff-format-buffer)
    (call-interactively #'eglot-format)))
