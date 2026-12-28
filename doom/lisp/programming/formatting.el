;;; formatting.el --- Pick the right formatter -*- lexical-binding: t; -*-

(defun haadi/format-buffer ()
  "Format the region or buffer with whatever suits the current mode.
Use Ruff in Python, since Ty can't format, then the language server if it
can format, then a standalone formatter."
  (interactive)
  (cond ((derived-mode-p 'python-base-mode)
         (haadi/ruff-format-buffer))
        ((and (fboundp 'eglot-managed-p)
              (eglot-managed-p)
              (eglot-server-capable :documentFormattingProvider))
         (call-interactively #'eglot-format))
        (t (call-interactively #'+format/region-or-buffer))))
