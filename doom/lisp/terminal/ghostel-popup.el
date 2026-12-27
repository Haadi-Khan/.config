;;; ghostel-popup.el --- Ghostel popups that behave like Doom's vterm -*- lexical-binding: t; -*-

(defvar ghostel-buffer-name)
(defvar ghostel-buffer-name-function)

(defun haadi/ghostel--buffer-name (popup-p directory)
  "Return a stable Ghostel buffer name for DIRECTORY.
When POPUP-P is non-nil, scope the buffer to the current workspace."
  (if popup-p
      (format "*doom:ghostel-popup:%s*"
              (if (bound-and-true-p persp-mode)
                  (safe-persp-name (get-current-persp))
                "main"))
    (format "*ghostel:%s*"
            (abbreviate-file-name (directory-file-name directory)))))

(defun haadi/ghostel--open (buffer-name directory)
  "Open BUFFER-NAME as a Ghostel terminal in DIRECTORY."
  (let ((default-directory (file-name-as-directory directory))
        (ghostel-buffer-name buffer-name)
        ;; Keep our vterm-like stable names instead of following OSC titles.
        (ghostel-buffer-name-function nil))
    (let ((buffer (ghostel)))
      (with-current-buffer buffer
        (setq-local ghostel-buffer-name-function nil))
      buffer)))

(defun haadi/ghostel-toggle (arg)
  "Toggle a workspace-local Ghostel popup at the project root.
With prefix ARG, kill and recreate the popup first."
  (interactive "P")
  (require 'ghostel)
  (let* ((directory (or (doom-project-root) default-directory))
         (buffer-name (haadi/ghostel--buffer-name t directory))
         (buffer (get-buffer buffer-name))
         (window (and buffer (get-buffer-window buffer))))
    (when (and arg buffer)
      (let ((confirm-kill-processes nil))
        (kill-buffer buffer))
      (setq buffer nil
            window nil))
    (cond ((window-live-p window)
           (delete-window window))
          (t
           (unless (buffer-live-p buffer)
             (setq buffer (haadi/ghostel--open buffer-name directory)))
           (pop-to-buffer buffer)))
    buffer))

(defun haadi/ghostel-here (arg)
  "Open Ghostel in this window at the project root.
With prefix ARG, use the current directory instead."
  (interactive "P")
  (require 'ghostel)
  (let* ((directory (if arg
                        default-directory
                      (or (doom-project-root) default-directory)))
         (buffer-name (haadi/ghostel--buffer-name nil directory)))
    (haadi/ghostel--open buffer-name directory)))
