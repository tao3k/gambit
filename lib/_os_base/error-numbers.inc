/*---------------------------------------------------------------------------*/

/* Process termination. */


void ___exit_process
   ___P((int status),
        (status)
int status;)
{
  exit (status);
}


/*---------------------------------------------------------------------------*/

/* Error handling. */


void ___fatal_error
   ___P((char **msgs),
        (msgs)
char **msgs;)
{
  if (___GSTATE->setup_params.fatal_error != 0)
    ___GSTATE->setup_params.fatal_error (msgs);
  else
    {
      char *new_msgs[100];
      int i;
      new_msgs[0] = "*** FATAL ERROR -- ";
      for (i=0; i<100-2; i++)
        {
          if (msgs[i] == 0)
            break;
          new_msgs[i+1] = msgs[i];
        }
      new_msgs[i+1] = "\n";
      new_msgs[i+2] = 0;
      ___display_error (new_msgs);
    }

  ___exit_process (___EXIT_CODE_SOFTWARE);
}


void ___display_error
   ___P((char **msgs),
        (msgs)
char **msgs;)
{
  if (___GSTATE->setup_params.display_error != 0)
    ___GSTATE->setup_params.display_error (msgs);
  else if (___DEBUG_SETTINGS_LEVEL(___GSTATE->setup_params.debug_settings) > 0)
    {
      while (*msgs != 0)
        {
          char *msg = *msgs++;
          int len = 0;
          while (msg[len] != '\0')
            len++;
          ___fwrite (msg, 1, len, ___stderr); /* ignore error */
        }
    }
}


 ___SIZE_T ___write_console_fallback
   ___P((void *buf,
         ___SIZE_T size),
        (buf,
         size)
void *buf;
___SIZE_T size;)
{
#ifdef USE_syslog

  char line_buf[128];
  int line_len = 0;
  ___SIZE_T i = 0;
  char *b = ___CAST(char*,buf);

  while (i < size)
    {
      char c;
      if (line_len == sizeof(line_buf)-1 ||
          (c = b[i++]) == '\n')
        {
          line_buf[line_len] = '\0';
          syslog (LOG_ERR, "%s", line_buf);
          line_len = 0;
        }
      else
        line_buf[line_len++] = c;
    }

  if (line_len > 0)
    {
      line_buf[line_len] = '\0';
      syslog (LOG_ERR, "%s", line_buf);
    }

#endif

#ifndef USE_syslog

  ___fwrite (buf, 1, size, ___stderr); /* ignore error */

#endif

  return size;
}


/* Conversion of OS error codes to Scheme error codes. */


___HIDDEN char *error_number_to_string_r
   ___P((int code,
         char *buf,
         ___SIZE_T buf_size),
        (code,
         buf,
         buf_size)
int code;
char *buf;
___SIZE_T buf_size;)
{
  static const char txt[] = "Error code ";
  char *p1 = buf + buf_size;
  const char *p2;
  int n;

  if (buf_size < sizeof (txt) + 20)
    {
      if (buf_size > 0)
        buf[0] = '\0';
      return buf;
    }

  if (code < 0)
    n = code;
  else
    n = -code;

  *--p1 = '\0';

  do
    {
      *--p1 = '0' + (n/10 * 10 - n);
      n /= 10;
    } while (n != 0);

  if (code < 0)
    *--p1 = '-';

  p2 = txt + sizeof (txt) - 1;

  while (p2 != txt)
    *--p1 = *--p2;

  return p1;
}


#ifdef USE_errno


___HIDDEN char *errno_to_string_r
   ___P((int code,
         char *buf,
         ___SIZE_T buf_size),
        (code,
         buf,
         buf_size)
int code;
char *buf;
___SIZE_T buf_size;)
{
#ifdef USE_strerror
#if defined(__GLIBC__) && (!defined(__USE_XOPEN2K) || defined(__USE_GNU))
  char *msg = strerror_r (code, buf, buf_size);
  return msg != NULL ? msg : error_number_to_string_r (code, buf, buf_size);
#elif defined(_WIN32)
  if (strerror_s (buf, buf_size, code) == 0)
    return buf;
  return error_number_to_string_r (code, buf, buf_size);
#elif defined(__APPLE__) || defined(__linux__) || defined(__FreeBSD__) || defined(__NetBSD__) || defined(__OpenBSD__) || (defined(_POSIX_C_SOURCE) && _POSIX_C_SOURCE >= 200112L)
  if (strerror_r (code, buf, buf_size) == 0)
    return buf;
  return error_number_to_string_r (code, buf, buf_size);
#else
  return strerror (code);
#endif
#else

  return error_number_to_string_r (code, buf, buf_size);

#endif
}


#ifdef ___DEBUG_LOG
___SCMOBJ ___err_code_from_errno_debug
   ___P((int lineno,
         char *file),
        (lineno,
         file)
int lineno;
char *file;)
#else
___SCMOBJ ___err_code_from_errno ___PVOID
#endif
{
  int e = errno;

#ifdef ___DEBUG_LOG
  {
    char err_buf[___ERR_MAX_LENGTH+1];
    ___printf ("*** OS ERROR AT \"%s\"@%d.1 -- errno=%d (%s)\n",
               file,
               lineno,
               e,
               errno_to_string_r (e, err_buf, sizeof (err_buf)));
  }
#endif

  if (e == 0)
    return ___FIX(___UNKNOWN_ERR);

  return ___FIX(___ERRNO_ERR(e));
}


#endif


#ifdef USE_h_errno


___HIDDEN const char *h_errno_to_string
   ___P((int code),
        (code)
int code;)
{
#ifdef USE_hstrerror

  return hstrerror (code);

#else

  static char *h_errno_messages[] =
  {
    "Resolver Error 0 (no error)",
    "Unknown host",
    "Host name lookup failure",
    "Unknown server error",
    "No address associated with name"
  };

  if (code >= 0 && code <= 4)
    return h_errno_messages[code];

  return "Unknown resolver error";

#endif
}


#ifdef ___DEBUG_LOG
___SCMOBJ ___err_code_from_h_errno_debug
   ___P((int lineno,
         char *file),
        (lineno,
         file)
int lineno;
char *file;)
#else
___SCMOBJ ___err_code_from_h_errno ___PVOID
#endif
{
  int e = h_errno;

#ifdef ___DEBUG_LOG
  ___printf ("*** OS ERROR AT \"%s\"@%d.1 -- h_errno=%d (%s)\n",
             file,
             lineno,
             e,
             h_errno_to_string (e));
#endif

  if (e == NETDB_INTERNAL)
    return err_code_from_errno ();

#ifdef NETDB_WORKS_PROPERLY

  if (e == NETDB_SUCCESS)
    return ___FIX(___UNKNOWN_ERR);

#else

  /* 
   * Linux sometimes returns NETDB_SUCCESS when it should return
   * NETDB_INTERNAL.
   */

  if (e == NETDB_SUCCESS)
    return err_code_from_errno ();

#endif

  return ___FIX(___H_ERRNO_ERR(e));
}


#endif


#ifdef USE_getaddrinfo


___HIDDEN const char *gai_code_to_string
   ___P((int code),
        (code)
int code;)
{
#ifdef ___OS_WIN32
  return gai_strerrorA (code);
#else
  return gai_strerror (code);
#endif
}


#ifdef ___DEBUG_LOG
___SCMOBJ ___err_code_from_gai_code_debug
   ___P((int code,
         int lineno,
         char *file),
        (code,
         lineno,
         file)
int code;
int lineno;
char *file;)
#else
___SCMOBJ ___err_code_from_gai_code
   ___P((int code),
        (code)
int code;)
#endif
{
  ___ERR_CODE e;

#ifdef EAI_SYSTEM
  if (code == EAI_SYSTEM)
    e = err_code_from_errno ();
  else
#endif

    e = ___GAI_CODE_ERR(code);

#ifdef ___DEBUG_LOG
  ___printf ("*** OS ERROR AT \"%s\"@%d.1 -- gai_code=%d (%s)\n",
             file,
             lineno,
             code,
             gai_code_to_string (code));
#endif

  return ___FIX(e);
}


#endif


#ifdef USE_OPENSSL

___HIDDEN const char *tls_error_to_string
   ___P((int code),
        (code)
int code;)
{

  static char *tls_messages[] =
    {
      "OpenSSL library version mismatch",
      "Error initializing TLS library",
      "Wrong TLS version",
      "TLS protocol security alert. Aborting.",
      "Not enough entropy in the pool",
      "Server mode context expected",
      "Library version does not support empty fragment insertion",
      "Library version does not support Diffie-Hellman key exchange",
      "Library version does not support elliptic curves",
      "Diffie-Hellman parameters internal error",
      "Error reading Diffie-Hellman parameters from file",
      "Elliptic curve internal error",
      "Unknown Elliptic Curve name",
      "Error reading Certificate Authorities file",
      "Certificate file error",
      "Private key file error",
      "Private key and Certificate don't match",
    };

  /* Codes between 65000 and 65536 are reserved for high-level TLS errors, below
     are library-specific codes. Since we are dealing here only with high-level
     errors, we need to offset the error to use it as index. */
  int generic_err_code = code - 65000;
  if (generic_err_code >= 0 && generic_err_code < sizeof (tls_messages) / sizeof (*tls_messages))
    {
      return tls_messages[generic_err_code];
    }

  return "Unknown resolver error";

}

#endif


#ifdef USE_GetLastError


#ifdef ___DEBUG_LOG
___SCMOBJ ___err_code_from_GetLastError_debug
   ___P((int lineno,
         char *file),
        (lineno,
         file)
int lineno;
char *file;)
#else
___SCMOBJ ___err_code_from_GetLastError ___PVOID
#endif
{
  DWORD e = GetLastError ();

#ifdef ___DEBUG_LOG
  char buf[___ERR_MAX_LENGTH+1];
  DWORD len = FormatMessageA
                (FORMAT_MESSAGE_FROM_SYSTEM|FORMAT_MESSAGE_MAX_WIDTH_MASK,
                 NULL,
                 e,
                 MAKELANGID(LANG_NEUTRAL,SUBLANG_DEFAULT),
                 buf,
                 ___ERR_MAX_LENGTH,
                 NULL);
  ___printf ("*** OS ERROR AT \"%s\"@%d.1 -- GetLastError=%d (%s)\n",
             file,
             lineno,
             ___CAST(int,e),
             buf);
#endif

  if (e == NO_ERROR)
    return ___FIX(___UNKNOWN_ERR);

  if (e == ERROR_FILE_NOT_FOUND || e == ERROR_PATH_NOT_FOUND)
    return ___ERR_CODE_ENOENT;

  if (e == ERROR_ALREADY_EXISTS || e == ERROR_FILE_EXISTS)
    return ___ERR_CODE_EEXIST;

  if (e == ERROR_ACCESS_DENIED)
    return ___ERR_CODE_EACCES;

  return ___FIX(___WIN32_ERR(e));
}


#endif


#ifdef USE_WSAGetLastError


#ifdef ___DEBUG_LOG
___SCMOBJ ___err_code_from_WSAGetLastError_debug
   ___P((int lineno,
         char *file),
        (lineno,
         file)
int lineno;
char *file;)
#else
___SCMOBJ ___err_code_from_WSAGetLastError ___PVOID
#endif
{
  DWORD e = WSAGetLastError ();

#ifdef ___DEBUG_LOG
  char buf[___ERR_MAX_LENGTH+1];
  DWORD len = FormatMessageA
                (FORMAT_MESSAGE_FROM_SYSTEM|FORMAT_MESSAGE_MAX_WIDTH_MASK,
                 NULL,
                 e,
                 MAKELANGID(LANG_NEUTRAL,SUBLANG_DEFAULT),
                 buf,
                 ___ERR_MAX_LENGTH,
                 NULL);
  ___printf ("*** OS ERROR AT \"%s\"@%d.1 -- WSAGetLastError=%d (%s)\n",
             file,
             lineno,
             ___CAST(int,e),
             buf);
#endif

  if (e == NO_ERROR)
    return ___FIX(___UNKNOWN_ERR);

  if (e == WSAEWOULDBLOCK)
    return ___ERR_CODE_EAGAIN;

  return ___FIX(___WIN32_ERR(e));
}


#endif


#ifdef USE_OSErr


___HIDDEN char *OSErr_to_string_r
   ___P((int code,
         char *buf,
         ___SIZE_T buf_size),
        (code,
         buf,
         buf_size)
int code;
char *buf;
___SIZE_T buf_size;)
{
  return error_number_to_string_r (code, buf, buf_size);
}


#ifdef ___DEBUG_LOG
___SCMOBJ ___err_code_from_OSErr_debug
   ___P((OSErr e,
         char *file,
         int lineno),
        (e,
         lineno,
         file)
OSErr e;
int lineno;
char *file;)
#else
___SCMOBJ ___err_code_from_OSErr
   ___P((OSErr e),
        (e)
OSErr e;)
#endif
{
#ifdef ___DEBUG_LOG
  {
    char err_buf[64];
    ___printf ("*** OS ERROR AT \"%s\"@%d.1 -- OSErr=%d (%s)\n",
               file,
               lineno,
               e,
               OSErr_to_string_r (e, err_buf, sizeof (err_buf)));
  }
#endif

  if (e == noErr)
    return ___FIX(___UNKNOWN_ERR);

  return ___FIX(___OSERR_ERR(e));
}


#endif


/* Conversion of Scheme error codes to error messages. */


___HIDDEN char *c_type_name_table[] =
{
  "int8",
  "unsigned-int8",
  "int16",
  "unsigned-int16",
  "int32",
  "unsigned-int32",
  "int64",
  "unsigned-int64",
  "float32",
  "float64",
  "char",
  "signed-char",
  "unsigned-char",
  "ISO-8859-1",
  "UCS-2",
  "UCS-4",
  "wchar_t",
  "size_t",
  "ssize_t",
  "ptrdiff_t",
  "short",
  "unsigned-short",
  "int",
  "unsigned-int",
  "long",
  "unsigned-long",
  "long-long",
  "unsigned-long-long",
  "float",
  "double",
  "struct",
  "union",
  "type",
  "pointer",
  "nonnull-pointer",
  "function",
  "nonnull-function",
  "bool",
  "char-string",
  "nonnull-char-string",
  "nonnull-char-string-list",
  "ISO-8859-1-string",
  "nonnull-ISO-8859-1-string",
  "nonnull-ISO-8859-1-string-list",
  "UTF-8-string",
  "nonnull-UTF-8-string",
  "nonnull-UTF-8-string-list",
  "UTF-16-string",
  "nonnull-UTF-16-string",
  "nonnull-UTF-16-string-list",
  "UCS-2-string",
  "nonnull-UCS-2-string",
  "nonnull-UCS-2-string-list",
  "UCS-4-string",
  "nonnull-UCS-4-string",
  "nonnull-UCS-4-string-list",
  "wchar_t-string",
  "nonnull-wchar_t-string",
  "nonnull-wchar_t-string-list",
  "VARIANT",
  "(heap overflow)"
};


