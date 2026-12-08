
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

