;;; python-tools.el --- Find Ty, and format with Ruff -*- lexical-binding: t; -*-

(defun haadi/python-ty-command (_interactive project)
  "Start Ty from PROJECT's virtual environment, falling back to global Ty."
  (let* ((root (and project (project-root project)))
         (project-ty (and root (expand-file-name ".venv/bin/ty" root)))
         (ty (cond ((and project-ty (file-executable-p project-ty)) project-ty)
                   ((executable-find "ty"))
                   (t (user-error "Ty is not installed; run: uv tool install ty")))))
    (list ty "server")))

(defun haadi/ruff-command ()
  "Return the command for Ruff, as a list.
Prefer the project's own, then a global one, then whatever uvx fetches."
  (let* ((root (locate-dominating-file default-directory ".venv/bin/ruff"))
         (project-ruff (and root (expand-file-name ".venv/bin/ruff" root))))
    (cond ((and project-ruff (file-executable-p project-ruff)) (list project-ruff))
          ((executable-find "ruff") (list "ruff"))
          ((executable-find "uvx") (list "uvx" "ruff"))
          (t (user-error "Ruff is not installed; run: uv tool install ruff")))))

(defun haadi/ruff-format-buffer ()
  "Format the current buffer with Ruff, leaving it alone if Ruff fails."
  (interactive)
  (let* ((command (haadi/ruff-command))
         (name (or buffer-file-name "buffer.py"))
         (output (generate-new-buffer " *ruff*"))
         (errors (make-temp-file "ruff")))
    (unwind-protect
        (if (zerop (save-restriction
                     (widen)
                     (apply #'call-process-region nil nil (car command) nil
                            (list output errors) nil
                            (append (cdr command)
                                    (list "format" "--stdin-filename" name "-")))))
            (save-restriction
              (widen)
              (replace-buffer-contents output)
              (message "Formatted with Ruff"))
          (message "Ruff: %s" (with-temp-buffer
                                (insert-file-contents errors)
                                (string-trim (buffer-string)))))
      (kill-buffer output)
      (delete-file errors))))
