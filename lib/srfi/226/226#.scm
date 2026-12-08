;;;============================================================================

;;; File: "226#.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; SRFI 226, Control Features (Prompts, Delimited/One-Shot Continuations,
;;; Continuation Marks, Barriers, and Shift/Reset)

(##namespace ("srfi/226#"

;; Continuation prompt tags & prompts
make-continuation-prompt-tag
continuation-prompt-tag?
default-continuation-prompt-tag
call-with-continuation-prompt
abort-current-continuation
continuation-prompt-available?

;; Continuation barriers & unwind-protect
call-with-continuation-barrier
unwind-protect

;; Delimited & atomic one-shot continuations
call-with-composable-continuation
call-with-non-composable-continuation
call/1cc
call-with-one-shot-non-composable-continuation
call-with-one-shot-composable-continuation
call-in-continuation
call-in
return-to
call-in-one-shot-continuation
call-in-one-shot
return-to-one-shot
continuation?
non-composable-continuation?
one-shot-continuation?
one-shot-composable-continuation?
one-shot-non-composable-continuation?
one-shot-continuation-state
one-shot-continuation-consumed?
one-shot-continuation-promoted?
promote-one-shot-continuation!
one-shot-continuation-marks
one-shot-continuation-prompt-available?
make-consumed-continuation-error
consumed-continuation-error?
consumed-continuation-error-message
consumed-continuation-error-continuation

;; Continuation marks & mark keys
make-continuation-mark-key
continuation-mark-key?
with-continuation-mark
with-continuation-marks
current-continuation-marks
continuation-marks
continuation-mark-set?
continuation-mark-set->list
continuation-mark-set->list*
continuation-mark-set->iterator
continuation-mark-set-first
call-with-immediate-continuation-mark

;; Shift / Reset
reset
shift
reset-at
shift-at

;; Internal fast-path control state & metacontinuation hooks shared with (gambit effect)
%call-with-continuation-mark
%call-with-continuation-marks
%mc-denv-relativize
%mc-rebase-cont-denv
%mc-rebase-cont-denv-from-pframe
%mc-rebase-prefix-denv!
%mc-rebase-prefix-denv-from-pframe!
%tc-current
%tc-mc
%tc-mc-set!
%tc-freeze-window!
%tc-clear-window!
%tc-win-sp
%tc-win-slots
%tc-shaded-epoch
%tc-freeze-marks!
%tc-clear-marks!
%tc-mark-sp
%tc-mark-slots
%tc-marks
%tc-marks-set!
%tc-barriers
%tc-barriers-set!
%tc-handlers
%tc-handlers-set!
%tc-rewind-escape
%tc-rewind-escape-set!
%tc-rewind-suspending?
%tc-rewind-frame
%tc-rewind-frame-set!
%make-mc-frame
%make-mc-frame-9
%mc-frame-type
%mc-frame-kind
%mc-frame-tag
%mc-frame-handler
%mc-frame-handler-set!
%mc-frame-escape-k
%mc-frame-marks
%mc-frame-barriers
%mc-frame-handlers
%mc-frame-eh-scope
%mc-frame-eh-scope-set!
%mc-frame-unwind-hook
%mc-frame-unwind-hook-set!
%mc-eh-trampoline?
%mc-eh-trampoline-prev
%mc-eh-trampoline-code
%mc-ensure-tramp-denv
%mc-escaping-eh?
%gambit-catcher-eh-code
%mc-escaping-cleanup-eh-code
%mc-register-escaping-eh-code!
%mc-trampoline-escaping?
%mc-unwind-dw-to!
%mc-make-cleanup-eh
%tc-capture-parallel-ctx
%tc-with-parallel-ctx
%tc-run-fiber-with-parallel-ctx
%tc-wipe-for-recycle!
%mc-same-dynwind?
%mc-dw-has-before?
%mc-graft-with-winding-guard!
%mc-split-at-tag
%mc-return1
%mc-run-unwind-hooks!
%freeze-mc-prefix!
%mc-relativize-prefix
%mc-rebase-prefix
%list-prefix-until
%barrier-between?

))

(##define-syntax with-continuation-mark
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms)
               (##pair? (##cdr forms))
               (##pair? (##cddr forms))
               (##pair? (##cdddr forms))
               (##null? (##cddddr forms)))
          (let ((key (##cadr forms))
                (val (##caddr forms))
                (expr (##cadddr forms)))
            (##list 'srfi/226#%call-with-continuation-mark
                    key
                    val
                    (##list 'lambda '() expr)))
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

(##define-syntax with-continuation-marks
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms)
               (##pair? (##cdr forms))
               (##pair? (##cddr forms)))
          (let ((bindings (##source-code (##cadr forms)))
                (body (##cddr forms)))
            (let loop ((bs bindings) (acc '()))
              (cond
                ((##null? bs)
                 (##list 'srfi/226#%call-with-continuation-marks
                         (if (##null? acc)
                             '(quote ())
                             (##cons 'list (##reverse acc)))
                         (##cons 'lambda (##cons '() body))))
                ((##pair? bs)
                 (let ((b (##source-code (##car bs))))
                   (if (and (##pair? b)
                            (##pair? (##cdr b))
                            (##null? (##cddr b)))
                       (loop (##cdr bs)
                             (##cons (##list 'cons (##car b) (##cadr b)) acc))
                       (##raise-expression-parsing-exception 'ill-formed-special-form src))))
                (else
                 (##raise-expression-parsing-exception 'ill-formed-special-form src)))))
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

(##define-syntax unwind-protect
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms) (##pair? (##cdr forms)))
          (let ((protected (##cadr forms))
                (cleanups (##cddr forms)))
            (##list 'dynamic-wind
                    '(lambda () (##void))
                    (##list 'lambda '()
                            (##list 'srfi/226#call-with-continuation-barrier
                                    (##list 'lambda '() protected)))
                    (##cons 'lambda
                            (##cons '()
                                    (if (##null? cleanups)
                                        '((##void))
                                        cleanups)))))
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

(##define-syntax reset
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms) (##pair? (##cdr forms)))
          (##list 'srfi/226#call-with-continuation-prompt
                  (##cons 'lambda (##cons '() (##cdr forms))))
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

(##define-syntax reset-at
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms)
               (##pair? (##cdr forms))
               (##pair? (##cddr forms)))
          (##list 'srfi/226#call-with-continuation-prompt
                  (##cons 'lambda (##cons '() (##cddr forms)))
                  (##cadr forms))
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

(##define-syntax shift
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms)
               (##pair? (##cdr forms))
               (##pair? (##cddr forms)))
          (let ((k (##cadr forms))
                (body (##cddr forms)))
            (##list 'srfi/226#call-with-composable-continuation
                    (##list 'lambda
                            '(%srfi226-raw-k)
                            (##list 'srfi/226#abort-current-continuation
                                    (##list 'srfi/226#default-continuation-prompt-tag)
                                    (##list 'lambda
                                            '()
                                            (##cons 'let
                                                    (##cons (##list
                                                             (##list k
                                                                     '(lambda %srfi226-args
                                                                        (srfi/226#call-with-continuation-prompt
                                                                         (lambda ()
                                                                           (apply %srfi226-raw-k %srfi226-args))))))
                                                            body)))))))
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

(##define-syntax shift-at
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms)
               (##pair? (##cdr forms))
               (##pair? (##cddr forms))
               (##pair? (##cdddr forms)))
          (let ((tag-expr (##cadr forms))
                (k (##caddr forms))
                (body (##cdddr forms)))
            (##list 'let
                    (##list (##list '%srfi226-tag tag-expr))
                    (##list 'srfi/226#call-with-composable-continuation
                            (##list 'lambda
                                    '(%srfi226-raw-k)
                                    (##list 'srfi/226#abort-current-continuation
                                            '%srfi226-tag
                                            (##list 'lambda
                                                    '()
                                                    (##cons 'let
                                                            (##cons (##list
                                                                     (##list k
                                                                             '(lambda %srfi226-args
                                                                                (srfi/226#call-with-continuation-prompt
                                                                                 (lambda ()
                                                                                   (apply %srfi226-raw-k %srfi226-args))
                                                                                 %srfi226-tag))))
                                                                    body)))))
                            '%srfi226-tag)))
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

;;;============================================================================
