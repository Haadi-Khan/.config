;;; remote-files.el --- Keep remote buffers responsive -*- lexical-binding: t; -*-

(defun haadi/tame-remote-buffer-h ()
  "Disable timer-driven features that call TRAMP from remote buffers."
  (when (file-remote-p default-directory)
    (setq-local corfu-auto nil)
    (when (bound-and-true-p diff-hl-mode) (diff-hl-mode -1))))
