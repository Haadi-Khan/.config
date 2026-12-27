;;; grammarly.el -*- lexical-binding: t; -*-
;; Grammarly suggestions in Emacs, through Grammarly's MCP server (beta).
;;
;; Loaded from config.org, which also describes the keys.
;; To sign in again: M-x haadi/grammarly-login.
(require 'cl-lib)
(require 'subr-x)
(require 'url-util)
(require 'xdg)

(defvar haadi/grammarly-url "https://api.grammarly.com/mcp/grammarly")
(defvar haadi/grammarly-auth-url "https://auth.grammarly.com/v4/api/oauth2/")
(defvar haadi/grammarly-token-file
  (expand-file-name "grammarly-el/token.json" (xdg-state-home))
  "Where the Grammarly sign-in is kept. Outside the dotfiles on purpose.")
(defvar haadi/grammarly-clarity t
  "Whether to ask for clarity suggestions as well as mistakes.")
(defvar haadi/grammarly-max-units 38000
  "Most UTF-16 units to send per call. Grammarly's limit is 40,000.")

(defvar haadi/grammarly-words-file "~/.config/doom/grammarly-words.txt"
  "Words Grammarly must leave alone, one per line. Lines starting with # are notes.
Lowercase words match in any case. Others match exactly.")

(defface haadi/grammarly-mistake '((t :underline (:style wave :color "#e06c75")))
  "Grammar, spelling and punctuation suggestions.")
(defface haadi/grammarly-clarity '((t :underline (:style wave :color "#61afef")))
  "Clarity suggestions.")
(defface haadi/grammarly-removed '((t :foreground "#ff6c6b" :strike-through t))
  "Text a change would remove.")
(defface haadi/grammarly-added '((t :foreground "#98be65" :background "#2f4a35"))
  "Text a change would add.")

;;;; HTTP

(defun haadi/grammarly--request (url headers body callback)
  "POST BODY to URL with HEADERS, then call CALLBACK with status, text and session.
Status 0 means no response."
  ;; The curl config goes over stdin so tokens and text never show up in `ps'.
  (let* ((default-directory (expand-file-name "~/"))
         (quoted (lambda (s) (concat "\"" (replace-regexp-in-string "[\\\"]" "\\\\\\&" s) "\"")))
         (config (concat "url = " (funcall quoted url) "\n"
                         (mapconcat (lambda (h) (concat "header = " (funcall quoted h) "\n")) headers "")
                         "data-raw = " (funcall quoted body) "\n"))
         (proc (make-process
                :name "grammarly"
                :buffer (generate-new-buffer " *grammarly*")
                :command '("curl" "-q" "--silent" "--max-time" "90" "--write-out"
                           "\n%{http_code} %header{mcp-session-id}" "--config" "-")
                :coding 'utf-8-unix
                :connection-type 'pipe
                :noquery t
                :sentinel
                (lambda (proc _event)
                  (unless (process-live-p proc)
                    (let (status text)
                      (with-current-buffer (process-buffer proc)
                        (goto-char (point-max))
                        (forward-line 0)
                        (setq status (split-string (buffer-substring (point) (point-max)))
                              text (buffer-substring (point-min) (point))))
                      (kill-buffer (process-buffer proc))
                      (funcall callback (string-to-number (or (car status) "0"))
                               text (cadr status))))))))
    (process-send-string proc config)
    (process-send-eof proc)))

(defun haadi/grammarly--json (text)
  "Parse TEXT as JSON, or return nil."
  (ignore-errors
    (json-parse-string text :object-type 'alist :array-type 'list
                       :null-object nil :false-object nil)))

(defun haadi/grammarly--encode (object)
  "Serialize OBJECT to a JSON string."
  (decode-coding-string (json-serialize object) 'utf-8))

;;;; Sign-in

(defvar haadi/grammarly--auth nil "Saved sign-in, as an alist.")
(defvar haadi/grammarly--session nil "Current MCP session id, or t if the server gave none.")
(defvar haadi/grammarly--login-server nil)

(defun haadi/grammarly--auth ()
  "Return the saved sign-in, reading it from disk if needed."
  (or haadi/grammarly--auth
      (when (file-readable-p haadi/grammarly-token-file)
        (setq haadi/grammarly--auth
              (haadi/grammarly--json
               (with-temp-buffer
                 (insert-file-contents haadi/grammarly-token-file)
                 (buffer-string)))))))

(defun haadi/grammarly--save-auth (client json)
  "Save the token response JSON issued to CLIENT."
  (let-alist json
    (setq haadi/grammarly--session nil
          haadi/grammarly--auth
          `((client_id . ,(alist-get 'client_id client))
            (client_secret . ,(or (alist-get 'client_secret client) ""))
            (access_token . ,.access_token)
            (refresh_token . ,(or .refresh_token (alist-get 'refresh_token client) ""))
            (expires . ,(floor (+ (float-time) (or .expires_in 3600)))))))
  (with-file-modes #o700
    (make-directory (file-name-directory haadi/grammarly-token-file) t))
  (with-file-modes #o600
    (let ((coding-system-for-write 'utf-8))
      (write-region (haadi/grammarly--encode haadi/grammarly--auth) nil
                    haadi/grammarly-token-file nil 'silent))))

(defun haadi/grammarly--token-request (client params callback)
  "Send PARAMS to the token endpoint as CLIENT.
Call CALLBACK with non-nil on success, after saving the result."
  (let ((secret (or (alist-get 'client_secret client) "")))
    (haadi/grammarly--request
     (concat haadi/grammarly-auth-url "token")
     '("Content-Type: application/x-www-form-urlencoded")
     (url-build-query-string
      `(,@params
        ("client_id" ,(alist-get 'client_id client))
        ,@(unless (string-empty-p secret) `(("client_secret" ,secret)))
        ("resource" ,haadi/grammarly-url)))
     (lambda (code text _)
       (let ((json (haadi/grammarly--json text)))
         (if (alist-get 'access_token json)
             (progn (haadi/grammarly--save-auth client json) (funcall callback t))
           (message "Grammarly: sign-in failed (%s) %s" code
                    (or (alist-get 'error_description json) (alist-get 'error json) ""))
           (funcall callback nil)))))))

(defun haadi/grammarly--random ()
  "Return 32 random bytes, base64url encoded."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (let ((coding-system-for-read 'binary)
          (default-directory "/"))
      (call-process "head" nil t nil "-c" "32" "/dev/urandom"))
    (unless (= (buffer-size) 32) (error "Could not read random bytes"))
    (base64url-encode-string (buffer-string) t)))

(defun haadi/grammarly-login ()
  "Sign in to Grammarly in the browser."
  (interactive)
  (when (process-live-p haadi/grammarly--login-server)
    (delete-process haadi/grammarly--login-server))
  (let* ((state (haadi/grammarly--random))
         (verifier (haadi/grammarly--random))
         client redirect
         (server
          (make-network-process
           :name "grammarly-login" :server t :host "127.0.0.1" :service t
           :family 'ipv4 :noquery t :coding 'utf-8
           :filter
           (lambda (conn chunk)
             (let ((request (concat (process-get conn 'request) chunk)))
               (process-put conn 'request request)
               (when (string-match "\r?\n\r?\n" request)
                 (let* ((query (and (string-match "\\`GET /callback\\?\\([^ ]*\\) " request)
                                    (url-parse-query-string (match-string 1 request))))
                        (ok (and query (equal (cadr (assoc "state" query)) state)))
                        (code (and ok (cadr (assoc "code" query))))
                        (reason (and ok (format "%s: %s" (cadr (assoc "error" query))
                                                (cadr (assoc "error_description" query))))))
                   (process-send-string
                    conn (format "HTTP/1.1 %s\r\nContent-Type: text/plain\r\nConnection: close\r\n\r\n%s"
                                 (if ok "200 OK" "400 Bad Request")
                                 (cond (code "Done. You can go back to Emacs.")
                                       (ok (concat "Grammarly did not approve the sign-in.\n" reason))
                                       (t "Unexpected request."))))
                   (delete-process conn)
                   (when ok
                     (delete-process haadi/grammarly--login-server)
                     (if (not code)
                         (message "Grammarly: sign-in was not approved (%s)" reason)
                       (haadi/grammarly--token-request
                        client `(("grant_type" "authorization_code") ("code" ,code)
                                 ("redirect_uri" ,redirect) ("code_verifier" ,verifier))
                        (lambda (ok) (when ok (message "Grammarly: signed in")))))))))))))
    (setq haadi/grammarly--login-server server
          redirect (format "http://127.0.0.1:%d/callback" (process-contact server :service)))
    (run-at-time 600 nil (lambda () (when (process-live-p server) (delete-process server))))
    (haadi/grammarly--request
     (concat haadi/grammarly-auth-url "register")
     '("Content-Type: application/json")
     (haadi/grammarly--encode
      `((client_name . "Emacs") (redirect_uris . [,redirect])
        (grant_types . ["authorization_code" "refresh_token"]) (response_types . ["code"])
        (scope . "grammarly:mcp:all") (token_endpoint_auth_method . "client_secret_post")))
     (lambda (status text _)
       (setq client (haadi/grammarly--json text))
       (if (not (alist-get 'client_id client))
           (progn (delete-process server)
                  (message "Grammarly: could not register (%s) %s" status text))
         (message "Grammarly: approve the sign-in in your browser")
         (browse-url
          (concat haadi/grammarly-auth-url "authorize?"
                  (url-build-query-string
                   `(("response_type" "code") ("client_id" ,(alist-get 'client_id client))
                     ("redirect_uri" ,redirect) ("scope" "grammarly:mcp:all") ("state" ,state)
                     ("code_challenge" ,(base64url-encode-string
                                         (secure-hash 'sha256 verifier nil nil t) t))
                     ("code_challenge_method" "S256")
                     ("resource" ,haadi/grammarly-url))))))))))

(defvar haadi/grammarly--refreshing nil "Callbacks waiting for a token renewal.")

(defun haadi/grammarly--refresh (callback)
  "Renew the access token, then call CALLBACK with non-nil on success.
Each refresh token works once, so callers share a renewal already under way."
  (push callback haadi/grammarly--refreshing)
  (unless (cdr haadi/grammarly--refreshing)
    (let ((auth (haadi/grammarly--auth)))
      (haadi/grammarly--token-request
       auth `(("grant_type" "refresh_token") ("refresh_token" ,(alist-get 'refresh_token auth)))
       (lambda (ok)
         (let ((waiting (nreverse haadi/grammarly--refreshing)))
           (setq haadi/grammarly--refreshing nil)
           (dolist (fn waiting) (funcall fn ok))))))))

;;;; MCP

(defun haadi/grammarly--rpc-result (text)
  "Return the JSON-RPC response in TEXT, either plain JSON or an event stream."
  (or (haadi/grammarly--json text)
      (cl-loop for event in (split-string text "\r?\n\r?\n" t)
               for json = (haadi/grammarly--json
                           (mapconcat (lambda (line)
                                        (if (string-prefix-p "data:" line) (substring line 5) ""))
                                      (split-string event "\r?\n") ""))
               when (or (assq 'result json) (assq 'error json)) return json)))

(defun haadi/grammarly--post (message callback)
  "Send MESSAGE to the MCP server and call CALLBACK with status, text and session."
  (haadi/grammarly--request
   haadi/grammarly-url
   `("Content-Type: application/json"
     "Accept: application/json, text/event-stream"
     "MCP-Protocol-Version: 2025-06-18"
     ,(concat "Authorization: Bearer " (alist-get 'access_token (haadi/grammarly--auth)))
     ,@(when (stringp haadi/grammarly--session)
         (list (concat "Mcp-Session-Id: " haadi/grammarly--session))))
   (haadi/grammarly--encode message) callback))

(defun haadi/grammarly--call (tool args callback &optional failed retried)
  "Call TOOL with ARGS, then CALLBACK with its result alist.
Call FAILED with no arguments if it does not work. RETRIED is internal."
  (let* ((auth (haadi/grammarly--auth))
         (fail (lambda (format &rest args)
                 (message "Grammarly: %s" (apply #'format format args))
                 (when failed (funcall failed))))
         (again (lambda (ok)
                  (if ok (haadi/grammarly--call tool args callback failed t)
                    (funcall fail "sign in again with M-x haadi/grammarly-login"))))
         (handle
          (lambda (next)
            (lambda (code text session)
              (cond
               ((and (= code 401) (not retried)) (haadi/grammarly--refresh again))
               ;; The server forgot our session.
               ((and (= code 404) (not retried))
                (setq haadi/grammarly--session nil)
                (funcall again t))
               ((= code 0) (funcall fail "could not reach the server"))
               ((= code 429) (funcall fail "usage limit reached (429)"))
               ((not (<= 200 code 299))
                (funcall fail "request failed (%s) %s" code (string-trim text)))
               (t (funcall next text session)))))))
    (cond
     ((not auth) (funcall fail "sign in first with M-x haadi/grammarly-login"))
     ((and (not retried) (< (alist-get 'expires auth) (+ 60 (float-time))))
      (haadi/grammarly--refresh again))
     ((not haadi/grammarly--session)
      (haadi/grammarly--post
       '((jsonrpc . "2.0") (id . 1) (method . "initialize")
         (params . ((protocolVersion . "2025-06-18") (capabilities . #s(hash-table))
                    (clientInfo . ((name . "emacs") (version . "1.0"))))))
       (funcall handle
                (lambda (_text session)
                  (setq haadi/grammarly--session (or session t))
                  (haadi/grammarly--post
                   '((jsonrpc . "2.0") (method . "notifications/initialized"))
                   (lambda (&rest _)
                     (haadi/grammarly--call tool args callback failed retried)))))))
     (t
      (haadi/grammarly--post
       `((jsonrpc . "2.0") (id . 2) (method . "tools/call")
         (params . ((name . ,tool) (arguments . ,(or args #s(hash-table))))))
       (funcall handle
                (lambda (text _session)
                  (let* ((json (haadi/grammarly--rpc-result text))
                         (result (alist-get 'result json))
                         (content (alist-get 'text (car (alist-get 'content result))))
                         (data (or (alist-get 'structuredContent result)
                                   (haadi/grammarly--json (or content "")))))
                    (if (or (alist-get 'isError result) (not data))
                        (funcall fail "%s" (or (alist-get 'message (alist-get 'error json))
                                               content "unexpected response"))
                      (funcall callback data))))))))))

;;;; Picking out the prose

(defconst haadi/grammarly--common-rules
  '((protect "\\(?:https?\\|file\\)://[^] \t\n)>]+")))

(defconst haadi/grammarly--org-rules
  '((drop "^[ \t]*#\\+begin_\\(src\\|example\\|export\\|comment\\)\\_>\\(?:.\\|\n\\)*?\n[ \t]*#\\+end_\\1.*$")
    (drop "^[ \t]*:[[:alnum:]_-]+:[ \t]*\n\\(?:.*\n\\)*?[ \t]*:END:[ \t]*$")
    (drop "^[ \t]*#\\(?:\\+.*\\| .*\\)?$")
    (drop "^[ \t]*\\(?:|\\|: \\).*$")
    (drop "^[ \t]*\\(?:CLOSED\\|DEADLINE\\|SCHEDULED\\|CLOCK\\):.*$")
    (break "^\\*+ +\\(?:\\(?:TODO\\|DONE\\|NEXT\\|WAIT\\|HOLD\\|PROJ\\|LOOP\\|STRT\\|IDEA\\|KILL\\)\\_> *\\)?\\(?:\\[#.\\] *\\)?")
    (drop "^\\*+ .*?\\([ \t]+:[[:alnum:]_@#%:]+:[ \t]*\\)$" 1)
    (break "^[ \t]*\\(?:[-+]\\|[0-9]+[.)]\\) +\\(?:\\[[ X-]\\] +\\)?")
    (drop "\\[\\[[^]\n]+\\]\\[" 0)
    (protect "\\[\\[[^]\n]+\\]\\]")
    (drop "\\[\\[\\|\\]\\]")
    (drop "\\[fn:[^]\n]*\\]")
    (protect "[<[][0-9]\\{4\\}-[0-9][0-9]-[0-9][0-9][^]>\n]*[]>]")
    (protect "\\\\(.*?\\\\)\\|\\\\\\[\\(?:.\\|\n\\)*?\\\\\\]")
    (markup "\\(?:^\\|[] \t('\"{*/_+-]\\)\\([=~]\\)\\([^ \t\n]\\|[^ \t\n].*?[^ \t\n]\\)\\(\\1\\)\\(?:$\\|[] \t.,:;!?'\")}*/_+[-]\\)" t)
    (markup "\\(?:^\\|[] \t('\"{*/_+-]\\)\\([*/_+]\\)\\([^ \t\n]\\|[^ \t\n].*?[^ \t\n]\\)\\(\\1\\)\\(?:$\\|[] \t.,:;!?'\")}*/_+[-]\\)")))

(defconst haadi/grammarly--markdown-rules
  '((drop "\\`---\n\\(?:.*\n\\)*?---$")
    (drop "^[ \t]*\\(```\\|~~~\\)\\(?:.\\|\n\\)*?\n[ \t]*\\1[ \t]*$")
    (drop "<!--\\(?:.\\|\n\\)*?-->")
    (drop "^[ \t]*|.*$")
    (break "^#+ +")
    (break "^[ \t]*\\(?:[-+*]\\|[0-9]+[.)]\\) +\\(?:\\[[ xX]\\] +\\)?")
    (drop "^> ?")
    (drop "\\(!?\\[\\)[^]\n]*\\](" 1)
    (drop "!?\\[[^]\n]*\\(\\]([^)\n]*)\\)" 1)
    (markup "\\(`+\\)\\([^`\n]+\\)\\(\\1\\)" t)
    (markup "\\(\\*\\*\\|__\\)\\([^ \t\n].*?\\)\\(\\1\\)")
    (markup "\\(?:^\\|[^*[:alnum:]]\\)\\([*_]\\)\\([^ *_\t\n][^*_\n]*?\\)\\(\\1\\)")))

;; `code' drops from the match to the end of the Typst code that starts there.
(defconst haadi/grammarly--typst-rules
  '((drop "/\\*\\(?:.\\|\n\\)*?\\*/")
    (drop "\\(?:^\\|[^:]\\)\\(//.*\\)$" 1)
    (drop "```\\(?:.\\|\n\\)*?```")
    (code "^[ \t]*#\\(?:set\\|show\\|let\\|import\\|include\\)\\_>")
    (code "#[[:alpha:]_][[:alnum:]_.-]*")
    (break "^[ \t]*=+ +")
    (break "^[ \t]*\\(?:[-+/]\\|[0-9]+\\.\\) +")
    (protect "\\$[^$]*\\$")
    (drop "[ \t]*<[[:alpha:]][[:alnum:]_:.-]*>")
    (protect "@[[:alpha:]][[:alnum:]_:.-]*")
    (markup "\\(`\\)\\([^`\n]+\\)\\(`\\)" t)
    (markup "\\(?:^\\|[^[:alnum:]\\]\\)\\([*_]\\)\\([^ \t\n].*?\\)\\(\\1\\)\\(?:$\\|[^[:alnum:]]\\)")))

(defun haadi/grammarly--typst-code-end (start)
  "Return the end of the Typst code from START to point.
Point is after a keyword like #set, or after a function name like #link."
  (save-excursion
    (if (save-excursion (goto-char start) (looking-at "[ \t]*#\\(?:set\\|show\\|let\\|import\\|include\\)\\_>"))
        ;; The whole statement, however many lines its brackets span.
        (let ((depth 0) done)
          (while (not done)
            (pcase (char-after)
              ('nil (setq done t))
              (?\n (if (<= depth 0) (setq done t) (forward-char)))
              ((or ?\( ?\[ ?{) (cl-incf depth) (forward-char))
              ((or ?\) ?\] ?}) (cl-decf depth) (forward-char))
              (?\" (or (re-search-forward "\\=\"\\(?:[^\"\\]\\|\\\\.\\)*\"" nil t) (forward-char)))
              (_ (forward-char)))))
      ;; Just the name and arguments: [content] after them is prose.
      (when (eq (char-after) ?\()
        (let ((depth 0))
          (while (progn (pcase (char-after)
                          (?\( (cl-incf depth) (forward-char))
                          (?\) (cl-decf depth) (forward-char))
                          (?\" (or (re-search-forward "\\=\"\\(?:[^\"\\]\\|\\\\.\\)*\"" nil t) (forward-char)))
                          ('nil (setq depth 0))
                          (_ (forward-char)))
                        (> depth 0))))))
    (point)))

(defun haadi/grammarly--flags (beg end)
  "Return a vector saying how to treat each character between BEG and END.
nil sends it as is, `drop' leaves it out, `break' leaves it out and starts a new
paragraph, and `protect' sends it but ignores suggestions that touch it."
  (let ((flags (make-vector (- end beg) nil))
        (case-fold-search t))
    (cl-flet ((mark (from to flag)
                (cl-loop for i from (max from beg) below (min to end)
                         unless (memq (aref flags (- i beg)) '(drop break))
                         do (aset flags (- i beg) flag))))
      (save-excursion
        (save-match-data
          (pcase-dolist (`(,kind ,regexp ,arg)
                         (append (cond ((derived-mode-p 'org-mode) haadi/grammarly--org-rules)
                                       ((derived-mode-p 'markdown-mode 'markdown-ts-mode)
                                        haadi/grammarly--markdown-rules)
                                       ((derived-mode-p 'typst-ts-mode 'typst-mode)
                                        haadi/grammarly--typst-rules))
                                 haadi/grammarly--common-rules))
            (goto-char (point-min))
            (while (and (< (point) end) (re-search-forward regexp nil t))
              (pcase kind
                ('code
                 (let* ((from (match-beginning 0))
                        (to (haadi/grammarly--typst-code-end from)))
                   (mark from to 'drop)
                   (goto-char to)
                   ;; Content brackets are not prose, but what is in them is.
                   (when (eq (char-after) ?\[)
                     (when-let* ((close (ignore-errors
                                          (with-syntax-table text-mode-syntax-table
                                            (scan-lists (point) 1 0)))))
                       (mark (1- close) close 'drop))
                     (mark (point) (1+ (point)) 'drop)
                     (forward-char))
                   (set-match-data (list from (point)))))
                ('markup
                    (mark (match-beginning 1) (match-end 1) 'drop)
                    (mark (match-beginning 3) (match-end 3) 'drop)
                    (when arg (mark (match-beginning 2) (match-end 2) 'protect))
                    ;; Step back inside, so nested and adjacent markup is found.
                    (goto-char (if arg (match-end 3) (match-beginning 2))))
                (_ (mark (match-beginning (or arg 0)) (match-end (or arg 0)) kind)))
              (when (= (match-beginning 0) (match-end 0))
                (if (eobp) (goto-char (1+ end)) (forward-char 1))))))))
    flags))

(defun haadi/grammarly--extract (beg end)
  "Return a list of (TEXT . MAP) for the prose between BEG and END.
MAP is a vector giving the buffer position of each UTF-16 unit in TEXT, or nil
for units that suggestions must not touch."
  (let ((flags (haadi/grammarly--flags beg end))
        chunks chars map (units 0) break-at)
    (cl-labels ((emit (char pos)
                  (push char chars)
                  (dotimes (_ (if (> char #xFFFF) 2 1))
                    (push pos map)
                    (cl-incf units)))
                (flush ()
                  (let ((text (concat (nreverse chars))))
                    (when (string-match-p "[[:alpha:]]" text)
                      (push (cons text (vconcat (nreverse map))) chunks)))
                  (setq chars nil map nil units 0)))
      (cl-loop
       for pos from beg below end
       for char = (char-after pos)
       for flag = (aref flags (- pos beg))
       do (pcase flag
            ('drop)
            ('break (unless (eql break-at (1- pos)) (emit ?\n nil))
                    (setq break-at pos))
            (_ (emit char (unless (eq flag 'protect) pos))
               ;; Prefer to split between paragraphs, but never go over the limit.
               (when (or (>= units haadi/grammarly-max-units)
                         (and (eq char ?\n) (> units (* 0.8 haadi/grammarly-max-units))))
                 (flush)))))
      (flush))
    (nreverse chunks)))

;;;; Showing changes

(defun haadi/grammarly--words (text)
  "Split TEXT into a vector of words, runs of blanks, and single symbols."
  (let ((start 0) words)
    (while (and (< start (length text))
                (string-match "[[:alnum:]'’]+\\|[ \t\n]+\\|." text start))
      (push (match-string 0 text) words)
      (setq start (match-end 0)))
    (vconcat (nreverse words))))

(defun haadi/grammarly--diff (old new)
  "Return the word changes from OLD to NEW as a list of (BEG END REPLACEMENT).
BEG and END are offsets in OLD."
  (let* ((a (haadi/grammarly--words old)) (b (haadi/grammarly--words new))
         (n (length a)) (m (length b)) (lo 0) hunks)
    (while (and (< lo n) (< lo m) (equal (aref a lo) (aref b lo))) (cl-incf lo))
    (while (and (> n lo) (> m lo) (equal (aref a (1- n)) (aref b (1- m))))
      (cl-decf n) (cl-decf m))
    (let* ((h (- n lo)) (w (- m lo)) (pos 0) (i 0) (j 0))
      (dotimes (k lo) (cl-incf pos (length (aref a k))))
      (cl-flet ((add (beg end text)
                  (let ((last (car hunks)))
                    ;; Join changes with nothing but a space between them.
                    (if (and last (string-blank-p (substring old (nth 1 last) beg)))
                        (setcar hunks (list (car last) end
                                            (concat (nth 2 last) (substring old (nth 1 last) beg) text)))
                      (push (list beg end text) hunks)))))
        (if (> (* h w) 1000000)
            ;; Too long to compare word by word.
            (add pos (+ pos (apply #'+ (mapcar #'length (seq-subseq a lo n))))
                 (apply #'concat (append (seq-subseq b lo m) nil)))
          ;; Longest common subsequence.
          (let ((table (make-vector (* (1+ h) (1+ w)) 0)))
            (cl-flet ((at (x y) (aref table (+ (* x (1+ w)) y))))
              (cl-loop for x from (1- h) downto 0 do
                       (cl-loop for y from (1- w) downto 0 do
                                (aset table (+ (* x (1+ w)) y)
                                      (if (equal (aref a (+ lo x)) (aref b (+ lo y)))
                                          (1+ (at (1+ x) (1+ y)))
                                        (max (at (1+ x) y) (at x (1+ y)))))))
              (while (or (< i h) (< j w))
                (let ((x (and (< i h) (aref a (+ lo i)))) (y (and (< j w) (aref b (+ lo j)))))
                  (cond ((and x (equal x y)) (cl-incf pos (length x)) (cl-incf i) (cl-incf j))
                        ((and x (or (not y) (>= (at (1+ i) j) (at i (1+ j)))))
                         (add pos (+ pos (length x)) "")
                         (cl-incf pos (length x)) (cl-incf i))
                        (t (add pos pos y) (cl-incf j))))))))))
    (nreverse hunks)))

(defun haadi/grammarly--diff-string (old new)
  "Return OLD with its changes to NEW marked by color."
  (let ((at 0) (out ""))
    (pcase-dolist (`(,beg ,end ,text) (haadi/grammarly--diff old new))
      (setq out (concat out (substring old at beg)
                        (propertize (substring old beg end) 'face 'haadi/grammarly-removed)
                        (if (or (= beg end) (string-empty-p text)) "" " ")
                        (propertize text 'face 'haadi/grammarly-added))
            at end))
    (concat out (substring old at))))

(defvar haadi/grammarly--dictionary nil "Cached dictionary, as (MODIFIED . WORDS).")

(defun haadi/grammarly--dictionary ()
  "Return the words Grammarly must leave alone, rereading the file if it changed."
  (let ((modified (file-attribute-modification-time (file-attributes haadi/grammarly-words-file))))
    (unless (and haadi/grammarly--dictionary (equal modified (car haadi/grammarly--dictionary)))
      (setq haadi/grammarly--dictionary
            (cons modified
                  (when modified
                    (with-temp-buffer
                      (insert-file-contents haadi/grammarly-words-file)
                      (cl-remove-if (lambda (w) (string-prefix-p "#" w))
                                    (split-string (buffer-string) "\n" t "[ \t\r]+")))))))
    (cdr haadi/grammarly--dictionary)))

(defun haadi/grammarly--count (word text)
  "Count how often the dictionary WORD appears in TEXT."
  (let ((case-fold-search (equal word (downcase word))) (start 0) (count 0)
        (regexp (concat "\\(?:^\\|[^[:alnum:]]\\)\\(" (regexp-quote word) "\\)\\(?:$\\|[^[:alnum:]]\\)")))
    (while (string-match regexp text start)
      (cl-incf count)
      (setq start (match-end 1)))
    count))

(defun haadi/grammarly--loses-word-p (old new)
  "Return non-nil if changing OLD to NEW would lose a dictionary word."
  (cl-some (lambda (word) (> (haadi/grammarly--count word old) (haadi/grammarly--count word new)))
           (haadi/grammarly--dictionary)))

(defvar haadi/grammarly--card " *grammarly-card*")

(defun haadi/grammarly--hide-card ()
  "Hide the popup card."
  (when (and (fboundp 'posframe-hide) (get-buffer haadi/grammarly--card))
    (posframe-hide haadi/grammarly--card)))

(defvar-local haadi/grammarly--shown nil "The suggestion or rewrite the card is showing.")
(defvar-local haadi/grammarly--card-start nil "Where the window started when the card was placed.")

(defun haadi/grammarly--scrolled (window _start)
  "Move the card along after WINDOW scrolls."
  (when (eq window (selected-window))
    (run-at-time
     0 nil (lambda (buffer)
             (when (and (buffer-live-p buffer) (eq buffer (window-buffer (selected-window))))
               (with-current-buffer buffer
                 (when (and haadi/grammarly--shown
                            (not (eql haadi/grammarly--card-start (window-start))))
                   (haadi/grammarly--refresh-card)))))
     (window-buffer window))))

(defun haadi/grammarly--show-card (text beg end)
  "Show TEXT in a popup card below the text from BEG to END.
Use the echo area on a terminal."
  ;; Finish any scrolling first, or the card is placed by the old layout.
  (redisplay)
  (setq haadi/grammarly--card-start (window-start))
  (add-hook 'window-scroll-functions #'haadi/grammarly--scrolled nil t)
  (if (not (and (display-graphic-p) (require 'posframe nil t)))
      (let ((message-log-max nil)) (message "%s" text))
    (posframe-show
     haadi/grammarly--card
     ;; Line up with the start of the text, unless it wraps onto more lines.
     ;; If the end is off screen, stay with the cursor.
     ;; Pad with prefixes, since posframe's border is also its only margin.
     :string (concat (propertize "\n" 'face '(:height 0.4))
                     (propertize text 'line-prefix "  " 'wrap-prefix "  ")
                     (propertize "\n " 'face '(:height 0.4)))
     :position (let* ((last (max beg (1- end)))
                      (first-xy (posn-x-y (or (posn-at-point beg) '(nil nil (0 . -1)))))
                      (last-xy (posn-x-y (or (posn-at-point last) '(nil nil (0 . -2))))))
                 (cond ((not (pos-visible-in-window-p last)) (point))
                       ((equal (cdr first-xy) (cdr last-xy)) beg)
                       (t last)))
     :max-width (min 72 (max 30 (- (frame-width) 4)))
     :y-pixel-offset 4
     :right-fringe 16
     :border-width 1
     :border-color (face-foreground 'shadow nil t)
     :background-color (face-background 'region nil t)
     :foreground-color (face-foreground 'default nil t)
     :lines-truncate nil
     :hidehandler #'posframe-hidehandler-when-buffer-switch)
    (with-current-buffer haadi/grammarly--card
      (setq-local word-wrap t))))

(defun haadi/grammarly--keys (&rest pairs)
  "Format PAIRS of keys and what they do as a dim line."
  (mapconcat (pcase-lambda (`(,key ,what))
               (concat (propertize key 'face 'help-key-binding) " " (propertize what 'face 'font-lock-doc-face)))
             (seq-partition pairs 2) "   "))

;;;; Suggestions

(defvar-local haadi/grammarly--dismissed nil "Suggestions dismissed in this buffer.")
(defvar-local haadi/grammarly--changes nil "Edits made while a check is running, newest first.")
(defvar-local haadi/grammarly--checking nil "Identifies the running check, if any.")
(defvar-local haadi/grammarly--rewrite nil
  "The rewrite under review, as (BEG END OLD HUNKS OVERLAYS).")

(defun haadi/grammarly--in-rewrite-p ()
  "Return non-nil if point is in text with a rewrite under review."
  (and haadi/grammarly--rewrite
       (<= (car haadi/grammarly--rewrite) (point) (nth 1 haadi/grammarly--rewrite))))

(defun haadi/grammarly--track (beg end len)
  "Remember an edit from BEG to END that replaced LEN characters."
  (push (list beg end len) haadi/grammarly--changes))

(defun haadi/grammarly--now (pos changes)
  "Return where POS is after CHANGES (oldest first), or nil if it was edited."
  (cl-loop for (beg end len) in changes
           while pos
           do (cond ((>= pos (+ beg len)) (cl-incf pos (- end beg len)))
                    ((>= pos beg) (setq pos nil))))
  pos)

(defun haadi/grammarly--edit (edit map changes)
  "Turn EDIT into (BEG END REPLACEMENT) using MAP and CHANGES.
Return nil if it can't be placed."
  (let-alist edit
    (let* ((original (or .original ""))
           (units (/ (string-bytes (encode-coding-string original 'utf-16le)) 2))
           (size (length map))
           (at (lambda (i) (and (<= 0 i) (< i size) (aref map i)
                                (haadi/grammarly--now (aref map i) changes))))
           (beg (or (funcall at .start_offset)
                    ;; Inserting at the very end of a stretch of text.
                    (and (= units 0)
                         (when-let* ((before (funcall at (1- .start_offset)))) (1+ before)))))
           (last (if (= units 0) beg (funcall at (+ .start_offset units -1))))
           (end (and last (if (= units 0) beg (1+ last)))))
      (when (and beg end (<= beg end (point-max))
                 (equal original (buffer-substring-no-properties beg end)))
        (list beg end (or .replacement ""))))))

(defun haadi/grammarly--add (suggestion map changes)
  "Underline SUGGESTION, placing it with MAP and CHANGES. Return non-nil if shown."
  (let-alist suggestion
    (let* ((options (cl-loop for option in .edit_options
                             for edits = (mapcar (lambda (e) (haadi/grammarly--edit e map changes)) option)
                             when (and edits (not (memq nil edits))) collect edits))
           ;; Skip fixes that would change a word in the dictionary.
           (options (cl-remove-if
                     (lambda (edits)
                       (let* ((from (apply #'min (mapcar #'car edits)))
                              (to (apply #'max (mapcar #'cadr edits)))
                              ;; Compare whole words, even if only part of one changes.
                              (from (save-excursion (goto-char from) (skip-chars-backward "[:alnum:]") (point)))
                              (to (save-excursion (goto-char to) (skip-chars-forward "[:alnum:]") (point)))
                              (old (buffer-substring-no-properties from to)) (new old))
                         (pcase-dolist (`(,b ,e ,text) (sort (copy-sequence edits) (lambda (x y) (> (car x) (car y)))))
                           (setq new (concat (substring new 0 (- b from)) text (substring new (- e from)))))
                         (haadi/grammarly--loses-word-p old new)))
                     options))
           (all (apply #'append options)))
      (when all
        (let ((beg (apply #'min (mapcar #'car all)))
              (end (apply #'max (mapcar #'cadr all))))
          ;; Give pure insertions something visible to sit on.
          (when (= beg end)
            (if (> beg (line-beginning-position)) (cl-decf beg)
              (setq end (min (point-max) (1+ end)))))
          (let ((key (list .message (buffer-substring-no-properties beg end))))
            (unless (or (member key haadi/grammarly--dismissed)
                        (cl-some (lambda (ov) (equal (overlay-get ov 'haadi/grammarly-key) key))
                                 (overlays-in beg end)))
              (let ((ov (make-overlay beg end)))
                (overlay-put ov 'haadi/grammarly t)
                (overlay-put ov 'haadi/grammarly-key key)
                (overlay-put ov 'haadi/grammarly-category (capitalize (or .category "suggestion")))
                (overlay-put ov 'haadi/grammarly-message (or .message ""))
                (overlay-put ov 'haadi/grammarly-options
                             (mapcar (lambda (edits)
                                       (mapcar (pcase-lambda (`(,b ,e ,new)) (list (- b beg) (- e beg) new))
                                               (sort (copy-sequence edits) (lambda (a b) (> (car a) (car b))))))
                                     options))
                (overlay-put ov 'evaporate t)
                (overlay-put ov 'priority 10)
                (overlay-put ov 'modification-hooks '(haadi/grammarly--edited))
                (overlay-put ov 'help-echo (overlay-get ov 'haadi/grammarly-message))
                (overlay-put ov 'face (if (equal (downcase (or .category "")) "clarity")
                                          'haadi/grammarly-clarity 'haadi/grammarly-mistake))
                ov))))))))

(defun haadi/grammarly--edited (overlay after &rest _)
  "Delete OVERLAY once its text has changed (AFTER is non-nil)."
  (when after (delete-overlay overlay)))

(defun haadi/grammarly--all ()
  "Return the suggestions in the buffer, in order."
  (sort (cl-remove-if-not (lambda (ov) (overlay-get ov 'haadi/grammarly))
                          (overlays-in (point-min) (point-max)))
        (lambda (a b) (< (overlay-start a) (overlay-start b)))))

(defun haadi/grammarly--at-point ()
  "Return the shortest suggestion at point, or nil."
  (car (sort (cl-remove-if-not (lambda (ov) (overlay-get ov 'haadi/grammarly))
                               (overlays-at (point)))
             (lambda (a b) (< (- (overlay-end a) (overlay-start a))
                              (- (overlay-end b) (overlay-start b)))))))

(defun haadi/grammarly--preview (overlay edits)
  "Return the text of OVERLAY with EDITS made."
  (let ((text (buffer-substring-no-properties (overlay-start overlay) (overlay-end overlay))))
    (pcase-dolist (`(,beg ,end ,new) edits)
      (setq text (concat (substring text 0 beg) new (substring text end))))
    text))

(defun haadi/grammarly--describe ()
  "Show a card for the rewrite or suggestion at point, or hide it."
  (let ((item (and (not (bound-and-true-p evil-insert-state-minor-mode))
                   (or (and (haadi/grammarly--in-rewrite-p) haadi/grammarly--rewrite)
                       (haadi/grammarly--at-point)))))
    (unless (eq item haadi/grammarly--shown)
      (setq haadi/grammarly--shown item)
      (cond
       ((not item) (haadi/grammarly--hide-card))
       ((overlayp item)
        (let* ((all (haadi/grammarly--all))
               (options (overlay-get item 'haadi/grammarly-options))
               (old (haadi/grammarly--preview item nil)))
          (haadi/grammarly--show-card
           (concat (propertize (overlay-get item 'haadi/grammarly-category) 'face 'bold)
                   (propertize (format "  %d/%d" (1+ (or (cl-position item all) 0)) (length all)) 'face 'font-lock-doc-face)
                   "\n\n"
                   (mapconcat (lambda (edits)
                                (haadi/grammarly--diff-string old (haadi/grammarly--preview item edits)))
                              options "\n")
                   "\n\n"
                   (overlay-get item 'haadi/grammarly-message)
                   "\n\n"
                   (haadi/grammarly--keys "C-c C-c" (if (cdr options) "choose" "accept")
                                          "C-c C-k" "dismiss" "zg" "keep word" "]g" "next"))
           (overlay-start item) (overlay-end item))))
       (t (let ((count (length (nth 3 item))))
            (haadi/grammarly--show-card
             (concat (propertize (format "Rewrite: %d change%s" count (if (= count 1) "" "s")) 'face 'bold)
                     "\n\n" (haadi/grammarly--keys "C-c C-c" "apply" "C-c C-k" "discard"))
             (marker-position (car item)) (marker-position (nth 1 item)))))))))

(defun haadi/grammarly--refresh-card ()
  "Update the card now, if the current buffer is the one on screen."
  (when (eq (current-buffer) (window-buffer (selected-window)))
    (setq haadi/grammarly--shown nil)
    (haadi/grammarly--hide-card)
    (haadi/grammarly--describe)))

(define-minor-mode haadi/grammarly-review-mode
  "Active while there are Grammarly suggestions to go through."
  :lighter " Gr"
  :keymap (make-sparse-keymap)
  (if haadi/grammarly-review-mode
      (add-hook 'post-command-hook #'haadi/grammarly--describe nil t)
    (setq haadi/grammarly--shown nil)
    (haadi/grammarly--hide-card)
    (unless (bound-and-true-p haadi/grammarly-rewrite-mode)
      (remove-hook 'post-command-hook #'haadi/grammarly--describe t))))

(defun haadi/grammarly--when (test command)
  "Return a key binding for COMMAND that only applies while TEST returns non-nil."
  `(menu-item "" ,command :filter ,(lambda (cmd) (when (funcall test) cmd))))

(defun haadi/grammarly--bind (mode test accept dismiss)
  "In MODE, bind the usual keys to ACCEPT and DISMISS while TEST returns non-nil."
  (dolist (key (list (kbd "C-c C-c") (kbd "RET") [return]))
    (evil-define-minor-mode-key 'normal mode key (haadi/grammarly--when test accept)))
  (evil-define-minor-mode-key 'normal mode (kbd "C-c C-k") (haadi/grammarly--when test dismiss)))

;; These keys only change meaning while point is on a suggestion or rewrite.
(with-eval-after-load 'evil
  (haadi/grammarly--bind 'haadi/grammarly-review-mode
                         (lambda () (and (not (haadi/grammarly--in-rewrite-p)) (haadi/grammarly--at-point)))
                         #'haadi/grammarly-accept #'haadi/grammarly-dismiss)
  (haadi/grammarly--bind 'haadi/grammarly-rewrite-mode #'haadi/grammarly--in-rewrite-p
                         #'haadi/grammarly-rewrite-apply #'haadi/grammarly-rewrite-discard)
  (evil-define-minor-mode-key 'normal 'haadi/grammarly-review-mode
    (kbd "zg") (haadi/grammarly--when #'haadi/grammarly--at-point #'haadi/grammarly-add-word)
    (kbd "]g") #'haadi/grammarly-next
    (kbd "[g") #'haadi/grammarly-previous))

(defun haadi/grammarly-next (&optional backward)
  "Go to the next suggestion, or the previous one if BACKWARD. Wraps around."
  (interactive)
  (let* ((starts (mapcar #'overlay-start (haadi/grammarly--all)))
         (starts (if backward (nreverse starts) starts)))
    (if (not starts)
        (progn (haadi/grammarly-review-mode -1)
               (message "Grammarly: no suggestions left"))
      (goto-char (or (cl-find-if (lambda (s) (if backward (< s (point)) (> s (point)))) starts)
                     (car starts)))
      (setq haadi/grammarly--shown nil))))

(defun haadi/grammarly-previous ()
  "Go to the previous suggestion."
  (interactive)
  (haadi/grammarly-next t))

(defun haadi/grammarly-accept ()
  "Apply the suggestion at point, asking which one if there are several."
  (interactive)
  (let* ((ov (or (haadi/grammarly--at-point) (user-error "No suggestion here")))
         (choices (mapcar (lambda (edits) (cons (haadi/grammarly--preview ov edits) edits))
                          (overlay-get ov 'haadi/grammarly-options)))
         (edits (cdr (if (cdr choices)
                         (assoc (completing-read "Replace with: " choices nil t nil nil (caar choices))
                                choices)
                       (car choices))))
         (beg (overlay-start ov)))
    (delete-overlay ov)
    (atomic-change-group
      (save-excursion
        (pcase-dolist (`(,from ,to ,new) edits)
          (goto-char (+ beg from))
          (delete-region (point) (+ beg to))
          (insert new))))
    (haadi/grammarly-next)))

(defun haadi/grammarly-dismiss ()
  "Drop the suggestion at point and don't show it again in this buffer."
  (interactive)
  (let ((ov (or (haadi/grammarly--at-point) (user-error "No suggestion here"))))
    (push (overlay-get ov 'haadi/grammarly-key) haadi/grammarly--dismissed)
    (delete-overlay ov)
    (haadi/grammarly-next)))

(defun haadi/grammarly-add-word (word)
  "Add WORD to the dictionary, and drop the suggestions that would change it."
  (interactive
   (let* ((ov (or (haadi/grammarly--at-point) (user-error "No suggestion here")))
          (old (haadi/grammarly--preview ov nil))
          (new (haadi/grammarly--preview ov (car (overlay-get ov 'haadi/grammarly-options))))
          (words (delete-dups
                  (cl-loop for (beg end _) in (haadi/grammarly--diff old new)
                           append (mapcar (lambda (w) (replace-regexp-in-string "['’]s\\'" "" w))
                                          (split-string (substring old beg end) "[^[:alnum:]'’-]+" t))))))
     (list (if (and words (not (cdr words))) (car words)
             (completing-read "Keep word: " words nil nil nil nil (car words))))))
  (setq word (string-trim word))
  (when (string-empty-p word) (user-error "No word given"))
  (unless (member word (haadi/grammarly--dictionary))
    (let ((coding-system-for-write 'utf-8)
          (text (if (file-exists-p haadi/grammarly-words-file)
                    (with-temp-buffer (insert-file-contents haadi/grammarly-words-file) (buffer-string))
                  "# Words Grammarly must leave alone, one per line.\n# Lowercase words match in any case. Others match exactly.\n")))
      (write-region (concat text (unless (string-suffix-p "\n" text) "\n") word "\n")
                    nil haadi/grammarly-words-file nil 'silent))
    (setq haadi/grammarly--dictionary nil))
  (dolist (ov (haadi/grammarly--all))
    (let* ((old (haadi/grammarly--preview ov nil))
           (keep (cl-remove-if (lambda (edits) (haadi/grammarly--loses-word-p old (haadi/grammarly--preview ov edits)))
                               (overlay-get ov 'haadi/grammarly-options))))
      (if keep (overlay-put ov 'haadi/grammarly-options keep) (delete-overlay ov))))
  (unless (haadi/grammarly--all) (haadi/grammarly-review-mode -1))
  (haadi/grammarly--refresh-card)
  (message "Grammarly: will leave “%s” alone" word))

(defun haadi/grammarly-edit-words ()
  "Open the dictionary file."
  (interactive)
  (find-file haadi/grammarly-words-file))

(defun haadi/grammarly-clear (&optional beg end)
  "Remove suggestions between BEG and END, or in the whole buffer."
  (interactive)
  (save-restriction
    (widen)
    (remove-overlays (or beg (point-min)) (or end (point-max)) 'haadi/grammarly t))
  (unless beg (haadi/grammarly-review-mode -1)))

(defun haadi/grammarly-check (beg end &optional quiet)
  "Check the region from BEG to END, or the whole buffer, with Grammarly.
Say nothing unless there is a problem if QUIET."
  (interactive (if (use-region-p) (list (region-beginning) (region-end))
                 (list (point-min) (point-max))))
  (let ((chunks (save-restriction (widen) (haadi/grammarly--extract beg end)))
        (buffer (current-buffer))
        (from (copy-marker beg)) (to (copy-marker end t))
        (id (list nil)) results)
    (if (not chunks)
        (unless quiet (user-error "Nothing to check"))
      (deactivate-mark)
      ;; A newer check replaces one that is still running.
      (setq haadi/grammarly--checking id
            haadi/grammarly--changes nil)
      (add-hook 'after-change-functions #'haadi/grammarly--track nil t)
      (unless quiet (message "Grammarly: checking..."))
      (cl-labels
          ((current-p () (and (buffer-live-p buffer)
                              (eq id (buffer-local-value 'haadi/grammarly--checking buffer))))
           (stop ()
             (when (current-p)
               (with-current-buffer buffer
                 (remove-hook 'after-change-functions #'haadi/grammarly--track t)
                 (setq haadi/grammarly--checking nil))))
           (next (todo)
             (haadi/grammarly--call
              "check_proofreading"
              `((text . ,(caar todo)) (include_clarity . ,(if haadi/grammarly-clarity t :false)))
              (lambda (data)
                (when (current-p)
                  (push (cons (alist-get 'suggestions data) (cdar todo)) results)
                  (if (cdr todo) (next (cdr todo)) (show))))
              #'stop))
           (show ()
             (with-current-buffer buffer
               (let ((changes (reverse haadi/grammarly--changes)) (shown 0) (total 0))
                 (stop)
                 (save-excursion
                   (save-restriction
                     (widen)
                     (haadi/grammarly-clear from to)
                     (pcase-dolist (`(,suggestions . ,map) results)
                       (dolist (suggestion suggestions)
                         (cl-incf total)
                         (when (haadi/grammarly--add suggestion map changes) (cl-incf shown))))))
                 (haadi/grammarly-review-mode (if (haadi/grammarly--all) 1 -1))
                 (haadi/grammarly--refresh-card)
                 (unless quiet
                   (message "Grammarly: %s%s"
                            (pcase shown (0 "no suggestions") (1 "1 suggestion") (n (format "%d suggestions" n)))
                            (if (= shown total) ""
                              (format " (%d hidden: dismissed, duplicate, edited since, in markup, or in your dictionary)" (- total shown)))))))))
        (next chunks)))))

;;;; Checking on save

(defvar-local haadi/grammarly--dirty nil "Markers around the text changed since the last save.")

(defun haadi/grammarly--touch (beg end _len)
  "Widen the changed area to include BEG to END."
  (if haadi/grammarly--dirty
      (progn (set-marker (car haadi/grammarly--dirty) (min beg (car haadi/grammarly--dirty)))
             (set-marker (cdr haadi/grammarly--dirty) (max end (cdr haadi/grammarly--dirty))))
    (setq haadi/grammarly--dirty (cons (copy-marker beg) (copy-marker end t)))))

(defun haadi/grammarly--check-dirty ()
  "Check the paragraphs changed since the last save."
  (when haadi/grammarly--dirty
    (save-excursion
      (save-restriction
        (widen)
        (let ((beg (progn (goto-char (car haadi/grammarly--dirty))
                          (if (re-search-backward "^[ \t]*$" nil t) (point) (point-min))))
              (end (progn (goto-char (cdr haadi/grammarly--dirty))
                          (if (re-search-forward "^[ \t]*$" nil t) (point) (point-max)))))
          (setq haadi/grammarly--dirty nil)
          (haadi/grammarly-check beg end t))))))

(define-minor-mode haadi/grammarly-on-save-mode
  "Send changed paragraphs to Grammarly on every save. Off unless you turn it on."
  :lighter " Gr+"
  (if haadi/grammarly-on-save-mode
      (progn (add-hook 'after-change-functions #'haadi/grammarly--touch nil t)
             (add-hook 'after-save-hook #'haadi/grammarly--check-dirty nil t))
    (setq haadi/grammarly--dirty nil)
    (remove-hook 'after-change-functions #'haadi/grammarly--touch t)
    (remove-hook 'after-save-hook #'haadi/grammarly--check-dirty t)))

;;;; Rewriting

(define-minor-mode haadi/grammarly-rewrite-mode
  "Active while a rewrite is shown in the buffer."
  :keymap (make-sparse-keymap)
  (if haadi/grammarly-rewrite-mode
      (add-hook 'post-command-hook #'haadi/grammarly--describe nil t)
    (pcase-let ((`(,beg ,end ,_ ,_ ,overlays) haadi/grammarly--rewrite))
      (mapc #'delete-overlay overlays)
      ;; Bring back the underlines hidden while the rewrite was showing.
      (when beg
        (dolist (ov (overlays-in beg end))
          (when-let* ((face (overlay-get ov 'haadi/grammarly-face)))
            (overlay-put ov 'face face)))))
    (setq haadi/grammarly--rewrite nil)
    (unless haadi/grammarly-review-mode
      (remove-hook 'post-command-hook #'haadi/grammarly--describe t))
    (haadi/grammarly--refresh-card)))

(defun haadi/grammarly-rewrite-discard ()
  "Drop the rewrite being shown."
  (interactive)
  (haadi/grammarly-rewrite-mode -1))

(defun haadi/grammarly-rewrite-apply ()
  "Make the changes being shown."
  (interactive)
  (pcase-let ((`(,beg ,end ,old ,hunks ,_)
               (or haadi/grammarly--rewrite (user-error "No rewrite to apply"))))
    (let ((same (equal old (buffer-substring-no-properties beg end)))
          (start (marker-position beg)))
      (haadi/grammarly-rewrite-mode -1)
      (unless same (user-error "The text has changed, so the rewrite no longer fits"))
      (atomic-change-group
        (save-excursion
          (pcase-dolist (`(,from ,to ,new) (reverse hunks))
            (goto-char (+ start from))
            (delete-region (point) (+ start to))
            (insert new))))
      (unless (haadi/grammarly--all) (haadi/grammarly-review-mode -1))
      (haadi/grammarly--refresh-card))))

(defun haadi/grammarly--show-rewrite (beg end old new)
  "Mark the changes from OLD to NEW in the text between markers BEG and END."
  (when (buffer-live-p (marker-buffer beg))
    (with-current-buffer (marker-buffer beg)
      (cond
       ((not (equal old (buffer-substring-no-properties beg end)))
        (message "Grammarly: the text changed while waiting, so try again"))
       ((equal old new) (message "Grammarly: nothing to change"))
       (t
        (when haadi/grammarly--rewrite (haadi/grammarly-rewrite-mode -1))
        (dolist (ov (overlays-in beg end))
          (when (overlay-get ov 'haadi/grammarly)
            (overlay-put ov 'haadi/grammarly-face (overlay-get ov 'face))
            (overlay-put ov 'face nil)))
        (let* ((hunks (haadi/grammarly--keep-words old (haadi/grammarly--diff old new)))
               (overlays
                (mapcar (pcase-lambda (`(,from ,to ,text))
                          (let ((ov (make-overlay (+ beg from) (+ beg to))))
                            (overlay-put ov 'priority 20)
                            (overlay-put ov 'face 'haadi/grammarly-removed)
                            (overlay-put ov (if (= from to) 'before-string 'after-string)
                                         (propertize text 'face 'haadi/grammarly-added))
                            ov))
                        hunks)))
          (if (not hunks)
              (progn (haadi/grammarly-rewrite-mode -1)
                     (message "Grammarly: nothing to change"))
            (setq haadi/grammarly--rewrite (list beg end old hunks overlays))
            (haadi/grammarly-rewrite-mode 1)
            (haadi/grammarly--refresh-card)
            (message "Grammarly: %d change%s" (length hunks) (if (cdr hunks) "s" "")))))))))

(defun haadi/grammarly--keep-words (old hunks)
  "Drop the HUNKS that would change a dictionary word in OLD."
  (cl-remove-if (pcase-lambda (`(,beg ,end ,new))
                  (haadi/grammarly--loses-word-p (substring old beg end) new))
                hunks))

(defun haadi/grammarly-rewrite (beg end &optional pick-voice)
  "Show a corrected version of the region from BEG to END, or paragraph at point.
With a prefix argument (PICK-VOICE), rewrite it in a Grammarly voice instead."
  (interactive
   (let ((bounds (if (use-region-p) (cons (region-beginning) (region-end))
                   (or (bounds-of-thing-at-point 'paragraph)
                       (user-error "No region or paragraph here")))))
     (list (car bounds) (cdr bounds) current-prefix-arg)))
  ;; Leave the blank space around the text alone.
  (save-excursion
    (goto-char beg) (skip-chars-forward " \t\n" end) (setq beg (point))
    (goto-char end) (skip-chars-backward " \t\n" beg) (setq end (point)))
  (when (= beg end) (user-error "Nothing to rewrite"))
  (let* ((old (buffer-substring-no-properties beg end))
         (beg (copy-marker beg)) (end (copy-marker end))
         (show (lambda (data)
                 (if-let* ((new (alist-get 'rewritten_text data)))
                     (haadi/grammarly--show-rewrite beg end old (string-trim new))
                   (message "Grammarly: no rewrite came back")))))
    (deactivate-mark)
    (message "Grammarly: rewriting...")
    (if (not pick-voice)
        (haadi/grammarly--call "apply_proofreading" `((text . ,old) (include_clarity . t)) show)
      (haadi/grammarly--call
       "list_voices" nil
       (lambda (data)
         (let* ((voices (mapcar (lambda (v) (cons (alist-get 'name v) (alist-get 'voice_id v)))
                                (alist-get 'voices data)))
                (voice (cdr (assoc (completing-read "Voice: " voices nil t) voices))))
           (haadi/grammarly--call "apply_voice" `((text . ,old) (voice_id . ,voice)) show)))))))

(provide 'grammarly)
