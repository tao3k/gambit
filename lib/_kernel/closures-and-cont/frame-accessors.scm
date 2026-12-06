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

(define-prim (##frame-link frame)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___frame_descriptor descriptor;

   if (!___decode_heap_frame_descriptor(___BODY_AS(___ARG1,___tFRAME),
                                        ___ps->internal_return,
                                        &descriptor))
     descriptor.link = -1;

   ___RESULT = ___FIX(descriptor.link+1);

end-of-code

   frame))

(define-prim (##continuation-link cont)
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
         descriptor.link = -1;
       ___RESULT = ___FIX(descriptor.link+1);
     }
   else
     ___RESULT = ___access_raw_continuation_frame(___ps,frame,___RAW_FRAME_LINK,___FAL,___FAL);

end-of-code

   cont))

(define-prim (##frame-slot-live? frame i)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   int i = ___INT(___ARG2);
   ___frame_descriptor descriptor;

   if (___decode_heap_frame_descriptor(___BODY_AS(___ARG1,___tFRAME),
                                       ___ps->internal_return,
                                       &descriptor))
     ___RESULT = ___BOOLEAN(___frame_slot_live (&descriptor, i));
   else
     ___RESULT = ___FAL;

end-of-code

   frame
   i))

(define-prim (##continuation-slot-live? cont i)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___SCMOBJ frame = ___CONTINUATION_FRAME_FIELD(___ARG1);
   int i = ___INT(___ARG2);

   if (___TESTTYPE(frame, ___tFRAME))
     {
       /* continuation frame is in the heap */

       ___frame_descriptor descriptor;
       if (___decode_heap_frame_descriptor(___BODY_AS(frame,___tFRAME),
                                           ___ps->internal_return,
                                           &descriptor))
         ___RESULT = ___BOOLEAN(___frame_slot_live (&descriptor, i));
       else
         ___RESULT = ___FAL;
     }
   else
     ___RESULT = ___access_raw_continuation_frame(___ps,frame,___RAW_FRAME_LIVE,___ARG2,___FAL);

end-of-code

   cont
   i))

(define-prim (##frame-ref frame i)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   int i = ___INT(___ARG2);
   ___WORD *body = ___BODY_AS(___ARG1,___tFRAME);
   ___frame_descriptor descriptor;

   if (___decode_heap_frame_descriptor(body, ___ps->internal_return, &descriptor))
     ___RESULT = *___frame_heap_slot_ptr(body, &descriptor, i);
   else
     ___RESULT = ___FAL;

end-of-code

   frame
   i))

(define-prim (##frame-set! frame i val)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   int i = ___INT(___ARG2);
   ___WORD *body = ___BODY_AS(___ARG1,___tFRAME);
   ___frame_descriptor descriptor;

   if (___decode_heap_frame_descriptor(body, ___ps->internal_return, &descriptor))
     {
       ___WORD *___fslot = ___frame_heap_slot_ptr(body, &descriptor, i);
       ___GC_WRITE_BARRIER(___ps, ___ARG1, ___fslot, ___ARG3);
       ___WORD_STORE_RELAXED(___fslot, ___ARG3);
     }

   ___RESULT = ___VOID;

end-of-code

   frame
   i
   val))

(define-prim (##continuation-ref cont i)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___SCMOBJ cont = ___ARG1;
   int i = ___INT(___ARG2);
   ___SCMOBJ frame = ___CONTINUATION_FRAME_FIELD(cont);

   if (___TESTTYPE(frame, ___tFRAME))
     {
       /* continuation frame is in the heap */

       ___WORD *body = ___BODY_AS(frame,___tFRAME);
       ___frame_descriptor descriptor;
       if (___decode_heap_frame_descriptor(body, ___ps->internal_return, &descriptor))
         ___RESULT = *___frame_heap_slot_ptr(body, &descriptor, i);
       else
         ___RESULT = ___FAL;
     }
   else
     ___RESULT = ___access_raw_continuation_frame(___ps,frame,___RAW_FRAME_REF,___ARG2,___FAL);

end-of-code

   cont
   i))

(define-prim (##continuation-set! cont i val)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code

   ___SCMOBJ cont = ___ARG1;
   int i = ___INT(___ARG2);
   ___SCMOBJ val = ___ARG3;
   ___SCMOBJ frame = ___CONTINUATION_FRAME_FIELD(cont);

   if (___TESTTYPE(frame, ___tFRAME))
     {
       /* continuation frame is in the heap */

       ___WORD *body = ___BODY_AS(frame,___tFRAME);
       ___frame_descriptor descriptor;
       if (___decode_heap_frame_descriptor(body, ___ps->internal_return, &descriptor))
         {
           ___WORD *___fslot = ___frame_heap_slot_ptr(body, &descriptor, i);
           ___GC_WRITE_BARRIER(___ps, frame, ___fslot, val);
           ___WORD_STORE_RELAXED(___fslot, val);
         }
     }
   else
     ___access_raw_continuation_frame(___ps,frame,___RAW_FRAME_SET,___ARG2,val);

   ___RESULT = cont;

end-of-code

   cont
   i
   val))

