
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
