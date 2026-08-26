;;; -*- Mode: Lisp; Syntax: Common-Lisp; indent-tabs-mode: nil; coding: utf-8; Show-Trailing-Whitespace: t -*-
;;;
;;; http.lisp — HTTP server bridge for remote control and SSE coordination
;;;

(in-package #:librecode-runner.http)

(defvar *http-bridge-server* nil
  "The active Clack server handler for the HTTP bridge.")

(defvar *http-db-path* "librecode.db"
  "Saved database path for background threads.")

(defvar *http-workspace-root* nil
  "Saved workspace root path for background threads.")

(defvar *default-max-steps* 30
  "The default maximum step count for session drive loops.")

(defvar *max-compact-attempts* 3
  "The maximum number of context compaction and retry attempts allowed per turn.")

(defvar *max-backup-provider-attempts* 2
  "The maximum number of backup-provider retry attempts allowed per turn after
a provider-error, mirroring *max-compact-attempts*'s bound on context-overflow
retries -- so a persistently-broken backup provider cannot retry forever.")

;; --- SSE Broadcast Registry ---

(defvar *sse-listeners-lock* (bt:make-lock "sse-listeners-lock"))
(defvar *sse-listeners* (make-hash-table :test 'equal)
  "Registry of session-id to list of listener mailboxes.")

(defun register-sse-listener (session-id mailbox)
  (bt:with-lock-held (*sse-listeners-lock*)
    (push mailbox (gethash session-id *sse-listeners*))))

(defun unregister-sse-listener (session-id mailbox)
  (bt:with-lock-held (*sse-listeners-lock*)
    (setf (gethash session-id *sse-listeners*)
          (delete mailbox (gethash session-id *sse-listeners*)))
    (unless (gethash session-id *sse-listeners*)
      (remhash session-id *sse-listeners*))))

(defun broadcast-sse-event (session-id event-type data)
  "Publish event to registered mailboxes for session-id."
  (let ((listeners (bt:with-lock-held (*sse-listeners-lock*)
                     (copy-list (gethash session-id *sse-listeners*)))))
    (dolist (mbox listeners)
      (librecode-runner.protocol:send-message mbox (list event-type data)))))

;; --- JSON Helpers ---

(defun symbol-to-json-key (sym)
  (substitute #\_ #\- (string-downcase (symbol-name sym))))

(defun coerce-to-json (val)
  "Recursively coerce Lisp plists/alists/lists to JSON-compatible forms."
  (cond
    ((null val) nil)
    ((eq val t) t)
    ((hash-table-p val) val)
    ((and (listp val) (consp val) (keywordp (car val)))
     (let ((ht (make-hash-table :test 'equal)))
       (loop for (k v) on val by #'cddr
             do (setf (gethash (symbol-to-json-key k) ht) (coerce-to-json v)))
       ht))
    ((vectorp val)
     (if (stringp val)
         val
         (map 'vector #'coerce-to-json val)))
    ((listp val)
     (mapcar #'coerce-to-json val))
    (t val)))

(defvar *http-origin* nil)

(defun allowed-origin-p (origin)
  (unless origin (return-from allowed-origin-p t))
  (or (uiop:string-prefix-p "http://localhost:" origin)
      (uiop:string-prefix-p "http://127.0.0.1:" origin)
      (string= "oc://renderer" origin)
      (string= "tauri://localhost" origin)
      (string= "http://tauri.localhost" origin)
      (string= "https://tauri.localhost" origin)
      (string= "https://opencode.ai" origin)
      (let ((len (length origin)))
        (and (>= len 20)
             (uiop:string-prefix-p "https://" origin)
             (string= ".opencode.ai" origin :start2 (- len 12))))))

(defun json-response (status body-plist)
  (let ((headers '(:content-type "application/json")))
    (when (allowed-origin-p *http-origin*)
      (setf headers
            (append headers
                    `(:access-control-allow-origin ,(or *http-origin* "*")
                      :access-control-allow-methods "GET, POST, PUT, DELETE, OPTIONS"
                      :access-control-allow-headers "Content-Type, Authorization, x-requested-with"))))
    (list status
          headers
          (list (com.inuoe.jzon:stringify (coerce-to-json body-plist))))))

(defun parse-json-body (env)
  "Read exactly content-length octets from the raw-body stream and parse as JSON."
  (let* ((body (getf env :raw-body))
         (len-raw (getf env :content-length))
         (len (cond
                ((integerp len-raw) len-raw)
                ((stringp len-raw) (parse-integer len-raw :junk-allowed t))
                (t nil))))
    (when (and body len (> len 0))
      (let ((octets (make-array len :element-type '(unsigned-byte 8))))
        (handler-case
            (progn
              (read-sequence octets body)
              (com.inuoe.jzon:parse octets))
          (error (c)
            (format *error-output* "ERROR: [Server] parse-json-body failed: ~A~%" c)
            (force-output *error-output*)
            nil))))))

(defun split-path (path)
  (remove "" (uiop:split-string path :separator "/") :test #'string=))

(defun make-session-json (session-id agent-id last-updated)
  (let ((ht (make-hash-table :test 'equal))
        (time-ht (make-hash-table :test 'equal)))
    (setf (gethash "created" time-ht) last-updated)
    (setf (gethash "updated" time-ht) last-updated)
    (setf (gethash "id" ht) session-id)
    (setf (gethash "slug" ht) session-id)
    (setf (gethash "projectID" ht) "default-project")
    (setf (gethash "directory" ht) (or *http-workspace-root* "."))
    (setf (gethash "title" ht) session-id)
    (setf (gethash "agent" ht) agent-id)
    (setf (gethash "version" ht) "1.0.0")
    (setf (gethash "time" ht) time-ht)
    ht))

(defun handle-list-sessions ()
  (handler-case
      (let* ((db librecode-runner.event-store:*db*)
             (rows (sqlite:execute-to-list db "SELECT session_id, agent_id, last_updated FROM session_state"))
             (sessions (mapcar (lambda (row)
                                 (make-session-json (first row) (second row) (third row)))
                               rows)))
        (json-response 200 (coerce sessions 'vector)))
    (error (c)
      (format *error-output* "ERROR: [Server] handle-list-sessions error: ~A~%" c) (force-output *error-output*)
      (json-response 500 (list :error (format nil "Error listing sessions: ~A" c))))))

;; --- Request Handlers ---

(defun handle-create-session (env)
  (handler-case
      (let* ((json (parse-json-body env))
             (agent-id (or (and json (or (gethash "agent_id" json) (gethash "agent-id" json))) "default-agent"))
             (system-context (and json (or (gethash "system_context" json) (gethash "system-context" json))))
             (ruleset (and json (gethash "ruleset" json)))
             (session-id (format nil "session-~A-~A" (librecode-runner.event-store::current-timestamp-ms) (random 1000000)))
             (db librecode-runner.event-store:*db*))
        (librecode-runner.event-store:with-transaction (db)
          ;; 1. Create session state record
          (sqlite:execute-non-query db
            "INSERT INTO session_state (session_id, agent_id, version, status, last_updated) VALUES (?, ?, 1, 'idle', ?)"
            session-id agent-id (librecode-runner.event-store::current-timestamp-ms))
          ;; 2. If system-context is provided, create the initial epoch baseline
          (when system-context
            (let ((epoch-id (format nil "epoch-~A" (random 100000))))
              (sqlite:execute-non-query db
                "INSERT INTO context_epoch (session_id, epoch_id, baseline_text, created_at) VALUES (?, ?, ?, ?)"
                session-id epoch-id system-context (librecode-runner.event-store::current-timestamp-ms))))
          ;; 3. If ruleset is provided, insert rules into permission_saved
          (when ruleset
            (let ((rules-list (if (vectorp ruleset) (coerce ruleset 'list) ruleset)))
              (dolist (rule rules-list)
                (let ((act (gethash "action" rule))
                      (res (gethash "resource" rule))
                      (eff (gethash "effect" rule)))
                  (when (and act res eff)
                    (sqlite:execute-non-query db
                      "INSERT OR REPLACE INTO permission_saved (project_id, action, resource, effect, timestamp) VALUES (?, ?, ?, ?, ?)"
                      librecode-runner.agent::*project-id* act res eff (librecode-runner.event-store::current-timestamp-ms))))))))
        (json-response 200 (list :session-id session-id)))
    (error (c)
      (format *error-output* "ERROR: [Server] handle-create-session error: ~A~%" c)
      (force-output *error-output*)
      (json-response 400 (list :error (format nil "Error creating session: ~A" c))))))

(defun handle-admit-input (session-id env)
  (handler-case
      (let* ((json (parse-json-body env))
             (prompt-id (and json (or (gethash "prompt_id" json) (gethash "id" json))))
             (prompt-text (and json (or (gethash "prompt_text" json) (gethash "text" json) (gethash "content" json))))
             (delivery-mode (or (and json (or (gethash "delivery_mode" json) (gethash "mode" json))) "STEER")))
        (unless (and prompt-id prompt-text)
          (return-from handle-admit-input (json-response 400 '(:error "Missing prompt_id or prompt_text"))))
        (let ((result (librecode-runner.session:admit-input session-id prompt-id prompt-text delivery-mode)))
          (json-response 200 (list :status (string-downcase (symbol-name result))))))
    (error (c)
      (json-response 400 (list :error (format nil "Error admitting input: ~A" c))))))

(defun call-with-session-drive-loop (session-id max-steps db-path workspace-root turn-thunk)
  "Helper function executing the session drive loop lifecycle:
1. Connects to the database and binds workspace variables.
2. Broadcasts :session-start.
3. Steps through the loop up to max-steps, handling context-overflow and
   provider-error restarts.
4. Broadcasts :session-complete on finish or :error on failure.
5. Safely disconnects the database."
  (let* ((librecode-runner.event-store:*workspace-root*
           (or workspace-root librecode-runner.event-store:*workspace-root*))
         (db (librecode-runner.event-store:connect-db db-path)))
    (unwind-protect
         (let ((librecode-runner.event-store:*db* db))
           (librecode-runner.protocol:broadcast-event session-id :session-start)
           (unwind-protect
                (handler-case
                    (let ((continue t)
                          (steps-taken 0))
                      (loop while (and continue
                                       (< steps-taken max-steps)
                                       (not (librecode-runner.protocol:session-stopping-p session-id)))
                            do (let ((withhold-tools (= (1+ steps-taken) max-steps)))
                                 (setf continue
                                       (let ((compact-attempts 0)
                                             (backup-attempts 0))
                                         (handler-bind
                                             ((librecode-runner.conditions:context-overflow
                                                (lambda (c)
                                                  (declare (ignore c))
                                                  (when (< compact-attempts *max-compact-attempts*)
                                                    (incf compact-attempts)
                                                    (invoke-restart 'librecode-runner.conditions:compact-and-retry))))
                                              (librecode-runner.conditions:provider-error
                                                (lambda (c)
                                                  (declare (ignore c))
                                                  ;; Only auto-failover when THIS session has a
                                                  ;; backup URL configured -- otherwise let the
                                                  ;; provider-error propagate exactly as it would
                                                  ;; without this handler, rather than diverting
                                                  ;; to an unconfigured endpoint.
                                                  (when (and (< backup-attempts *max-backup-provider-attempts*)
                                                             (let ((cfg (librecode-runner.provider:get-session-config session-id)))
                                                               (and cfg (getf cfg :backup-url))))
                                                    (incf backup-attempts)
                                                    (invoke-restart 'librecode-runner.conditions:retry-with-backup-provider)))))
                                           (funcall turn-thunk withhold-tools))))
                                 (incf steps-taken))))
                  (serious-condition (c)
                    (librecode-runner.protocol:broadcast-event session-id :error (format nil "~A" c))))
             (librecode-runner.protocol:broadcast-event session-id :session-complete)))
      (sqlite:disconnect db))))

(defmacro with-session-drive-loop ((session-id max-steps withhold-tools-var &key db-path workspace-root)
                                   &body body)
  "Macro wrapper around call-with-session-drive-loop."
  `(call-with-session-drive-loop
    ,session-id
    ,max-steps
    ,db-path
    ,workspace-root
    (lambda (,withhold-tools-var)
      ,@body)))

(defun handle-prompt-input (session-id env)
  (handler-case
      (let* ((json (parse-json-body env))
             (prompt-id (and json (or (gethash "prompt_id" json) (gethash "id" json))))
             (prompt-field (and json (or (gethash "prompt" json) (gethash "prompt_text" json) (gethash "text" json) (gethash "content" json))))
             (prompt-text (cond
                            ((stringp prompt-field) prompt-field)
                            ((hash-table-p prompt-field) (gethash "text" prompt-field))
                            (t nil)))
             (delivery-mode (or (and json (or (gethash "delivery" json) (gethash "delivery_mode" json) (gethash "mode" json))) "STEER"))
             (resume (if (and json (nth-value 1 (gethash "resume" json)))
                         (gethash "resume" json)
                         t))
             (provider (or (and json (gethash "provider" json)) "mock-provider"))
             (model (or (and json (gethash "model" json)) "mock-model"))
             (max-steps (or (and json (or (gethash "max_steps" json) (gethash "max-steps" json)))
                            *default-max-steps*))
             (db-path *http-db-path*)
             (workspace-root *http-workspace-root*))
        (unless (and prompt-id prompt-text)
          (return-from handle-prompt-input (json-response 400 '(:error "Missing prompt_id or prompt_text"))))
        (librecode-runner.session:admit-input session-id prompt-id prompt-text delivery-mode)
        (when resume
          (librecode-runner.protocol:wake-session session-id
            (lambda ()
              (with-session-drive-loop (session-id max-steps withhold-tools
                                        :db-path db-path
                                        :workspace-root workspace-root)
                (librecode-runner.runner:execute-provider-turn session-id provider model :withhold-tools withhold-tools)))))
        (json-response 200
                       (list :data
                             (list :admitted-seq 1
                                   :id prompt-id
                                   :session-id session-id
                                   :prompt (list :text prompt-text)
                                   :delivery (string-downcase delivery-mode)
                                   :time-created (librecode-runner.event-store::current-timestamp-ms)))))
    (error (c)
      (json-response 400 (list :error (format nil "Error handling prompt: ~A" c))))))


(defun handle-promote-input (session-id env)
  (handler-case
      (let* ((json (parse-json-body env))
             (prompt-id (and json (or (gethash "prompt_id" json) (gethash "id" json))))
             (mode-str (and json (or (gethash "mode" json) (gethash "delivery_mode" json)))))
        (if prompt-id
            (let ((promoted (librecode-runner.session:promote-input session-id prompt-id)))
              (json-response 200 (list :promoted (if promoted t nil))))
            (let* ((mode (if (and mode-str (string-equal mode-str "queue")) :queue :steer))
                   (count (librecode-runner.session:promote-pending-inputs session-id :mode mode)))
              (json-response 200 (list :promoted-count count)))))
    (error (c)
      (json-response 400 (list :error (format nil "Error promoting input: ~A" c))))))

(defun handle-wake-session (session-id env)
  (handler-case
      (let* ((json (parse-json-body env))
             (provider (or (and json (gethash "provider" json)) "mock-provider"))
             (model (or (and json (gethash "model" json)) "mock-model"))
             (max-steps (or (and json (or (gethash "max_steps" json) (gethash "max-steps" json)))
                            *default-max-steps*))
             (db-path *http-db-path*)
             (workspace-root *http-workspace-root*))
        (librecode-runner.protocol:wake-session session-id
          (lambda ()
            (with-session-drive-loop (session-id max-steps withhold-tools
                                      :db-path db-path
                                      :workspace-root workspace-root)
              (librecode-runner.runner:execute-provider-turn session-id provider model :withhold-tools withhold-tools))))
        (json-response 200 (list :status "woken")))
    (error (c)
      (json-response 400 (list :error (format nil "Error waking session: ~A" c))))))

(defun handle-get-history (session-id env)
  (declare (ignore env))
  (handler-case
      (let ((db librecode-runner.event-store:*db*))
        (let* ((rows (sqlite:execute-to-list db
                       "SELECT id, role, content, created_at FROM session_history WHERE session_id = ? ORDER BY created_at ASC"
                       session-id))
               (history (mapcar (lambda (row)
                                  (let ((ht (make-hash-table :test 'equal)))
                                    (setf (gethash "id" ht) (first row))
                                    (setf (gethash "role" ht) (second row))
                                    (setf (gethash "content" ht) (third row))
                                    (setf (gethash "created_at" ht) (fourth row))
                                    ht))
                                rows)))
          (json-response 200 (coerce history 'vector))))
    (error (c)
      (json-response 400 (list :error (format nil "Error retrieving history: ~A" c))))))

(defun handle-get-stream (session-id env)
  (declare (ignore env))
  (let ((client-mbox (librecode-runner.protocol:make-mailbox :name (format nil "stream-client-~A" session-id))))
    (register-sse-listener session-id client-mbox)
    (lambda (responder)
      (let ((headers '(:content-type "text/event-stream"
                       :cache-control "no-cache"
                       :connection "close")))
        (when (allowed-origin-p *http-origin*)
          (setf headers
                (append headers
                        `(:access-control-allow-origin ,(or *http-origin* "*")
                          :access-control-allow-methods "GET, POST, OPTIONS"
                          :access-control-allow-headers "Content-Type, Authorization, x-requested-with"))))
        (let ((writer (funcall responder (list 200 headers))))
          ;; Immediately write open event as data line to flush headers and prevent client timeouts
          (funcall writer (format nil "data: {\"event\":\"open\"}~%~%"))
          (unwind-protect
               (handler-case
                   (loop
                     (let ((msg (librecode-runner.protocol:receive-message client-mbox :timeout 15)))
                       (cond
                         ((null msg)
                          ;; Send SSE comment/ping to flush the connection and detect client disconnects
                          (funcall writer (format nil ": ping~%~%")))
                         (t
                          (let* ((event-type (car msg))
                                 (event-data (cadr msg))
                                 (json-payload
                                   (cond
                                     ((eq event-type :delta)
                                      (com.inuoe.jzon:stringify (alexandria:plist-hash-table `("event" "delta" "content" ,event-data))))
                                     ((eq event-type :tool-start)
                                      (com.inuoe.jzon:stringify (alexandria:plist-hash-table
                                                                 `("event" "tool_start"
                                                                   "tool_call_id" ,(getf event-data :id)
                                                                   "name" ,(getf event-data :name)
                                                                   "arguments" ,(getf event-data :arguments)))))
                                     ((eq event-type :tool-success)
                                      (com.inuoe.jzon:stringify (alexandria:plist-hash-table
                                                                 `("event" "tool_success"
                                                                   "tool_call_id" ,(getf event-data :id)
                                                                   "result" ,(getf event-data :result)))))
                                     ((eq event-type :tool-error)
                                      (com.inuoe.jzon:stringify (alexandria:plist-hash-table
                                                                 `("event" "tool_error"
                                                                   "tool_call_id" ,(getf event-data :id)
                                                                   "error" ,(getf event-data :error)))))
                                     ((eq event-type :session-complete)
                                      (com.inuoe.jzon:stringify (alexandria:plist-hash-table `("event" "complete"))))
                                     (t
                                      (com.inuoe.jzon:stringify (alexandria:plist-hash-table
                                                                 `("event" ,(symbol-to-json-key event-type)
                                                                   "data" ,event-data))))))
                                 (sse-payload (format nil "data: ~A~%~%" json-payload)))
                            (funcall writer sse-payload)
                            (when (eq event-type :session-complete)
                              (return)))))))
                 (error (c)
                   (declare (ignore c))
                   nil))
            (unregister-sse-listener session-id client-mbox)
            (ignore-errors
             (funcall writer nil :close t))))))))

;; --- Main Router ---

(defun handle-request (method path env)
  (if (eq method :options)
      (let ((headers '(:content-type "application/json")))
        (when (allowed-origin-p *http-origin*)
          (setf headers
                (append headers
                        `(:access-control-allow-origin ,(or *http-origin* "*")
                          :access-control-allow-methods "GET, POST, PUT, DELETE, OPTIONS"
                          :access-control-allow-headers "Content-Type, Authorization, x-requested-with"))))
        (list 200 headers '("")))
      (let* ((raw-parts (split-path path))
             (parts (if (and (consp raw-parts) (string= (first raw-parts) "api"))
                        (rest raw-parts)
                        raw-parts)))
        (cond
          ((and (eq method :post)
                (equal parts '("session")))
           (handle-create-session env))
          ((and (eq method :post)
                (= (length parts) 3)
                (string= (first parts) "session")
                (string= (third parts) "admit"))
           (handle-admit-input (second parts) env))
          ((and (eq method :post)
                (= (length parts) 3)
                (string= (first parts) "session")
                (string= (third parts) "prompt"))
           (handle-prompt-input (second parts) env))
          ((and (eq method :post)
                (= (length parts) 3)
                (string= (first parts) "session")
                (string= (third parts) "promote"))
           (handle-promote-input (second parts) env))
          ((and (eq method :post)
                (= (length parts) 3)
                (string= (first parts) "session")
                (string= (third parts) "wake"))
           (handle-wake-session (second parts) env))
          ((and (eq method :get)
                (= (length parts) 3)
                (string= (first parts) "session")
                (string= (third parts) "history"))
           (handle-get-history (second parts) env))
          ((and (eq method :get)
                (= (length parts) 3)
                (string= (first parts) "session")
                (or (string= (third parts) "stream")
                    (string= (third parts) "event")))
           (handle-get-stream (second parts) env))
          ((and (eq method :get)
                (equal parts '("session")))
           (handle-list-sessions))
          ((and (eq method :get)
                (equal parts '("global" "health")))
           (json-response 200 '(:healthy t :version "1.0.0")))
          ;; TODO: Implement native workspace/IDE configuration routes (e.g. /lsp, /project, /path,
          ;; /provider, /global/config) to support full standalone server deployment.
          ;; Currently stubbed to 200 OK to prevent console exceptions in Vite/Playwright client tests.
          (t
           (json-response 200 '(:status "ok")))))))

(defun make-http-app (&key db-path workspace-root)
  (lambda (env)
    (let* ((method (getf env :request-method))
           (path (getf env :path-info))
           (librecode-runner.event-store:*workspace-root*
             (or workspace-root librecode-runner.event-store:*workspace-root*)))
      (let* ((should-connect (or db-path (null librecode-runner.event-store:*db*)))
             (db (if should-connect
                     (librecode-runner.event-store:connect-db (or db-path "librecode.db"))
                     librecode-runner.event-store:*db*)))
        (unwind-protect
             (let ((librecode-runner.event-store:*db* db)
                   (*http-origin* (getf env :http-origin)))
               (handle-request method path env))
          (when (and should-connect db)
            (sqlite:disconnect db)))))))

;; --- External API ---

(defun start-http-bridge (&key (port 4096) (address "127.0.0.1") db-path workspace-root)
  "Start Clack/Hunchentoot HTTP bridge on specified PORT and ADDRESS."
  (stop-http-bridge)
  (let* ((resolved-db-path (or db-path "librecode.db"))
         (librecode-runner.event-store:*workspace-root*
           (or workspace-root librecode-runner.event-store:*workspace-root*))
         (db (librecode-runner.event-store:connect-db resolved-db-path)))
    (unwind-protect
         (librecode-runner.event-store:init-db db)
      (sqlite:disconnect db)))
  (setf *http-db-path* (or db-path "librecode.db"))
  (setf *http-workspace-root* workspace-root)
  (setf librecode-runner.protocol:*event-broadcast-hook* #'broadcast-sse-event)
  (let ((app (make-http-app :db-path db-path :workspace-root workspace-root)))
    (setf *http-bridge-server*
          (clack:clackup app :port port :address address :server :hunchentoot :use-thread t))))

(defun stop-http-bridge ()
  "Stop HTTP bridge server if running."
  (setf librecode-runner.protocol:*event-broadcast-hook* nil)
  (when *http-bridge-server*
    (clack:stop *http-bridge-server*)
    (setf *http-bridge-server* nil)
    t))
