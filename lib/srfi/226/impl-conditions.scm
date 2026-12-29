;;;============================================================================

;;; File: "impl-conditions.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Official SRFI 226 Condition Types, Constructors, Predicates & Accessors.
;;;
;;; Implements the complete SRFI 226 condition hierarchy:
;;;   &continuation (prompt-tag)
;;;   &parameterization (parameterization)
;;;   &continuation-marks (continuation-marks)
;;;   &exception-handler-stack (exception-handler-stack)
;;;   &thread
;;;     ├── &uncaught-exception (reason)
;;;     ├── &thread-already-terminated
;;;     ├── &thread-timeout
;;;     └── &thread-abandoned-mutex
;;;   &concurrent-modification
;;;   &non-continuable (internal helper for non-continuable `raise` return)

;;;----------------------------------------------------------------------------
;;; &continuation

(define-type &continuation
  id: 8B1F3A70-9C24-4D6B-A5E1-226100000001
  type-exhibitor: %type-continuation-condition
  constructor: %make-continuation-violation
  predicate: continuation-violation?
  (prompt-tag continuation-violation-prompt-tag))

(define (make-continuation-violation prompt-tag)
  (if (and prompt-tag (not (continuation-prompt-tag? prompt-tag)))
      (error "make-continuation-violation: expected continuation-prompt-tag or #f" prompt-tag))
  (%make-continuation-violation prompt-tag))

(define (%raise-continuation-violation prompt-tag #!optional (msg #f))
  (raise (%make-continuation-violation prompt-tag)))

;;;----------------------------------------------------------------------------
;;; &parameterization, &continuation-marks, &exception-handler-stack

(define-type &parameterization
  id: 8B1F3A70-9C24-4D6B-A5E1-226100000002
  type-exhibitor: %type-parameterization-condition
  constructor: %make-parameterization-condition
  predicate: parameterization-condition?
  (parameterization condition-parameterization))

(define (make-parameterization-condition ps)
  (if (not (parameterization? ps))
      (error "make-parameterization-condition: expected parameterization" ps))
  (%make-parameterization-condition ps))

(define-type &continuation-marks
  id: 8B1F3A70-9C24-4D6B-A5E1-226100000003
  type-exhibitor: %type-continuation-marks-condition
  constructor: %make-continuation-marks-condition
  predicate: continuation-marks-condition?
  (marks condition-continuation-marks))

(define (make-continuation-marks-condition ms)
  (if (not (continuation-mark-set? ms))
      (error "make-continuation-marks-condition: expected continuation-mark-set" ms))
  (%make-continuation-marks-condition ms))

(define-type &exception-handler-stack
  id: 8B1F3A70-9C24-4D6B-A5E1-226100000004
  type-exhibitor: %type-exception-handler-stack-condition
  constructor: %make-exception-handler-stack-condition
  predicate: exception-handler-stack-condition?
  (stack condition-exception-handler-stack))

(define (make-exception-handler-stack-condition st)
  (if (not (list? st))
      (error "make-exception-handler-stack-condition: expected list" st))
  (%make-exception-handler-stack-condition st))

;;;----------------------------------------------------------------------------
;;; &thread and its SRFI 226 subtypes

(define-type &thread
  id: 8B1F3A70-9C24-4D6B-A5E1-226100000010
  extender: %define-type-of-thread-condition
  type-exhibitor: %type-thread-condition
  constructor: make-thread-condition
  predicate: thread-condition?)

(%define-type-of-thread-condition &uncaught-exception
  id: 8B1F3A70-9C24-4D6B-A5E1-226100000011
  type-exhibitor: %type-uncaught-exception-condition
  constructor: make-uncaught-exception-condition
  predicate: uncaught-exception-condition?
  (reason uncaught-exception-condition-reason))

(%define-type-of-thread-condition &thread-already-terminated
  id: 8B1F3A70-9C24-4D6B-A5E1-226100000012
  type-exhibitor: %type-thread-already-terminated-condition
  constructor: make-thread-already-terminated-condition
  predicate: thread-already-terminated-condition?)

(%define-type-of-thread-condition &thread-timeout
  id: 8B1F3A70-9C24-4D6B-A5E1-226100000013
  type-exhibitor: %type-thread-timeout-condition
  constructor: make-thread-timeout-condition
  predicate: thread-timeout-condition?)

(%define-type-of-thread-condition &thread-abandoned-mutex
  id: 8B1F3A70-9C24-4D6B-A5E1-226100000014
  type-exhibitor: %type-thread-abandoned-mutex-condition
  constructor: make-thread-abandoned-mutex-condition
  predicate: thread-abandoned-mutex-condition?)

;;;----------------------------------------------------------------------------
;;; &concurrent-modification and non-continuable raise condition

(define-type &concurrent-modification
  id: 8B1F3A70-9C24-4D6B-A5E1-226100000015
  type-exhibitor: %type-concurrent-modification-violation
  constructor: make-concurrent-modification-violation
  predicate: concurrent-modification-violation?)

(define-type &non-continuable
  id: 8B1F3A70-9C24-4D6B-A5E1-226100000016
  type-exhibitor: %type-non-continuable-violation
  constructor: %make-non-continuable-violation
  predicate: %non-continuable-violation?
  (reason %non-continuable-violation-reason))

;; Official condition-type descriptor values bound to `&*` names.
(define &continuation             (%type-continuation-condition))
(define &parameterization         (%type-parameterization-condition))
(define &continuation-marks       (%type-continuation-marks-condition))
(define &exception-handler-stack  (%type-exception-handler-stack-condition))
(define &thread                   (%type-thread-condition))
(define &uncaught-exception       (%type-uncaught-exception-condition))
(define &thread-already-terminated (%type-thread-already-terminated-condition))
(define &thread-timeout           (%type-thread-timeout-condition))
(define &thread-abandoned-mutex   (%type-thread-abandoned-mutex-condition))
(define &concurrent-modification  (%type-concurrent-modification-violation))

;;;============================================================================
