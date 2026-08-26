;;; -*- Mode: Lisp; Syntax: Common-Lisp; indent-tabs-mode: nil; coding: utf-8; Show-Trailing-Whitespace: t -*-
;;;
;;; resilience-tests.lisp — Resilience and condition/restart recovery tests
;;;

(defpackage #:librecode-test.resilience
  (:use #:cl
        #:fiveam
        #:librecode-runner.runner
        #:librecode-runner.conditions
        #:librecode-runner.tool
        #:librecode-runner.event-store)
  (:export #:resilience-suite))

(in-package #:librecode-test.resilience)

(def-suite resilience-suite
  :description "Suite for condition/restart recovery and freeze-and-handshake tests.")

(in-suite resilience-suite)

(defun get-free-port ()
  "Generate a random port in user range."
  (+ 16000 (random 5000)))

(test test-compact-and-retry
  "Verify that context-overflow triggers compaction and retry."
  (librecode-test.event-store::with-tmp-sandbox (dir)
    (librecode-test.event-store::with-test-db (db dir)
      (let* ((session-id "sess-compact-retry")
             (port (get-free-port))
             (acceptor (make-instance 'hunchentoot:easy-acceptor :port port))
             (req-count 0)
             (dispatcher (lambda (request)
                           (when (equal (hunchentoot:script-name request) "/stream")
                             (lambda ()
                               (setf (hunchentoot:content-type*) "text/event-stream")
                               (incf req-count)
                               (let ((stream (hunchentoot:send-headers)))
                                 (if (= req-count 1)
                                     (write-sequence (flexi-streams:string-to-octets
                                                      (format nil "data: {\"error\": \"context_length_exceeded\"}~%")
                                                      :external-format :utf-8)
                                                     stream)
                                     (progn
                                       (write-sequence (flexi-streams:string-to-octets
                                                        (format nil "data: {\"choices\": [{\"delta\": {\"content\": \"Success!\"}}]}~%")
                                                        :external-format :utf-8)
                                                       stream)
                                       (write-sequence (flexi-streams:string-to-octets
                                                        (format nil "data: [DONE]~%")
                                                        :external-format :utf-8)
                                                       stream)))
                                 (force-output stream)
                                 ""))))))
        (sqlite:execute-non-query db
          "INSERT INTO session_state (session_id, agent_id, version, status, last_updated)
           VALUES (?, ?, 1, 'active', ?)"
          session-id "agent-1" (librecode-runner.event-store::current-timestamp-ms))
        
        ;; Populate history so compaction has enough data
        (dotimes (i 10)
          (let ((msg-id (format nil "msg-pre-~A" i))
                (now (librecode-runner.event-store::current-timestamp-ms)))
            (sqlite:execute-non-query db
              "INSERT INTO session_history (id, session_id, role, content, created_at)
               VALUES (?, ?, 'user', 'some long history message content here', ?)"
              msg-id session-id now)))

        (push dispatcher hunchentoot:*dispatch-table*)
        (unwind-protect
             (progn
               (hunchentoot:start acceptor)
               (let ((librecode-runner.runner::*provider-url* (format nil "http://127.0.0.1:~A/stream" port))
                     (librecode-runner.protocol::*session-mailbox* (librecode-runner.protocol:make-mailbox))
                     (overflow-caught nil))
                 (handler-bind
                     ((context-overflow
                        (lambda (c)
                          (declare (ignore c))
                          (setf overflow-caught t)
                          (invoke-restart 'compact-and-retry))))
                   (execute-provider-turn session-id "mock-provider" "mock-model"))
                 (is-true overflow-caught)
                 (is (= 2 req-count))
                 (let ((content (sqlite:execute-single db "SELECT content FROM session_history WHERE role = 'assistant'")))
                   (is (equal "Success!" content)))))
          (progn
            (hunchentoot:stop acceptor)
            (setf hunchentoot:*dispatch-table* (delete dispatcher hunchentoot:*dispatch-table*))))))))

(test test-backup-failover
  "Verify that provider-error triggers retry-with-backup-provider."
  (librecode-test.event-store::with-tmp-sandbox (dir)
    (librecode-test.event-store::with-test-db (db dir)
      (let* ((session-id "sess-backup-failover")
             (port1 (get-free-port))
             (port2 (get-free-port))
             (acceptor1 (make-instance 'hunchentoot:easy-acceptor :port port1))
             (acceptor2 (make-instance 'hunchentoot:easy-acceptor :port port2))
             (req1-count 0)
             (req2-count 0)
             (dispatcher1 (lambda (request)
                            (when (equal (hunchentoot:script-name request) "/stream1")
                              (lambda ()
                                (setf (hunchentoot:content-type*) "text/event-stream")
                                (incf req1-count)
                                (let ((stream (hunchentoot:send-headers)))
                                  (write-sequence (flexi-streams:string-to-octets
                                                   (format nil "data: {\"error\": \"Internal server error\"}~%")
                                                   :external-format :utf-8)
                                                  stream)
                                  (force-output stream)
                                  "")))))
             (dispatcher2 (lambda (request)
                            (when (equal (hunchentoot:script-name request) "/stream2/chat/completions")
                              (lambda ()
                                (setf (hunchentoot:content-type*) "text/event-stream")
                                (incf req2-count)
                                (let ((stream (hunchentoot:send-headers)))
                                  (write-sequence (flexi-streams:string-to-octets
                                                   (format nil "data: {\"choices\": [{\"delta\": {\"content\": \"Backup Success!\"}}]}~%")
                                                   :external-format :utf-8)
                                                  stream)
                                  (write-sequence (flexi-streams:string-to-octets
                                                   (format nil "data: [DONE]~%")
                                                   :external-format :utf-8)
                                                  stream)
                                  (force-output stream)
                                  ""))))))
        (sqlite:execute-non-query db
          "INSERT INTO session_state (session_id, agent_id, version, status, last_updated)
           VALUES (?, ?, 1, 'active', ?)"
          session-id "agent-1" (librecode-runner.event-store::current-timestamp-ms))
        ;; RETRY-WITH-BACKUP-PROVIDER's no-argument default now resolves from
        ;; the session's own configured backup URL, not a hardcoded global --
        ;; so the session must configure one explicitly.
        (librecode-runner.provider:configure-session
         session-id
         :backup-url (format nil "http://127.0.0.1:~A/stream2" port2))
        (push dispatcher1 hunchentoot:*dispatch-table*)
        (push dispatcher2 hunchentoot:*dispatch-table*)
        (unwind-protect
             (progn
               (hunchentoot:start acceptor1)
               (hunchentoot:start acceptor2)
               (let ((librecode-runner.runner::*provider-url* (format nil "http://127.0.0.1:~A/stream1" port1))
                     (librecode-runner.protocol::*session-mailbox* (librecode-runner.protocol:make-mailbox))
                     (provider-error-caught nil))
                 (handler-bind
                     ((provider-error
                        (lambda (c)
                          (declare (ignore c))
                          (setf provider-error-caught t)
                          (invoke-restart 'retry-with-backup-provider))))
                   (execute-provider-turn session-id "mock-provider" "mock-model"))
                 (is-true provider-error-caught)
                 (is (= 1 req1-count))
                 (is (= 1 req2-count))
                 (let ((content (sqlite:execute-single db "SELECT content FROM session_history WHERE role = 'assistant'")))
                   (is (equal "Backup Success!" content)))))
          (progn
            (hunchentoot:stop acceptor1)
            (hunchentoot:stop acceptor2)
            (setf hunchentoot:*dispatch-table* (delete dispatcher1 hunchentoot:*dispatch-table*))
            (setf hunchentoot:*dispatch-table* (delete dispatcher2 hunchentoot:*dispatch-table*))))))))

(test test-no-unwind-handshake
  "Verify that a worker serious-condition is resolved on its own stack via handshake restarts."
  (librecode-test.event-store::with-tmp-sandbox (dir)
    (librecode-test.event-store::with-test-db (db dir)
      (let* ((session-id "sess-no-unwind")
             (port (get-free-port))
             (acceptor (make-instance 'hunchentoot:easy-acceptor :port port))
             (test-registry (make-instance 'tool-registry))
             (mock-tool (make-instance 'tool
                                       :name "mock_failing_tool"
                                       :description "Tool that fails to verify stack state in restart"
                                       :parameters nil
                                       :capabilities nil
                                       :handler (lambda (args)
                                                  (declare (ignore args))
                                                  (let ((*worker-marker* :active))
                                                    (error 'provider-error :message "Mock tool error")))))
             (dispatcher (lambda (request)
                           (when (equal (hunchentoot:script-name request) "/stream")
                             (lambda ()
                               (setf (hunchentoot:content-type*) "text/event-stream")
                               (let ((stream (hunchentoot:send-headers))
                                     (tool-call-payload "{\"id\": \"call-tool-123\", \"type\": \"function\", \"function\": {\"name\": \"mock_failing_tool\", \"arguments\": \"{}\"}}"))
                                 (write-sequence (flexi-streams:string-to-octets
                                                  (format nil "data: {\"choices\": [{\"delta\": {\"tool_calls\": [~A]}}]}~%" tool-call-payload)
                                                  :external-format :utf-8)
                                                 stream)
                                 (write-sequence (flexi-streams:string-to-octets
                                                  (format nil "data: [DONE]~%")
                                                  :external-format :utf-8)
                                                 stream)
                                 (force-output stream)
                                 ""))))))
        (register-tool test-registry mock-tool)
        (sqlite:execute-non-query db
          "INSERT INTO session_state (session_id, agent_id, version, status, last_updated)
           VALUES (?, ?, 1, 'active', ?)"
          session-id "agent-1" (librecode-runner.event-store::current-timestamp-ms))
        
        (sqlite:execute-non-query db
          "INSERT INTO permission_saved (project_id, action, resource, effect, timestamp)
           VALUES ('default', 'execute_tool', 'mock_failing_tool', 'allow', 123456)")

        (push dispatcher hunchentoot:*dispatch-table*)
        (unwind-protect
             (progn
               (hunchentoot:start acceptor)
               (let ((librecode-runner.runner::*provider-url* (format nil "http://127.0.0.1:~A/stream" port))
                     (librecode-runner.runner::*tool-registry* test-registry)
                     (librecode-runner.protocol::*session-mailbox* (librecode-runner.protocol:make-mailbox))
                     (librecode-runner.protocol:*session-supervised-p* t)
                     (worker-error-caught nil))
                 (setf librecode-runner.runner::*last-skip-preserved-stack-p* nil)
                 (handler-bind
                     ((provider-error
                        (lambda (c)
                          (declare (ignore c))
                          (setf worker-error-caught t)
                          (invoke-restart 'skip-and-continue))))
                   (execute-provider-turn session-id "mock-provider" "mock-model"))
                 (is-true worker-error-caught)
                 ;; The tool-visible result carries no test-fixture scaffolding...
                 (let ((content (sqlite:execute-single db "SELECT content FROM session_history WHERE role = 'tool'")))
                   (is (equal "Warning: Tool execution skipped." content)))
                 ;; ...but *worker-marker*'s value at the restart's invocation site still
                 ;; proves the worker's stack was not unwound before skip-and-continue ran.
                 (is-true librecode-runner.runner::*last-skip-preserved-stack-p*)))
          (progn
            (hunchentoot:stop acceptor)
            (setf hunchentoot:*dispatch-table* (delete dispatcher hunchentoot:*dispatch-table*))))))))

(test test-worker-retry-tool
  "Verify that a worker serious-condition can be retried and successfully completes."
  (librecode-test.event-store::with-tmp-sandbox (dir)
    (librecode-test.event-store::with-test-db (db dir)
      (let* ((session-id "sess-worker-retry")
             (port (get-free-port))
             (acceptor (make-instance 'hunchentoot:easy-acceptor :port port))
             (test-registry (make-instance 'tool-registry))
             (call-count 0)
             (mock-tool (make-instance 'tool
                                       :name "mock_retryable_tool"
                                       :description "Tool that succeeds on second call"
                                       :parameters nil
                                       :capabilities nil
                                       :handler (lambda (args)
                                                  (declare (ignore args))
                                                  (incf call-count)
                                                  (if (= call-count 1)
                                                      (error 'provider-error :message "Mock tool error")
                                                      "Success on retry!"))))
             (dispatcher (lambda (request)
                           (when (equal (hunchentoot:script-name request) "/stream")
                             (lambda ()
                               (setf (hunchentoot:content-type*) "text/event-stream")
                               (let ((stream (hunchentoot:send-headers))
                                     (tool-call-payload "{\"id\": \"call-tool-456\", \"type\": \"function\", \"function\": {\"name\": \"mock_retryable_tool\", \"arguments\": \"{}\"}}"))
                                 (write-sequence (flexi-streams:string-to-octets
                                                  (format nil "data: {\"choices\": [{\"delta\": {\"tool_calls\": [~A]}}]}~%" tool-call-payload)
                                                  :external-format :utf-8)
                                                 stream)
                                 (write-sequence (flexi-streams:string-to-octets
                                                  (format nil "data: [DONE]~%")
                                                  :external-format :utf-8)
                                                 stream)
                                 (force-output stream)
                                 ""))))))
        (register-tool test-registry mock-tool)
        (sqlite:execute-non-query db
          "INSERT INTO session_state (session_id, agent_id, version, status, last_updated)
           VALUES (?, ?, 1, 'active', ?)"
          session-id "agent-1" (librecode-runner.event-store::current-timestamp-ms))
        
        (sqlite:execute-non-query db
          "INSERT INTO permission_saved (project_id, action, resource, effect, timestamp)
           VALUES ('default', 'execute_tool', 'mock_retryable_tool', 'allow', 123456)")

        (push dispatcher hunchentoot:*dispatch-table*)
        (unwind-protect
             (progn
               (hunchentoot:start acceptor)
               (let ((librecode-runner.runner::*provider-url* (format nil "http://127.0.0.1:~A/stream" port))
                     (librecode-runner.runner::*tool-registry* test-registry)
                     (librecode-runner.protocol::*session-mailbox* (librecode-runner.protocol:make-mailbox))
                     (librecode-runner.protocol:*session-supervised-p* t)
                     (worker-error-caught nil))
                 (handler-bind
                     ((provider-error
                        (lambda (c)
                          (declare (ignore c))
                          (setf worker-error-caught t)
                          (invoke-restart 'retry-tool))))
                   (execute-provider-turn session-id "mock-provider" "mock-model"))
                 (is-true worker-error-caught)
                 (is (= 2 call-count))
                 (let ((content (sqlite:execute-single db "SELECT content FROM session_history WHERE role = 'tool'")))
                   (is (equal "Success on retry!" content)))))
          (progn
            (hunchentoot:stop acceptor)
            (setf hunchentoot:*dispatch-table* (delete dispatcher hunchentoot:*dispatch-table*))))))))

(test test-tool-error-continues-session
  "Verify that an ordinary tool handler error settles as a role:tool error result
and the turn continues -- rather than propagating out of execute-provider-turn and
ending the session. No supervisor handler-bind wraps this call: this is the DEFAULT,
unsupervised path."
  (librecode-test.event-store::with-tmp-sandbox (dir)
    (librecode-test.event-store::with-test-db (db dir)
      (let* ((session-id "sess-tool-error-continue")
             (port (get-free-port))
             (acceptor (make-instance 'hunchentoot:easy-acceptor :port port))
             (test-registry (make-instance 'tool-registry))
             (mock-tool (make-instance 'tool
                                       :name "mock_erroring_tool"
                                       :description "Tool that always errors"
                                       :parameters nil
                                       :capabilities nil
                                       :handler (lambda (args)
                                                  (declare (ignore args))
                                                  (error "boom: deliberate tool failure"))))
             (dispatcher (lambda (request)
                           (when (equal (hunchentoot:script-name request) "/stream")
                             (lambda ()
                               (setf (hunchentoot:content-type*) "text/event-stream")
                               (let ((stream (hunchentoot:send-headers))
                                     (tool-call-payload "{\"id\": \"call-tool-err-1\", \"type\": \"function\", \"function\": {\"name\": \"mock_erroring_tool\", \"arguments\": \"{}\"}}"))
                                 (write-sequence (flexi-streams:string-to-octets
                                                  (format nil "data: {\"choices\": [{\"delta\": {\"tool_calls\": [~A]}}]}~%" tool-call-payload)
                                                  :external-format :utf-8)
                                                 stream)
                                 (write-sequence (flexi-streams:string-to-octets
                                                  (format nil "data: [DONE]~%")
                                                  :external-format :utf-8)
                                                 stream)
                                 (force-output stream)
                                 ""))))))
        (register-tool test-registry mock-tool)
        (sqlite:execute-non-query db
          "INSERT INTO session_state (session_id, agent_id, version, status, last_updated)
           VALUES (?, ?, 1, 'active', ?)"
          session-id "agent-1" (librecode-runner.event-store::current-timestamp-ms))
        (sqlite:execute-non-query db
          "INSERT INTO permission_saved (project_id, action, resource, effect, timestamp)
           VALUES ('default', 'execute_tool', 'mock_erroring_tool', 'allow', 123456)")
        (push dispatcher hunchentoot:*dispatch-table*)
        (unwind-protect
             (progn
               (hunchentoot:start acceptor)
               (let ((librecode-runner.runner::*provider-url* (format nil "http://127.0.0.1:~A/stream" port))
                     (librecode-runner.runner::*tool-registry* test-registry)
                     (librecode-runner.protocol::*session-mailbox* (librecode-runner.protocol:make-mailbox)))
                 ;; No handler-bind wraps this call -- proves the default unsupervised path.
                 (let ((continuation-result (execute-provider-turn session-id "mock-provider" "mock-model")))
                   (is (eq t continuation-result)))
                 (let ((content (sqlite:execute-single db "SELECT content FROM session_history WHERE role = 'tool'")))
                   (is (not (null content)))
                   (is (search "boom: deliberate tool failure" content))
                   (is (not (search "Marker active" content))))))
          (progn
            (hunchentoot:stop acceptor)
            (setf hunchentoot:*dispatch-table* (delete dispatcher hunchentoot:*dispatch-table*))))))))

(test test-tool-timeout-unsupervised-continues-session
  "Verify that a tool call given NO explicit :timeout argument is still bounded
by *default-tool-timeout* on the live path -- driving the real pipeline
execute-provider-turn -> execute-parallel-tools -> run-tool-worker, not just
execute-tool-async in isolation -- and settles as a role:tool tool-timeout
error while the (default, unsupervised) session continues, rather than hanging
forever. This is the exact gap named F19: only bash, and only when the model
supplied its own :timeout, was ever bounded before this fix."
  (librecode-test.event-store::with-tmp-sandbox (dir)
    (librecode-test.event-store::with-test-db (db dir)
      (let* ((session-id "sess-tool-timeout-unsupervised")
             (port (get-free-port))
             (acceptor (make-instance 'hunchentoot:easy-acceptor :port port))
             (test-registry (make-instance 'tool-registry))
             (mock-tool (make-instance 'tool
                                       :name "mock_slow_tool"
                                       :description "Tool that sleeps far past the test's bounded default timeout"
                                       :parameters nil
                                       :capabilities nil
                                       :handler (lambda (args)
                                                  (declare (ignore args))
                                                  (sleep 5)
                                                  "should never settle -- timeout must win the race")))
             (dispatcher (lambda (request)
                           (when (equal (hunchentoot:script-name request) "/stream")
                             (lambda ()
                               (setf (hunchentoot:content-type*) "text/event-stream")
                               (let ((stream (hunchentoot:send-headers))
                                     ;; No :timeout key in the tool-call arguments -- the
                                     ;; default-floor path is what this test exercises.
                                     (tool-call-payload "{\"id\": \"call-slow-1\", \"type\": \"function\", \"function\": {\"name\": \"mock_slow_tool\", \"arguments\": \"{}\"}}"))
                                 (write-sequence (flexi-streams:string-to-octets
                                                  (format nil "data: {\"choices\": [{\"delta\": {\"tool_calls\": [~A]}}]}~%" tool-call-payload)
                                                  :external-format :utf-8)
                                                 stream)
                                 (write-sequence (flexi-streams:string-to-octets
                                                  (format nil "data: [DONE]~%")
                                                  :external-format :utf-8)
                                                 stream)
                                 (force-output stream)
                                 ""))))))
        (register-tool test-registry mock-tool)
        (sqlite:execute-non-query db
          "INSERT INTO session_state (session_id, agent_id, version, status, last_updated)
           VALUES (?, ?, 1, 'active', ?)"
          session-id "agent-1" (librecode-runner.event-store::current-timestamp-ms))
        (sqlite:execute-non-query db
          "INSERT INTO permission_saved (project_id, action, resource, effect, timestamp)
           VALUES ('default', 'execute_tool', 'mock_slow_tool', 'allow', 123456)")
        (push dispatcher hunchentoot:*dispatch-table*)
        (unwind-protect
             (progn
               (hunchentoot:start acceptor)
               (let ((librecode-runner.runner::*provider-url* (format nil "http://127.0.0.1:~A/stream" port))
                     (librecode-runner.runner::*tool-registry* test-registry)
                     (librecode-runner.protocol::*session-mailbox* (librecode-runner.protocol:make-mailbox))
                     ;; Mutate the global default (not a dynamic LET) -- RUN-TOOL-WORKER
                     ;; executes in a spawned thread that does not inherit this test
                     ;; thread's dynamic bindings, only the special var's global value.
                     (saved-default librecode-runner.tool:*default-tool-timeout*))
                 (unwind-protect
                      (progn
                        (setf librecode-runner.tool:*default-tool-timeout* 0.3)
                        (let ((continuation-result (execute-provider-turn session-id "mock-provider" "mock-model")))
                          (is (eq t continuation-result)))
                        (let ((content (sqlite:execute-single db "SELECT content FROM session_history WHERE role = 'tool'")))
                          (is (not (null content)))
                          (is (search "Tool Timeout" content))
                          (is (search "mock_slow_tool" content))))
                   (setf librecode-runner.tool:*default-tool-timeout* saved-default))))
          (progn
            (hunchentoot:stop acceptor)
            (setf hunchentoot:*dispatch-table* (delete dispatcher hunchentoot:*dispatch-table*))))))))

(test test-supervised-hung-lisp-handler-preserves-stack
  "The supervised branch bounds a hung tool call via SB-EXT:WITH-TIMEOUT rather
than EXECUTE-TOOL-ASYNC (which was tried and reverted for this branch -- see
TEST-NO-UNWIND-HANDSHAKE's original justification). This proves the
replacement mechanism holds the SAME guarantee: a genuinely-hung (infinite
loop, no exit condition) pure-Lisp handler is (a) caught by the timeout, (b)
relayed through the failure-relay handshake so a live supervisor can
skip-and-continue, and (c) *WORKER-MARKER*, bound inside the hung handler, is
still visible at the restart's invocation site -- proving the stack was not
unwound before the handshake ran, the same standard TEST-NO-UNWIND-HANDSHAKE
holds itself to. A bounded SLEEP would not prove this: only an actual (LOOP)
with no exit forces the interrupt-in-place mechanism to do real work."
  (librecode-test.event-store::with-tmp-sandbox (dir)
    (librecode-test.event-store::with-test-db (db dir)
      (let* ((session-id "sess-supervised-hang-lisp")
             (port (get-free-port))
             (acceptor (make-instance 'hunchentoot:easy-acceptor :port port))
             (test-registry (make-instance 'tool-registry))
             (mock-tool (make-instance 'tool
                                       :name "mock_hanging_tool"
                                       :description "Tool that hangs forever in pure Lisp, never returns"
                                       :parameters nil
                                       :capabilities nil
                                       :handler (lambda (args)
                                                  (declare (ignore args))
                                                  (let ((*worker-marker* :active))
                                                    (loop)))))
             (dispatcher (lambda (request)
                           (when (equal (hunchentoot:script-name request) "/stream")
                             (lambda ()
                               (setf (hunchentoot:content-type*) "text/event-stream")
                               (let ((stream (hunchentoot:send-headers))
                                     (tool-call-payload "{\"id\": \"call-hang-1\", \"type\": \"function\", \"function\": {\"name\": \"mock_hanging_tool\", \"arguments\": \"{}\"}}"))
                                 (write-sequence (flexi-streams:string-to-octets
                                                  (format nil "data: {\"choices\": [{\"delta\": {\"tool_calls\": [~A]}}]}~%" tool-call-payload)
                                                  :external-format :utf-8)
                                                 stream)
                                 (write-sequence (flexi-streams:string-to-octets
                                                  (format nil "data: [DONE]~%")
                                                  :external-format :utf-8)
                                                 stream)
                                 (force-output stream)
                                 ""))))))
        (register-tool test-registry mock-tool)
        (sqlite:execute-non-query db
          "INSERT INTO session_state (session_id, agent_id, version, status, last_updated)
           VALUES (?, ?, 1, 'active', ?)"
          session-id "agent-1" (librecode-runner.event-store::current-timestamp-ms))
        (sqlite:execute-non-query db
          "INSERT INTO permission_saved (project_id, action, resource, effect, timestamp)
           VALUES ('default', 'execute_tool', 'mock_hanging_tool', 'allow', 123456)")
        (push dispatcher hunchentoot:*dispatch-table*)
        (unwind-protect
             (progn
               (hunchentoot:start acceptor)
               (let ((librecode-runner.runner::*provider-url* (format nil "http://127.0.0.1:~A/stream" port))
                     (librecode-runner.runner::*tool-registry* test-registry)
                     (librecode-runner.protocol::*session-mailbox* (librecode-runner.protocol:make-mailbox))
                     (librecode-runner.protocol:*session-supervised-p* t)
                     ;; Mutate the global default (not a dynamic LET) -- RUN-TOOL-WORKER
                     ;; executes in a spawned thread that does not inherit this test
                     ;; thread's dynamic bindings, only the special var's global value.
                     (saved-default librecode-runner.tool:*default-tool-timeout*)
                     (worker-error-caught nil))
                 (setf librecode-runner.runner::*last-skip-preserved-stack-p* nil)
                 (unwind-protect
                      (progn
                        (setf librecode-runner.tool:*default-tool-timeout* 0.3)
                        (handler-bind
                            ((tool-timeout
                               (lambda (c)
                                 (declare (ignore c))
                                 (setf worker-error-caught t)
                                 (invoke-restart 'skip-and-continue))))
                          (execute-provider-turn session-id "mock-provider" "mock-model")))
                   (setf librecode-runner.tool:*default-tool-timeout* saved-default))
                 (is-true worker-error-caught)
                 (let ((content (sqlite:execute-single db "SELECT content FROM session_history WHERE role = 'tool'")))
                   (is (equal "Warning: Tool execution skipped." content)))
                 ;; ...and *worker-marker*'s value at the restart's invocation site still
                 ;; proves the hung handler's stack was not unwound before skip-and-continue ran.
                 (is-true librecode-runner.runner::*last-skip-preserved-stack-p*)))
          (progn
            (hunchentoot:stop acceptor)
            (setf hunchentoot:*dispatch-table* (delete dispatcher hunchentoot:*dispatch-table*))))))))

(test test-supervised-subprocess-hang-cooperatively-terminated
  "A hung SUBPROCESS-based tool call (bash, given no :timeout of its own, so it
relies entirely on the supervised branch's outer bound) in supervised mode
must be cooperatively terminated via *ACTIVE-SUBPROCESSES* when the timeout
fires -- never a raw thread kill (I4). Drives the real 'bash' tool registered
by REGISTER-BUILTIN-TOOLS, through the full execute-provider-turn ->
execute-parallel-tools -> run-tool-worker pipeline, and proves actual OS-level
termination via a pid file + `kill -0`, not just a Lisp-level condition."
  (librecode-test.event-store::with-tmp-sandbox (dir)
    (librecode-test.event-store::with-test-db (db dir)
      (let* ((session-id "sess-supervised-hang-subprocess")
             (port (get-free-port))
             (acceptor (make-instance 'hunchentoot:easy-acceptor :port port))
             (pid-file (merge-pathnames "pid_supervised_hang.txt" (uiop:ensure-directory-pathname dir)))
             (cmd (format nil "echo $$ > ~A; sleep 100" (namestring pid-file)))
             (dispatcher (lambda (request)
                           (when (equal (hunchentoot:script-name request) "/stream")
                             (lambda ()
                               (setf (hunchentoot:content-type*) "text/event-stream")
                               (let* ((stream (hunchentoot:send-headers))
                                      ;; Deliberately no "timeout" key -- handle-bash's OWN
                                      ;; internal deadline path must not engage; only the
                                      ;; supervised branch's outer bound + registry may.
                                      ;; Built via jzon (not hand-escaped strings) so the
                                      ;; double JSON-nesting (arguments is itself a
                                      ;; JSON-encoded string) is correct by construction.
                                      (arguments-json (com.inuoe.jzon:stringify
                                                        (alexandria:plist-hash-table
                                                         (list "command" cmd) :test 'equal)))
                                      (tool-call-payload
                                        (com.inuoe.jzon:stringify
                                         (alexandria:plist-hash-table
                                          (list "id" "call-bash-hang-1"
                                                "type" "function"
                                                "function" (alexandria:plist-hash-table
                                                            (list "name" "bash"
                                                                  "arguments" arguments-json)
                                                            :test 'equal))
                                          :test 'equal))))
                                 (write-sequence (flexi-streams:string-to-octets
                                                  (format nil "data: {\"choices\": [{\"delta\": {\"tool_calls\": [~A]}}]}~%" tool-call-payload)
                                                  :external-format :utf-8)
                                                 stream)
                                 (write-sequence (flexi-streams:string-to-octets
                                                  (format nil "data: [DONE]~%")
                                                  :external-format :utf-8)
                                                 stream)
                                 (force-output stream)
                                 ""))))))
        (sqlite:execute-non-query db
          "INSERT INTO session_state (session_id, agent_id, version, status, last_updated)
           VALUES (?, ?, 1, 'active', ?)"
          session-id "agent-1" (librecode-runner.event-store::current-timestamp-ms))
        (sqlite:execute-non-query db
          "INSERT INTO permission_saved (project_id, action, resource, effect, timestamp)
           VALUES ('default', 'execute_tool', 'bash', 'allow', 123456)")
        (push dispatcher hunchentoot:*dispatch-table*)
        (unwind-protect
             (progn
               (hunchentoot:start acceptor)
               (let ((librecode-runner.runner::*provider-url* (format nil "http://127.0.0.1:~A/stream" port))
                     (librecode-runner.protocol::*session-mailbox* (librecode-runner.protocol:make-mailbox))
                     (librecode-runner.protocol:*session-supervised-p* t)
                     ;; Mutate the global default (not a dynamic LET) -- RUN-TOOL-WORKER
                     ;; executes in a spawned thread that does not inherit this test
                     ;; thread's dynamic bindings, only the special var's global value.
                     (saved-default librecode-runner.tool:*default-tool-timeout*)
                     (worker-error-caught nil))
                 (unwind-protect
                      (progn
                        (setf librecode-runner.tool:*default-tool-timeout* 0.3)
                        (handler-bind
                            ((tool-timeout
                               (lambda (c)
                                 (declare (ignore c))
                                 (setf worker-error-caught t)
                                 (invoke-restart 'skip-and-continue))))
                          (execute-provider-turn session-id "mock-provider" "mock-model")))
                   (setf librecode-runner.tool:*default-tool-timeout* saved-default))
                 (is-true worker-error-caught)
                 (let ((content (sqlite:execute-single db "SELECT content FROM session_history WHERE role = 'tool'")))
                   (is (equal "Warning: Tool execution skipped." content)))
                 ;; Give the cooperative-cancellation cleanup a moment to run, then prove
                 ;; the subprocess is actually dead at the OS level -- no orphan, no raw kill.
                 (sleep 0.5)
                 (is-true (probe-file pid-file))
                 (let ((pid-str (string-trim '(#\Space #\Newline #\Return)
                                             (uiop:read-file-string pid-file))))
                   (multiple-value-bind (out err exit-code)
                       (uiop:run-program (list "kill" "-0" pid-str) :ignore-error-status t)
                     (declare (ignore out err))
                     (is (not (= 0 exit-code))
                         "subprocess launched by the hung bash call is still alive -- cooperative termination did not run.")))))
          (progn
            (hunchentoot:stop acceptor)
            (setf hunchentoot:*dispatch-table* (delete dispatcher hunchentoot:*dispatch-table*))))))))

(test test-tool-malformed-json-args-validation-error
  "Malformed tool-argument JSON must yield a validation-error tool result -- the
handler must never be invoked with silently-nil args in its place."
  (librecode-test.event-store::with-tmp-sandbox (dir)
    (librecode-test.event-store::with-test-db (db dir)
      (let* ((session-id "sess-tool-malformed-json")
             (port (get-free-port))
             (acceptor (make-instance 'hunchentoot:easy-acceptor :port port))
             (test-registry (make-instance 'tool-registry))
             (handler-invoked-p nil)
             (mock-tool (make-instance 'tool
                                       :name "mock_json_tool"
                                       :description "Tool that records whether it was invoked"
                                       :parameters nil
                                       :capabilities nil
                                       :handler (lambda (args)
                                                  (declare (ignore args))
                                                  (setf handler-invoked-p t)
                                                  "should not run")))
             (dispatcher (lambda (request)
                           (when (equal (hunchentoot:script-name request) "/stream")
                             (lambda ()
                               (setf (hunchentoot:content-type*) "text/event-stream")
                               ;; Deliberately malformed JSON in the arguments string.
                               (let ((stream (hunchentoot:send-headers))
                                     (tool-call-payload "{\"id\": \"call-tool-json-1\", \"type\": \"function\", \"function\": {\"name\": \"mock_json_tool\", \"arguments\": \"{not valid json\"}}"))
                                 (write-sequence (flexi-streams:string-to-octets
                                                  (format nil "data: {\"choices\": [{\"delta\": {\"tool_calls\": [~A]}}]}~%" tool-call-payload)
                                                  :external-format :utf-8)
                                                 stream)
                                 (write-sequence (flexi-streams:string-to-octets
                                                  (format nil "data: [DONE]~%")
                                                  :external-format :utf-8)
                                                 stream)
                                 (force-output stream)
                                 ""))))))
        (register-tool test-registry mock-tool)
        (sqlite:execute-non-query db
          "INSERT INTO session_state (session_id, agent_id, version, status, last_updated)
           VALUES (?, ?, 1, 'active', ?)"
          session-id "agent-1" (librecode-runner.event-store::current-timestamp-ms))
        (sqlite:execute-non-query db
          "INSERT INTO permission_saved (project_id, action, resource, effect, timestamp)
           VALUES ('default', 'execute_tool', 'mock_json_tool', 'allow', 123456)")
        (push dispatcher hunchentoot:*dispatch-table*)
        (unwind-protect
             (progn
               (hunchentoot:start acceptor)
               (let ((librecode-runner.runner::*provider-url* (format nil "http://127.0.0.1:~A/stream" port))
                     (librecode-runner.runner::*tool-registry* test-registry)
                     (librecode-runner.protocol::*session-mailbox* (librecode-runner.protocol:make-mailbox)))
                 (let ((continuation-result (execute-provider-turn session-id "mock-provider" "mock-model")))
                   (is (eq t continuation-result)))
                 (is-false handler-invoked-p)
                 (let ((content (sqlite:execute-single db "SELECT content FROM session_history WHERE role = 'tool'")))
                   (is (not (null content)))
                   (is (search "Error" content)))))
          (progn
            (hunchentoot:stop acceptor)
            (setf hunchentoot:*dispatch-table* (delete dispatcher hunchentoot:*dispatch-table*))))))))

(test test-tool-schema-invalid-args-validation-error
  "Schema-invalid arguments (missing a required field) on the live tool-execution
path must yield a validation-error tool result without invoking the handler --
closing the gap where the live path bypasses validate-arguments entirely."
  (librecode-test.event-store::with-tmp-sandbox (dir)
    (librecode-test.event-store::with-test-db (db dir)
      (let* ((session-id "sess-tool-schema-invalid")
             (port (get-free-port))
             (acceptor (make-instance 'hunchentoot:easy-acceptor :port port))
             (test-registry (make-instance 'tool-registry))
             (handler-invoked-p nil)
             (mock-tool (make-instance 'tool
                                       :name "mock_schema_tool"
                                       :description "Tool requiring a path argument"
                                       :parameters '(:type "object"
                                                     :properties (:path (:type "string"))
                                                     :required #(:path))
                                       :capabilities nil
                                       :handler (lambda (args)
                                                  (declare (ignore args))
                                                  (setf handler-invoked-p t)
                                                  "should not run")))
             (dispatcher (lambda (request)
                           (when (equal (hunchentoot:script-name request) "/stream")
                             (lambda ()
                               (setf (hunchentoot:content-type*) "text/event-stream")
                               ;; Well-formed JSON, but missing the required "path" field.
                               (let ((stream (hunchentoot:send-headers))
                                     (tool-call-payload "{\"id\": \"call-tool-schema-1\", \"type\": \"function\", \"function\": {\"name\": \"mock_schema_tool\", \"arguments\": \"{}\"}}"))
                                 (write-sequence (flexi-streams:string-to-octets
                                                  (format nil "data: {\"choices\": [{\"delta\": {\"tool_calls\": [~A]}}]}~%" tool-call-payload)
                                                  :external-format :utf-8)
                                                 stream)
                                 (write-sequence (flexi-streams:string-to-octets
                                                  (format nil "data: [DONE]~%")
                                                  :external-format :utf-8)
                                                 stream)
                                 (force-output stream)
                                 ""))))))
        (register-tool test-registry mock-tool)
        (sqlite:execute-non-query db
          "INSERT INTO session_state (session_id, agent_id, version, status, last_updated)
           VALUES (?, ?, 1, 'active', ?)"
          session-id "agent-1" (librecode-runner.event-store::current-timestamp-ms))
        (sqlite:execute-non-query db
          "INSERT INTO permission_saved (project_id, action, resource, effect, timestamp)
           VALUES ('default', 'execute_tool', 'mock_schema_tool', 'allow', 123456)")
        (push dispatcher hunchentoot:*dispatch-table*)
        (unwind-protect
             (progn
               (hunchentoot:start acceptor)
               (let ((librecode-runner.runner::*provider-url* (format nil "http://127.0.0.1:~A/stream" port))
                     (librecode-runner.runner::*tool-registry* test-registry)
                     (librecode-runner.protocol::*session-mailbox* (librecode-runner.protocol:make-mailbox)))
                 (let ((continuation-result (execute-provider-turn session-id "mock-provider" "mock-model")))
                   (is (eq t continuation-result)))
                 (is-false handler-invoked-p)
                 (let ((content (sqlite:execute-single db "SELECT content FROM session_history WHERE role = 'tool'")))
                   (is (not (null content)))
                   (is (search "Error" content)))))
          (progn
            (hunchentoot:stop acceptor)
            (setf hunchentoot:*dispatch-table* (delete dispatcher hunchentoot:*dispatch-table*))))))))

(defvar *test-worker-thread* nil)

(test test-worker-handshake-abort
  "Verify that if the coordinator aborts during a worker error handshake, the worker exits immediately."
  (librecode-test.event-store::with-tmp-sandbox (dir)
    (librecode-test.event-store::with-test-db (db dir)
      (let* ((session-id "sess-worker-abort")
             (port (get-free-port))
             (acceptor (make-instance 'hunchentoot:easy-acceptor :port port))
             (test-registry (make-instance 'tool-registry))
             (mock-tool (make-instance 'tool
                                       :name "mock_abort_tool"
                                       :description "Tool that triggers handshake and waits for abort"
                                       :parameters nil
                                       :capabilities nil
                                       :handler (lambda (args)
                                                  (declare (ignore args))
                                                  (setf *test-worker-thread* (bt:current-thread))
                                                  (error 'provider-error :message "Mock tool error"))))
             (dispatcher (lambda (request)
                           (when (equal (hunchentoot:script-name request) "/stream")
                             (lambda ()
                               (setf (hunchentoot:content-type*) "text/event-stream")
                               (let ((stream (hunchentoot:send-headers))
                                     (tool-call-payload "{\"id\": \"call-tool-789\", \"type\": \"function\", \"function\": {\"name\": \"mock_abort_tool\", \"arguments\": \"{}\"}}"))
                                 (write-sequence (flexi-streams:string-to-octets
                                                  (format nil "data: {\"choices\": [{\"delta\": {\"tool_calls\": [~A]}}]}~%" tool-call-payload)
                                                  :external-format :utf-8)
                                                 stream)
                                 (write-sequence (flexi-streams:string-to-octets
                                                  (format nil "data: [DONE]~%")
                                                  :external-format :utf-8)
                                                 stream)
                                 (force-output stream)
                                 ""))))))
        (register-tool test-registry mock-tool)
        (sqlite:execute-non-query db
          "INSERT INTO session_state (session_id, agent_id, version, status, last_updated)
           VALUES (?, ?, 1, 'active', ?)"
          session-id "agent-1" (librecode-runner.event-store::current-timestamp-ms))
        
        (sqlite:execute-non-query db
          "INSERT INTO permission_saved (project_id, action, resource, effect, timestamp)
           VALUES ('default', 'execute_tool', 'mock_abort_tool', 'allow', 123456)")

        (push dispatcher hunchentoot:*dispatch-table*)
        (setf *test-worker-thread* nil)
        (unwind-protect
             (progn
               (hunchentoot:start acceptor)
               (let ((librecode-runner.runner::*provider-url* (format nil "http://127.0.0.1:~A/stream" port))
                     (librecode-runner.runner::*tool-registry* test-registry)
                     (librecode-runner.protocol::*session-mailbox* (librecode-runner.protocol:make-mailbox))
                     (librecode-runner.protocol:*session-supervised-p* t)
                     (aborted nil))
                 (catch 'abort-tag
                   (handler-bind
                       ((provider-error
                          (lambda (c)
                            (declare (ignore c))
                            (setf aborted t)
                            (throw 'abort-tag :aborted))))
                     (execute-provider-turn session-id "mock-provider" "mock-model")))
                 (is-true aborted)
                 ;; Wait a small amount of time for cleanup to finish
                 (sleep 0.1)
                 ;; Verify the worker thread was unregistered and has exited cleanly
                 (is (not (null *test-worker-thread*)))
                 (is (not (bt:thread-alive-p *test-worker-thread*)))))
          (progn
            (hunchentoot:stop acceptor)
            (setf hunchentoot:*dispatch-table* (delete dispatcher hunchentoot:*dispatch-table*))))))))

(test test-headless-compact-retry-success
  "Verify that context-overflow triggers compaction and retry inside the drive loop."
  (setf hunchentoot:*dispatch-table* nil)
  (librecode-test.event-store::with-tmp-sandbox (dir)
    (let* ((db-path (merge-pathnames "librecode.db" dir))
           (port (get-free-port))
           (url-base (format nil "http://127.0.0.1:~A" port))
           (provider-port (get-free-port))
           (provider-acceptor (make-instance 'hunchentoot:easy-acceptor :port provider-port))
           (req-count 0)
           (provider-dispatcher
             (lambda (request)
               (when (equal (hunchentoot:script-name request) "/stream")
                 (lambda ()
                   (setf (hunchentoot:content-type*) "text/event-stream")
                   (setf (hunchentoot:header-out "Connection") "close")
                   (incf req-count)
                   (let ((stream (hunchentoot:send-headers)))
                     (if (= req-count 1)
                         (write-sequence (flexi-streams:string-to-octets
                                          (format nil "data: {\"error\": \"context_length_exceeded\"}~%")
                                          :external-format :utf-8)
                                         stream)
                         (progn
                           (write-sequence (flexi-streams:string-to-octets
                                            (format nil "data: {\"choices\": [{\"delta\": {\"content\": \"Success!\"}}]}~%")
                                            :external-format :utf-8)
                                           stream)
                           (write-sequence (flexi-streams:string-to-octets
                                            (format nil "data: [DONE]~%")
                                            :external-format :utf-8)
                                           stream)))
                     (force-output stream)
                     ""))))))
      (let ((init-db (librecode-runner.event-store:connect-db db-path)))
        (unwind-protect
             (librecode-runner.event-store:init-db init-db)
          (sqlite:disconnect init-db)))
      (push provider-dispatcher hunchentoot:*dispatch-table*)
      (unwind-protect
           (progn
             (hunchentoot:start provider-acceptor)
             (librecode-runner.http:start-http-bridge :port port :address "127.0.0.1" :db-path "librecode.db" :workspace-root dir)
             (sleep 0.2)
             (let* ((payload (com.inuoe.jzon:stringify
                              (alexandria:plist-hash-table
                                '("agent_id" "test-agent"))))
                    (res (dexador:post (format nil "~A/session" url-base)
                                       :headers '(("Content-Type" . "application/json"))
                                       :content payload
                                       :keep-alive nil))
                    (parsed (com.inuoe.jzon:parse res))
                    (actual-session-id (gethash "session_id" parsed)))
               (let ((db (librecode-runner.event-store:connect-db db-path)))
                 (unwind-protect
                      (dotimes (i 10)
                        (let ((msg-id (format nil "msg-pre-~A" i))
                              (now (librecode-runner.event-store::current-timestamp-ms)))
                          (sqlite:execute-non-query db
                            "INSERT INTO session_history (id, session_id, role, content, created_at)
                             VALUES (?, ?, 'user', 'some long history message content here', ?)"
                            msg-id actual-session-id now)))
                   (sqlite:disconnect db)))
               (let ((prompt-payload (com.inuoe.jzon:stringify
                                      (alexandria:plist-hash-table
                                        '("prompt_id" "prompt-resilience-1"
                                          "prompt_text" "Begin turn execution"
                                          "delivery_mode" "STEER")))))
                 (dexador:post (format nil "~A/session/~A/admit" url-base actual-session-id)
                               :headers '(("Content-Type" . "application/json"))
                               :content prompt-payload
                               :keep-alive nil))
               (let ((old-provider-url librecode-runner.runner::*provider-url*))
                 (unwind-protect
                      (progn
                        (setf librecode-runner.runner::*provider-url*
                              (format nil "http://127.0.0.1:~A/stream" provider-port))
                        (let ((wake-payload (com.inuoe.jzon:stringify
                                             (alexandria:plist-hash-table
                                               '("provider" "mock-provider"
                                                 "model" "mock-model"
                                                 "max_steps" 2)))))
                          (dexador:post (format nil "~A/session/~A/wake" url-base actual-session-id)
                                        :headers '(("Content-Type" . "application/json"))
                                        :content wake-payload
                                        :keep-alive nil))
                        (let ((success nil))
                          (loop for i from 1 to 50
                                do (let ((db (librecode-runner.event-store:connect-db db-path)))
                                     (unwind-protect
                                          (let ((content (sqlite:execute-single db
                                                           "SELECT content FROM session_history WHERE role = 'assistant'")))
                                            (when (equal content "Success!")
                                              (setf success t)
                                              (return)))
                                       (sqlite:disconnect db)))
                                   (sleep 0.1))
                          (is-true success))
                        (is (= 2 req-count)))
                   (setf librecode-runner.runner::*provider-url* old-provider-url)))))
        (progn
          (librecode-runner.http:stop-http-bridge)
          (hunchentoot:stop provider-acceptor)
          (setf hunchentoot:*dispatch-table* (delete provider-dispatcher hunchentoot:*dispatch-table*)))))))

(test test-headless-compact-retry-limit
  "Verify that context-overflow stops after *max-compact-attempts* in the drive loop."
  (setf hunchentoot:*dispatch-table* nil)
  (librecode-test.event-store::with-tmp-sandbox (dir)
    (let* ((db-path (merge-pathnames "librecode.db" dir))
           (port (get-free-port))
           (url-base (format nil "http://127.0.0.1:~A" port))
           (provider-port (get-free-port))
           (provider-acceptor (make-instance 'hunchentoot:easy-acceptor :port provider-port))
           (req-count 0)
           (provider-dispatcher
             (lambda (request)
               (when (equal (hunchentoot:script-name request) "/stream")
                 (lambda ()
                   (setf (hunchentoot:content-type*) "text/event-stream")
                   (setf (hunchentoot:header-out "Connection") "close")
                   (incf req-count)
                   (let ((stream (hunchentoot:send-headers)))
                     (write-sequence (flexi-streams:string-to-octets
                                      (format nil "data: {\"error\": \"context_length_exceeded\"}~%")
                                      :external-format :utf-8)
                                     stream)
                     (force-output stream)
                     ""))))))
      (let ((init-db (librecode-runner.event-store:connect-db db-path)))
        (unwind-protect
             (librecode-runner.event-store:init-db init-db)
          (sqlite:disconnect init-db)))
      (push provider-dispatcher hunchentoot:*dispatch-table*)
      (unwind-protect
           (progn
             (hunchentoot:start provider-acceptor)
             (librecode-runner.http:start-http-bridge :port port :address "127.0.0.1" :db-path "librecode.db" :workspace-root dir)
             (sleep 0.2)
             (let* ((payload (com.inuoe.jzon:stringify
                              (alexandria:plist-hash-table
                                '("agent_id" "test-agent"))))
                    (res (dexador:post (format nil "~A/session" url-base)
                                       :headers '(("Content-Type" . "application/json"))
                                       :content payload
                                       :keep-alive nil))
                    (parsed (com.inuoe.jzon:parse res))
                    (actual-session-id (gethash "session_id" parsed)))
               (let ((db (librecode-runner.event-store:connect-db db-path)))
                 (unwind-protect
                      (dotimes (i 10)
                        (let ((msg-id (format nil "msg-pre-~A" i))
                              (now (librecode-runner.event-store::current-timestamp-ms)))
                          (sqlite:execute-non-query db
                            "INSERT INTO session_history (id, session_id, role, content, created_at)
                             VALUES (?, ?, 'user', 'some long history message content here', ?)"
                            msg-id actual-session-id now)))
                   (sqlite:disconnect db)))
               (let ((prompt-payload (com.inuoe.jzon:stringify
                                      (alexandria:plist-hash-table
                                        '("prompt_id" "prompt-resilience-2"
                                          "prompt_text" "Begin turn execution"
                                          "delivery_mode" "STEER")))))
                 (dexador:post (format nil "~A/session/~A/admit" url-base actual-session-id)
                               :headers '(("Content-Type" . "application/json"))
                               :content prompt-payload
                               :keep-alive nil))
               (let ((old-provider-url librecode-runner.runner::*provider-url*))
                 (unwind-protect
                      (progn
                        (setf librecode-runner.runner::*provider-url*
                              (format nil "http://127.0.0.1:~A/stream" provider-port))
                        (let ((old-attempts librecode-runner.http:*max-compact-attempts*))
                          (unwind-protect
                               (progn
                                 (setf librecode-runner.http:*max-compact-attempts* 2)
                                 (let ((wake-payload (com.inuoe.jzon:stringify
                                                      (alexandria:plist-hash-table
                                                        '("provider" "mock-provider"
                                                          "model" "mock-model"
                                                          "max_steps" 2)))))
                                   (dexador:post (format nil "~A/session/~A/wake" url-base actual-session-id)
                                                 :headers '(("Content-Type" . "application/json"))
                                                 :content wake-payload
                                                 :keep-alive nil))
                                 (loop for i from 1 to 50
                                       for thread = (find-if (lambda (th)
                                                               (equal (bt:thread-name th) (format nil "session-drain-~A" actual-session-id)))
                                                             (bt:all-threads))
                                       while thread
                                       do (sleep 0.1))
                                 (is (= 3 req-count)))
                            (setf librecode-runner.http:*max-compact-attempts* old-attempts))))
                   (setf librecode-runner.runner::*provider-url* old-provider-url)))))
        (progn
          (librecode-runner.http:stop-http-bridge)
          (hunchentoot:stop provider-acceptor)
          (setf hunchentoot:*dispatch-table* (delete provider-dispatcher hunchentoot:*dispatch-table*)))))))



