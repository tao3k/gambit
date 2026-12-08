(define-prim (##frame-ret frame)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___RESULT = ___frame_heap_return_label(___BODY_AS(___ARG1,___tFRAME),
                                          ___ps->internal_return,
                                          0);

end-of-code

   frame))

(define-prim (##continuation-ret cont)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___SCMOBJ frame = ___CONTINUATION_FRAME_FIELD(___ARG1);

   if (___TESTTYPE(frame, ___tFRAME))
     {
       /* continuation frame is in the heap */

       ___RESULT = ___frame_heap_return_label(___BODY_AS(frame,___tFRAME),
                                              ___ps->internal_return,
                                              0);
     }
   else
     ___RESULT = ___access_raw_continuation_frame(___ps,frame,___RAW_FRAME_RET,___FAL,___FAL);

end-of-code

   cont))

(define-prim (##return-fs return)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___SCMOBJ ra = ___ARG1;
   int fs;

   ___RETN_GET_FS(ra,fs)

   ___RESULT = ___FIX(fs);

end-of-code

   return))

(define-prim (##frame-fs frame)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___frame_descriptor descriptor;

   if (!___decode_heap_frame_descriptor(___BODY_AS(___ARG1,___tFRAME),
                                        ___ps->internal_return,
                                        &descriptor))
     descriptor.fs = 0;

   ___RESULT = ___FIX(descriptor.fs);

end-of-code

   frame))

(define-prim (##continuation-fs cont)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___SCMOBJ frame = ___CONTINUATION_FRAME_FIELD(___ARG1);

   if (___TESTTYPE(frame, ___tFRAME))
     {
       /* continuation frame is in the heap */

       ___frame_descriptor descriptor;
       if (!___decode_heap_frame_descriptor(___BODY_AS(frame,___tFRAME),
                                            ___ps->internal_return,
                                            &descriptor))
         descriptor.fs = 0;
       ___RESULT = ___FIX(descriptor.fs);
     }
   else
     ___RESULT = ___access_raw_continuation_frame(___ps,frame,___RAW_FRAME_FS,___FAL,___FAL);

end-of-code

   cont))
