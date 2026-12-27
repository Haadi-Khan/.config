;;; heading-icons.el --- Icons shared by Org, Markdown and Typst headings -*- lexical-binding: t; -*-

(defface haadi/heading-icon
  '((t (:family "DejaVu Sans Mono")))
  "Face used to keep heading icons out of the emoji font.")

(defconst haadi/heading-icons
  (mapcar (lambda (icon)
            (propertize icon 'face 'haadi/heading-icon))
          '("◉" "○" "◈" "◇" "✳︎"))
  "Icons shared by Org, Markdown and Typst heading levels.")
