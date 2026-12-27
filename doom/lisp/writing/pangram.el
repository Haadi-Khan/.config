;;; pangram.el -*- lexical-binding: t; -*-
(defvar haadi/pangram-env-file "~/org/.env"
  "Dotenv file that defines PANGRAM_API_KEY.")
(defvar haadi/pangram-url "https://text.external-api.pangram.com/task")
(defvar haadi/pangram-model "default"
  "Pangram model selector, e.g. \"default\" or \"pangram-4\".")
(defvar haadi/pangram-max-polls 60
  "How many times to poll for a result, one second apart, before giving up.")

(defface haadi/pangram-ai '((t :background "#5a2d34" :extend nil))
  "Text Pangram thinks is AI-generated.")
(defface haadi/pangram-assisted '((t :background "#544a2b" :extend nil))
  "Text Pangram thinks is AI-assisted.")
(defface haadi/pangram-human '((t :background "#2f4a35" :extend nil))
  "Text Pangram thinks is human-written.")

(defun haadi/pangram--key ()
  "Read PANGRAM_API_KEY from `haadi/pangram-env-file'."
  (with-temp-buffer
    (insert-file-contents haadi/pangram-env-file)
    (if (re-search-forward
         "^[ \t]*\\(?:export[ \t]+\\)?PANGRAM_API_KEY[ \t]*=[ \t]*[\"']?\\([^\"' \t\r\n#]+\\)" nil t)
        (match-string 1)
      (user-error "No PANGRAM_API_KEY in %s" haadi/pangram-env-file))))

(defun haadi/pangram--request (url body callback)
  "Request URL and call CALLBACK with the HTTP status and parsed JSON.
POST the JSON string BODY if non-nil, otherwise GET. Status 0 means no response."
  ;; The curl config goes over stdin so the key and text never show up in `ps'.
  (let* ((default-directory (expand-file-name "~/"))
         (quoted (lambda (s) (concat "\"" (replace-regexp-in-string "[\\\"]" "\\\\\\&" s) "\"")))
         (config (concat "url = " (funcall quoted url) "\n"
                         "header = " (funcall quoted (concat "x-api-key: " (haadi/pangram--key))) "\n"
                         (when body
                           (concat "header = \"Content-Type: application/json\"\n"
                                   "data-raw = " (funcall quoted (decode-coding-string body 'utf-8)) "\n"))))
         (proc (make-process
                :name "pangram"
                :buffer (generate-new-buffer " *pangram*")
                :command '("curl" "-q" "--silent" "--max-time" "30" "--write-out" "\n%{http_code}" "--config" "-")
                :coding 'utf-8-unix
                :connection-type 'pipe
                :noquery t
                :sentinel
                (lambda (proc _event)
                  (unless (process-live-p proc)
                    (let (code json)
                      (with-current-buffer (process-buffer proc)
                        (goto-char (point-max))
                        (forward-line 0)
                        (setq code (string-to-number (buffer-substring (point) (point-max)))
                              json (ignore-errors
                                     (json-parse-string (buffer-substring (point-min) (point))
                                                        :object-type 'alist :array-type 'list
                                                        :null-object nil :false-object nil))))
                      (kill-buffer (process-buffer proc))
                      (funcall callback code json)))))))
    (process-send-string proc config)
    (process-send-eof proc)))

(defun haadi/pangram--fail (code json)
  "Report a failed request from its HTTP CODE and JSON."
  (message "Pangram: %s"
           (pcase code
             (0 "could not reach the server")
             (401 "API key rejected (401)")
             (402 "out of credits (402)")
             (429 "rate limited, try again shortly (429)")
             (_ (format "request failed (%s) %s" code (or (alist-get 'headline json) ""))))))

(defun haadi/pangram--poll (task-id beg end tries)
  "Poll TASK-ID, then highlight between markers BEG and END. Give up after TRIES."
  (haadi/pangram--request
   (concat haadi/pangram-url "/" task-id) nil
   (lambda (code json)
     (let ((stage (alist-get 'stage json)))
       (cond
        ((not (buffer-live-p (marker-buffer beg))))
        ((equal stage "STAGE_SUCCESS") (haadi/pangram--show json beg end))
        ((equal stage "STAGE_FAILED") (haadi/pangram--fail code json))
        ;; Still running, or a hiccup worth retrying.
        ((or (memq code '(0 200 202 429)) (>= code 500))
         (if (> tries 1)
             (run-at-time 1 nil #'haadi/pangram--poll task-id beg end (1- tries))
           (message "Pangram: timed out waiting for a result")))
        (t (haadi/pangram--fail code json)))))))

(defun haadi/pangram--locate (text limit)
  "Find TEXT after point and before LIMIT, returning (BEG . END) and moving past it.
Matches word by word, because Pangram normalizes the text it returns."
  (let ((case-fold-search t) beg end)
    (dolist (word (split-string text "[^[:alnum:]]+" t))
      (when (search-forward word (min limit (+ (point) (length word) 200)) t)
        (setq beg (or beg (match-beginning 0))
              end (match-end 0))))
    (when beg
      ;; Take in closing punctuation.
      (skip-chars-forward "^ \t\n[:alnum:]" limit)
      (cons beg (max end (point))))))

(defun haadi/pangram--edited (overlay after &rest _)
  "Delete OVERLAY once its text has changed (AFTER is non-nil)."
  (when after (delete-overlay overlay)))

(defun haadi/pangram--show (json beg end)
  "Highlight the windows in JSON between markers BEG and END, and report the verdict."
  (with-current-buffer (marker-buffer beg)
    (haadi/pangram-clear beg end)
    (save-excursion
      (save-restriction
        (widen)
        (goto-char beg)
        (dolist (window (alist-get 'windows json))
          (let-alist window
            (when-let* ((range (haadi/pangram--locate .text (marker-position end)))
                        (ov (make-overlay (car range) (cdr range))))
              (overlay-put ov 'haadi/pangram t)
              (overlay-put ov 'evaporate t)
              (overlay-put ov 'modification-hooks '(haadi/pangram--edited))
              (overlay-put ov 'face
                           (cond ((string-match-p "assisted" (downcase .label)) 'haadi/pangram-assisted)
                                 ((string-match-p "human" (downcase .label)) 'haadi/pangram-human)
                                 (t 'haadi/pangram-ai)))
              (overlay-put ov 'help-echo
                           (format "%s (AI score %.2f, %s confidence)"
                                   .label (or .ai_assistance_score 0) (or .confidence "unknown"))))))))
    (let-alist json
      (message "Pangram: %s | %.0f%% AI, %.0f%% assisted, %.0f%% human"
               (or .headline .prediction_short "Done")
               (* 100 (or .fraction_ai 0))
               (* 100 (or .fraction_ai_assisted 0))
               (* 100 (or .fraction_human 0))))))

(defun haadi/pangram-check (beg end)
  "Send the region from BEG to END, or the paragraph at point, to Pangram."
  (interactive
   (if (use-region-p)
       (list (region-beginning) (region-end))
     (let ((bounds (bounds-of-thing-at-point 'paragraph)))
       (unless bounds (user-error "No region or paragraph here"))
       (list (car bounds) (cdr bounds)))))
  (let ((text (string-trim (buffer-substring-no-properties beg end)))
        (beg (copy-marker beg))
        (end (copy-marker end t)))
    (when (string-empty-p text) (user-error "Nothing to check"))
    (deactivate-mark)
    (message "Pangram: checking %d words..." (count-words beg end))
    (haadi/pangram--request
     haadi/pangram-url
     (json-serialize `((text . ,text) (model . ,haadi/pangram-model)))
     (lambda (code json)
       (if-let* ((id (alist-get 'task_id json)))
           (haadi/pangram--poll id beg end haadi/pangram-max-polls)
         (haadi/pangram--fail code json))))))

(defun haadi/pangram-clear (&optional beg end)
  "Remove Pangram highlights between BEG and END, or in the whole buffer."
  (interactive)
  (save-restriction
    (widen)
    (remove-overlays (or beg (point-min)) (or end (point-max)) 'haadi/pangram t)))
