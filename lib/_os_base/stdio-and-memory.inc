/*---------------------------------------------------------------------------*/


___base_module ___base_mod =
{
  0

#ifdef ___DEBUG_LOG
  ,
  0
#endif

#ifdef ___DEBUG_ALLOC_MEM
  ,
  0,
  0
#endif

#ifdef ___BASE_MODULE_INIT
  ___BASE_MODULE_INIT
#endif
};


/*---------------------------------------------------------------------------*/

/* Standard I/O emulation */


___FILE *___fopen
   ___P((const char *path,
         const char *mode),
        (path,
         mode)
const char *path;
const char *mode;)
{
  return fopen (path, mode);
}


int ___fclose
   ___P((___FILE *stream),
        (stream)
___FILE *stream;)
{
  return fclose (stream);
}


___SIZE_T ___fread
   ___P((void *ptr,
         ___SIZE_T size,
         ___SIZE_T nmemb,
         ___FILE *stream),
        (ptr,
         size,
         nmemb,
         stream)
void *ptr;
___SIZE_T size;
___SIZE_T nmemb;
___FILE *stream;)
{
  return fread (ptr, size, nmemb, stream);
}


___SIZE_T ___fwrite
   ___P((const void *ptr,
         ___SIZE_T size,
         ___SIZE_T nmemb,
         ___FILE *stream),
        (ptr,
         size,
         nmemb,
         stream)
const void *ptr;
___SIZE_T size;
___SIZE_T nmemb;
___FILE *stream;)
{
  return fwrite (ptr, size, nmemb, stream);
}


int ___fflush
   ___P((___FILE *stream),
        (stream)
___FILE *stream;)
{
  return fflush (stream);
}


int ___ferror
   ___P((___FILE *stream),
        (stream)
___FILE *stream;)
{
  return ferror (stream);
}


int ___feof
   ___P((___FILE *stream),
        (stream)
___FILE *stream;)
{
  return feof (stream);
}


void ___clearerr
   ___P((___FILE *stream),
        (stream)
___FILE *stream;)
{
  clearerr (stream);
}


void ___setbuf
   ___P((___FILE *stream,
         char *buf),
        (stream,
         buf)
___FILE *stream;
char *buf;)
{
  setbuf (stream, buf);
}


#ifdef ___DEBUG_LOG

#include <stdarg.h>

int ___printf
   ___P((const char *format,
         ...),
        (format,
         ...)
const char *format;)
{
  va_list ap;
  int result;
  ___FILE *stream = ___base_mod.debug;

  if (stream == NULL)
    stream = ___stderr;

  va_start (ap, format);
  result = vfprintf (stream, format, ap);
  va_end (ap);

  ___fflush (stream);

  return result;
}

#endif


/*---------------------------------------------------------------------------*/

/* Memory allocation. */


#ifdef ___DEBUG_ALLOC_MEM
void *___alloc_mem
   ___P((___SIZE_T bytes,
         int lineno,
         char *file),
        (bytes,
         lineno,
         file)
___SIZE_T bytes;
int lineno;
char *file;)
#else
void *___alloc_mem
   ___P((___SIZE_T bytes),
        (bytes)
___SIZE_T bytes;)
#endif
{
  void *ptr;

#ifdef USE_TempNewHandle

  if (___base_mod.setup && ___base_mod.has_OSDispatch)
    {
      OSErr e;
      Ptr p;
      Handle h = TempNewHandle (sizeof (Handle) + bytes, &err);
      if (e != noErr || h == 0)
        return 0;
      HLock (h);
      p = *h;
      *___CAST(Handle*,p) = h;
      ptr = p + sizeof (Handle);
    }
  else
    ptr = malloc (bytes);

#else

  ptr = malloc (bytes);

#endif

#ifdef ___DEBUG_ALLOC_MEM

  if (ptr != NULL)
    {
#ifdef USE_WIN32

      InterlockedIncrement (&___base_mod.alloc_mem_calls);

#elif !defined(___SINGLE_THREADED_VMS)

      ___FETCH_AND_ADD_WORD(___CAST(___VOLATILE ___WORD*, &___base_mod.alloc_mem_calls), 1);

#else

      ___base_mod.alloc_mem_calls++;

#endif
    }

#ifdef ___DEBUG_LOG

  if (file != 0)
    ___printf ("%p (%lu bytes) ALLOCATED AT \"%s\"@%d.1\n",
               ptr,
               bytes,
               file,
               lineno);
  else
    ___printf ("%p (%lu bytes) ALLOCATED\n", ptr, bytes);

#endif

#endif

  return ptr;
}


#ifdef ___DEBUG_ALLOC_MEM
void ___free_mem
   ___P((void *ptr,
         int lineno,
         char *file),
        (ptr,
         lineno,
         file)
void *ptr;
int lineno;
char *file;)
#else
void ___free_mem
   ___P((void *ptr),
        (ptr)
void *ptr;)
#endif
{
#ifdef ___DEBUG_ALLOC_MEM

#ifdef ___DEBUG_LOG

  if (file != 0)
    ___printf ("%p FREED AT \"%s\"@%d.1\n",
               ptr,
               file,
               lineno);
  else
    ___printf ("%p FREED\n", ptr);

#endif

#ifdef USE_WIN32

  InterlockedIncrement (&___base_mod.free_mem_calls);

#elif !defined(___SINGLE_THREADED_VMS)

  ___FETCH_AND_ADD_WORD(___CAST(___VOLATILE ___WORD*, &___base_mod.free_mem_calls), 1);

#else

  ___base_mod.free_mem_calls++;

#endif

#endif

#ifdef USE_TempNewHandle

  if (___base_mod.setup && ___base_mod.has_OSDispatch)
    {
      OSErr e;
      Handle h = *___CAST(Handle*,___CAST(Ptr,ptr) - sizeof (Handle));
      HUnlock (h);
      TempDisposeHandle (h, &e);
    }
  else
    free (ptr);

#else

  free (ptr);

#endif
}


void *___alloc_mem_code
   ___P((___SIZE_T bytes),
        (bytes)
___SIZE_T bytes;)
{
#ifndef USE_mmap
#ifndef USE_VirtualAlloc

  /* allocate a normal block and hope it is executable */

#ifdef ___DEBUG_ALLOC_MEM
  return ___alloc_mem (bytes, lineno, file);
#else
  return ___alloc_mem (bytes);
#endif

#endif
#endif

#ifdef USE_mmap

  ___BOOL executable = !__has_builtin(__builtin___clear_cache);

  void* ptr = mmap (0,
                    bytes + 2 * sizeof (___SIZE_TS),
                    PROT_READ | PROT_WRITE | (executable ? PROT_EXEC : 0),
                    MAP_PRIVATE | MAP_ANON,
                    -1,
                    0);

  if (ptr == MAP_FAILED)
    return NULL;

  ___CAST(___SIZE_TS*,ptr)[0] = bytes;
  ___CAST(___SIZE_TS*,ptr)[1] = 0;

  return ___CAST(___SIZE_TS*,ptr)+2;

#endif

#ifdef USE_VirtualAlloc

  ___BOOL executable = 1;

  void *ptr = VirtualAlloc (NULL,
                            bytes,
                            MEM_COMMIT,
                            (executable
                             ? PAGE_EXECUTE_READWRITE
                             : PAGE_READWRITE));

  return ptr;

#endif
}


void ___free_mem_code
   ___P((void *ptr),
        (ptr)
void *ptr;)
{
#ifndef USE_mmap
#ifndef USE_VirtualAlloc

#ifdef ___DEBUG_ALLOC_MEM
  ___free_mem (ptr, lineno, file);
#else
  ___free_mem (ptr);
#endif

#endif
#endif

#ifdef USE_mmap

  ___SIZE_TS* p = ___CAST(___SIZE_TS*,ptr)-2;

  munmap (p, p[0] + 2 * sizeof (___SIZE_TS));

#endif

#ifdef USE_VirtualAlloc

  VirtualFree (ptr, 0, MEM_RELEASE);

#endif
}


void ___make_executable_mem_code
   ___P((void *ptr),
        (ptr)
void *ptr;)
{
#ifdef USE_mmap
#if __has_builtin(__builtin___clear_cache)

  ___SIZE_TS* p = ___CAST(___SIZE_TS*,ptr)-2;

  if (p[1] == 0)
    {
      ___SIZE_TS len = p[0] + 2 * sizeof (___SIZE_TS);

      p[1] = 1; /* mark machine code block as protected for execution */

      mprotect(p, len, PROT_READ | PROT_EXEC);

      __builtin___clear_cache(___CAST(___U8*,p), ___CAST(___U8*,p)+len);
    }

#endif
#endif
}


#ifdef ___DEBUG_ALLOC_MEM
void *___alloc_mem_heap
   ___P((___SIZE_T bytes,
         int lineno,
         char *file),
        (bytes,
         lineno,
         file)
___SIZE_T bytes;
int lineno;
char *file;)
#else
void *___alloc_mem_heap
   ___P((___SIZE_T bytes),
        (bytes)
___SIZE_T bytes;)
#endif
{
#ifdef ___SUPPORT_LOWLEVEL_EXEC

  return ___alloc_mem_code (bytes);

#else

#ifdef ___DEBUG_ALLOC_MEM
  return ___alloc_mem (bytes, lineno, file);
#else
  return ___alloc_mem (bytes);
#endif

#endif
}


#ifdef ___DEBUG_ALLOC_MEM
void ___free_mem_heap
   ___P((void *ptr,
         int lineno,
         char *file),
        (ptr,
         lineno,
         file)
void *ptr;
int lineno;
char *file;)
#else
void ___free_mem_heap
   ___P((void *ptr),
        (ptr)
void *ptr;)
#endif
{
#ifdef ___SUPPORT_LOWLEVEL_EXEC

  ___free_mem_code (ptr);

#else

#ifdef ___DEBUG_ALLOC_MEM
  ___free_mem (ptr, lineno, file);
#else
  ___free_mem (ptr);
#endif

#endif
}


