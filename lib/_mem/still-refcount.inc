#line 1440 ___MEM_SOURCE_FILE
/*---------------------------------------------------------------------------*/

/*
 * '___still_obj_refcount_inc (obj)' increments the reference count of
 * the still object 'obj'.
 */

___EXP_FUNC(void,___still_obj_refcount_inc)
   ___P((___WORD obj),
        (obj)
___WORD obj;)
{
#ifndef ___SINGLE_THREADED_VMS
  ___WORD_FETCH_ADD_RELAXED(&___BODY0(obj)[___STILL_REFCOUNT-___STILL_BODY], 1);
#else
  ___BODY0(obj)[___STILL_REFCOUNT-___STILL_BODY]++;
#endif
}


/*
 * '___still_obj_refcount_dec (obj)' decrements the reference count of
 * the still object 'obj'.
 */

___EXP_FUNC(void,___still_obj_refcount_dec)
   ___P((___WORD obj),
        (obj)
___WORD obj;)
{
#ifndef ___SINGLE_THREADED_VMS
  ___WORD_FETCH_ADD_SEQ_CST(&___BODY0(obj)[___STILL_REFCOUNT-___STILL_BODY], -1);
#else
  ___BODY0(obj)[___STILL_REFCOUNT-___STILL_BODY]--;
#endif
}


/*
 * '___still_obj_refcount (obj)' returns the reference count of
 * the still object 'obj'.
 */

___EXP_FUNC(___WORD,___still_obj_refcount)
   ___P((___WORD obj),
        (obj)
___WORD obj;)
{
#ifndef ___SINGLE_THREADED_VMS
  return ___WORD_LOAD_ACQUIRE(&___BODY0(obj)[___STILL_REFCOUNT-___STILL_BODY]);
#else
  return ___BODY0(obj)[___STILL_REFCOUNT-___STILL_BODY];
#endif
}


/* End internal memory fragment. */
