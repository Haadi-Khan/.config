;;; latex-previews.el --- Scale down LaTeX previews rendered at high resolution -*- lexical-binding: t; -*-

(defun haadi/image-scale-advice (image)
  "Show IMAGE at half size."
  (let* ((factor (image-property image :scale))
         (new-factor (if factor
                         (/ factor 2.0)
                       0.5)))
    (image--set-property image :scale new-factor)
    image))

(defun haadi/overlay-scale-advice (beg end image &optional imagetype)
  "Show the LaTeX preview IMAGE of IMAGETYPE from BEG to END at half size."
  (mapc (lambda (ov) (if (equal (overlay-get ov 'org-overlay-type) 'org-latex-overlay)
                                (overlay-put ov
                                             'display
                                             (list 'image :type (or (intern imagetype) 'png) :file image :ascent 'center :scale 0.5))))
        (overlays-at beg)))
