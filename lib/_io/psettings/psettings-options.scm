(##define-macro (macro-stream-options-output-shift) 15)
(##define-macro (macro-stream-options-input-mask) 32767)

(define-prim (##psettings->roptions psettings default-options)
  (##psettings-options->options
   (macro-psettings-roptions psettings)
   (##fxand
    default-options
    (macro-stream-options-input-mask))))

(define-prim (##psettings->woptions psettings default-options)
  (##psettings-options->options
   (macro-psettings-woptions psettings)
   (##fxwraplogical-shift-right
    default-options
    (macro-stream-options-output-shift))))

(define-prim (##psettings->input-readtable psettings)
  (or (macro-psettings-options-readtable
       (macro-psettings-roptions psettings))
      (##current-readtable)))

(define-prim (##psettings->output-readtable psettings)
  (or (macro-psettings-options-readtable
       (macro-psettings-woptions psettings))
      (##current-readtable)))

(define-prim (##psettings-options->options options default-options)
  (let ((permanent-close
         (macro-psettings-options-permanent-close options))
        (buffering
         (macro-psettings-options-buffering options))
        (eol-encoding
         (macro-psettings-options-eol-encoding options))
        (char-encoding
         (macro-psettings-options-char-encoding options))
        (char-encoding-errors
         (macro-psettings-options-char-encoding-errors options)))
    (##fx+
     (##fx+
      (##fxarithmetic-shift-left
       (if (##fx= char-encoding (macro-default-char-encoding))
           (##fxarithmetic-shift-right
            (##fxand
             default-options
             (macro-char-encoding-mask))
            (macro-char-encoding-shift))
           char-encoding)
       (macro-char-encoding-shift))
      (##fxarithmetic-shift-left
       (if (##fx= char-encoding-errors (macro-default-char-encoding-errors))
           (##fxarithmetic-shift-right
            (##fxand
             default-options
             (macro-char-encoding-errors-mask))
            (macro-char-encoding-errors-shift))
           char-encoding-errors)
       (macro-char-encoding-errors-shift))
      (##fx+
       (##fx+
        (##fxarithmetic-shift-left
         (if (##fx= eol-encoding (macro-default-eol-encoding))
             (##fxarithmetic-shift-right
              (##fxand
               default-options
               (macro-eol-encoding-mask))
              (macro-eol-encoding-shift))
             eol-encoding)
         (macro-eol-encoding-shift))
        (##fx+
         (##fxand
          default-options
          (macro-open-state-mask))
         (##fx+
          (##fxarithmetic-shift-left
           permanent-close
           (macro-permanent-close-shift))
          (##fxarithmetic-shift-left
           (if (##fx= buffering (macro-default-buffering))
               (##fxarithmetic-shift-right
                (##fxand
                 default-options
                 (macro-buffering-mask))
                (macro-buffering-shift))
               buffering)
           (macro-buffering-shift))))))))))

(define-prim (##psettings->device-flags psettings)
  (let ((direction
         (macro-psettings-direction psettings))
        (append
         (macro-psettings-append psettings))
        (create
         (macro-psettings-create psettings))
        (truncate
         (macro-psettings-truncate psettings)))
    (##fx+
     (##fxarithmetic-shift-left
      direction
      (macro-direction-shift))
     (##fx+
      (##fxarithmetic-shift-left
       (if (##not (##fx= append (macro-default-append)))
           append
           (macro-no-append))
       (macro-append-shift))
      (##fx+
       (##fxarithmetic-shift-left
        (cond ((##not (##fx= create (macro-default-create)))
               create)
              ((##fx= direction (macro-direction-out))
               (macro-maybe-create))
              (else
               (macro-no-create)))
        (macro-create-shift))
       (##fxarithmetic-shift-left
        (cond ((##not (##fx= truncate (macro-default-truncate)))
               truncate)
              ((##fx= direction (macro-direction-out))
               (if (##fx= append (macro-append))
                   (macro-no-truncate)
                   (macro-truncate)))
              (else
               (macro-no-truncate)))
        (macro-truncate-shift)))))))

(define-prim (##psettings->permissions psettings default-permissions)
  (let ((permissions (macro-psettings-permissions psettings)))
    (if (##not (##fx= permissions (macro-default-permissions)))
        permissions
        default-permissions)))

(define-prim (##psettings->output-width psettings #!optional (default 80))
  (let ((output-width (macro-psettings-output-width psettings)))
    (if (##fx= output-width (macro-default-output-width))
        default
        output-width)))

