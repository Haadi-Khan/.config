;;; compilation.el --- Compilation window behavior -*- lexical-binding: t; -*-

(defun haadi/dedicate-window ()
  "Dedicate the selected window to its buffer, which also stops it resizing."
  (set-window-dedicated-p (selected-window) 1))
