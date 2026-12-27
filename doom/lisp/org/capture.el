;;; capture.el --- Capture targets, menu labels and popup frame -*- lexical-binding: t; -*-

(defun haadi/org-daily-file ()
  "Path to today's encrypted daily note (~/org/notes/YYYY/MM-DD.org.gpg), creating it if needed."
  ;; Bind a directory that exists: gpg runs as a subprocess and inherits
  ;; default-directory, which can point at a deleted folder (stale buffers).
  (let* ((default-directory (expand-file-name org-directory))
         (file (expand-file-name (format-time-string "notes/%Y/%m-%d.org.gpg") org-directory)))
    (unless (file-exists-p file)
      (make-directory (file-name-directory file) t)
      (with-temp-file file
        (insert (format-time-string "#+title: %A, %B %-d %Y\n\n"))))
    file))

(defun haadi/capture-label (icon face label)
  "Template menu label with a nerd ICON in FACE."
  (concat (nerd-icons-mdicon icon :face face) "  " label))

(defvar +org-capture-frame-parameters)

(defun haadi/capture-frame-parameters (width height)
  "Return Doom's capture frame parameters, sized WIDTH by HEIGHT."
  ;; Doom always targets the Wayland display, which an X build (running under
  ;; XWayland) can't open.
  (append `((width . ,width) (height . ,height)
            ,@(unless (featurep 'pgtk) `((display . ,(or (getenv "DISPLAY") ":0")))))
          +org-capture-frame-parameters))
