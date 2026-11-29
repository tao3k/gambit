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

;; Continuation barriers
call-with-continuation-barrier

;; Delimited & atomic one-shot continuations
call-with-composable-continuation
call-with-non-composable-continuation
call/1cc
call-with-one-shot-composable-continuation
call-in-continuation
one-shot-continuation?
one-shot-continuation-consumed?
promote-one-shot-continuation!

;; Continuation marks
with-continuation-mark
current-continuation-marks
continuation-marks
continuation-mark-set?
continuation-mark-set->list
continuation-mark-set->list*
continuation-mark-set-first
call-with-immediate-continuation-mark

;; Shift / Reset
reset
shift

;; Internal fast-path control state & metacontinuation hooks shared with (gambit effect)
%call-with-continuation-mark
%tc-current
%tc-mc
%tc-mc-set!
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
%mc-ensure-tramp-denv
%mc-escaping-eh?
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

(##define-syntax reset
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms) (##pair? (##cdr forms)))
          (##list 'srfi/226#call-with-continuation-prompt
                  (##cons 'lambda (##cons '() (##cdr forms))))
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

;;;============================================================================
