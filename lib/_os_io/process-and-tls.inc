/*---------------------------------------------------------------------------*/

/* Process stream device */

typedef struct ___device_process_struct
  {
    ___device_pipe base;

#ifdef USE_POSIX
    pid_t pid;  /* pid of the process */
#endif

#ifdef USE_WIN32
    PROCESS_INFORMATION pi;  /* process information */
#endif

    int status;          /* process status */
    ___BOOL got_status;  /* was the status retrieved? */
    ___BOOL cleanuped;   /* has process been cleaned-up? */
    int event_check_interval_nsecs;  /* interval between event checks */
  } ___device_process;

typedef struct ___device_process_vtbl_struct
  {
    ___device_stream_vtbl base;
  } ___device_process_vtbl;

___HIDDEN int ___device_process_kind
   ___P((___device *self),
        (self)
___device *self;)
{
  return ___PROCESS_DEVICE_KIND;
}

___SCMOBJ ___device_process_cleanup
   ___P((___device_process *dev),
        (dev)
___device_process *dev;)
{
  if (!dev->cleanuped)
    {
      dev->cleanuped = 1;

#ifdef USE_POSIX
#endif

#ifdef USE_WIN32

      CloseHandle (dev->pi.hProcess); /* ignore error */
      CloseHandle (dev->pi.hThread); /* ignore error */

#endif
    }

  return ___FIX(___NO_ERR);
}


___SCMOBJ ___device_process_status_set
   ___P((___device_process *dev,
         int status),
        (dev,
         status)
___device_process *dev;
int status;)
{
  ___SCMOBJ e = ___FIX(___NO_ERR);

  if (!dev->got_status)
    {
      dev->status = status;
      dev->got_status = 1;
      e = ___device_process_cleanup (dev); /* ignore error */
    }

  return e;
}


___SCMOBJ ___device_process_status_poll
   ___P((___device_process *dev),
        (dev)
___device_process *dev;)
{
#ifdef USE_POSIX

  /*
   * Poll this specific child PID under process_reap_mutex rather than calling
   * waitpid(-1) in sigchld_signal_handler.  Under SMP (P > 1), pthread_sigmask
   * only blocks SIGCHLD on the spawning thread; a wildcard waitpid(-1) on a
   * sibling thread could steal and discard a child's status before its device
   * is registered in dgroup->list, hanging process-status forever.
   */

  if (process_reap_mutex_ready)
    ___MUTEX_LOCK (process_reap_mutex);

  if (!dev->got_status && dev->pid > 0)
    {
      int status;
      pid_t r = ___waitpid_no_EINTR (dev->pid, &status, WNOHANG);

      if (r == dev->pid && (WIFEXITED(status) || WIFSIGNALED(status)))
        ___device_process_status_set (dev, status); /* ignore error */
    }

  if (___WORD_LOAD_ACQUIRE (&sigchld_pending) != 0 && orphan_pid_list != NULL)
    {
      ___WORD_STORE_RELAXED (&sigchld_pending, 0);
      drain_orphan_pids_locked ();
    }

  if (process_reap_mutex_ready)
    ___MUTEX_UNLOCK (process_reap_mutex);

#endif

#ifdef USE_WIN32

  if (!dev->got_status)
    {
      DWORD status;

      if (!GetExitCodeProcess (dev->pi.hProcess, &status))
        return err_code_from_GetLastError ();

      if (status != STILL_ACTIVE)
        ___device_process_status_set (dev, status << 8); /* ignore error */
    }

#endif

  return ___FIX(___NO_ERR);
}

___HIDDEN ___BOOL device_process_has_status
   ___P((___device_process *dev),
        (dev)
___device_process *dev;)
{
  ___BOOL got;
#ifdef USE_POSIX
  if (process_reap_mutex_ready)
    ___MUTEX_LOCK (process_reap_mutex);
  got = dev->got_status;
  if (process_reap_mutex_ready)
    ___MUTEX_UNLOCK (process_reap_mutex);
#else
  got = dev->got_status;
#endif
  return got;
}

___HIDDEN ___SCMOBJ ___device_process_close_raw_virt
   ___P((___device_stream *self,
         int direction),
        (self,
         direction)
___device_stream *self;
int direction;)
{
  ___device_process *d = ___CAST(___device_process*,self);
  ___SCMOBJ e = ___device_pipe_close_raw_virt (self, direction);

  if (e == ___FIX(___NO_ERR))
    {
      if (d->base.base.base.read_stage == ___STAGE_CLOSED &&
          d->base.base.base.write_stage == ___STAGE_CLOSED)
        ___device_process_status_poll (d); /* ignore error */
    }

  return e;
}

___HIDDEN ___SCMOBJ ___device_process_select_raw_virt
   ___P((___device_stream *self,
         int for_op,
         int i,
         int pass,
         ___device_select_state *state),
        (self,
         for_op,
         i,
         pass,
         state)
___device_stream *self;
int for_op;
int i;
int pass;
___device_select_state *state;)
{
  ___device_process *d = ___CAST(___device_process*,self);

  if (for_op != FOR_EVENT)
    return ___device_pipe_select_raw_virt (self, for_op, i, pass, state);

  ___device_process_status_poll (d); /* ignore error */

  if (pass == ___SELECT_PASS_1)
    {
      if (device_process_has_status (d))
        state->timeout = ___time_mod.time_neg_infinity;
      else
        {
          int interval = d->event_check_interval_nsecs * 6 / 5;
          if (interval < 1000000)
            interval = 1000000; /* min interval = 0.001 secs */
          else if (interval > 50000000)
            interval = 50000000; /* max interval = 0.05 sec */
          d->event_check_interval_nsecs = interval;
          ___device_select_add_relative_timeout (state, i, interval * 1e-9);
        }
      return ___FIX(___SELECT_SETUP_DONE);
    }

  /* pass == ___SELECT_PASS_CHECK */

  if (device_process_has_status (d))
    state->devs[i] = NULL;

  return ___FIX(___NO_ERR);
}

___HIDDEN ___SCMOBJ ___device_process_release_raw_virt
   ___P((___device_stream *self),
        (self)
___device_stream *self;)
{
  ___device_process *d = ___CAST(___device_process*,self);
  ___SCMOBJ e1 = ___device_pipe_release_raw_virt (self);
  ___SCMOBJ e2;
#ifdef USE_POSIX
  ___device_process_status_poll (d); /* ignore error */
  if (process_reap_mutex_ready)
    ___MUTEX_LOCK (process_reap_mutex);
  if (!d->got_status && d->pid > 0)
    {
      ___orphan_pid_node *node =
        ___CAST(___orphan_pid_node*,___ALLOC_MEM(sizeof (___orphan_pid_node)));
      if (node != NULL)
        {
          node->pid = d->pid;
          node->next = orphan_pid_list;
          orphan_pid_list = node;
        }
    }
  if (process_reap_mutex_ready)
    ___MUTEX_UNLOCK (process_reap_mutex);
#endif
  e2 = ___device_process_cleanup (d);
  if (e1 == ___FIX(___NO_ERR))
    e1 = e2;
  return e1;
}

___HIDDEN ___SCMOBJ ___device_process_force_output_raw_virt
   ___P((___device_stream *self,
         int level),
        (self,
         level)
___device_stream *self;
int level;)
{
  return ___device_pipe_force_output_raw_virt (self, level);
}

___HIDDEN ___SCMOBJ ___device_process_seek_raw_virt
   ___P((___device_stream *self,
         ___stream_index *pos,
         int whence),
        (self,
         pos,
         whence)
___device_stream *self;
___stream_index *pos;
int whence;)
{
  return ___device_pipe_seek_raw_virt (self, pos, whence);
}

___HIDDEN ___SCMOBJ ___device_process_read_raw_virt
   ___P((___device_stream *self,
         ___U8 *buf,
         ___stream_index len,
         ___stream_index *len_done),
        (self,
         buf,
         len,
         len_done)
___device_stream *self;
___U8 *buf;
___stream_index len;
___stream_index *len_done;)
{
  return ___device_pipe_read_raw_virt (self, buf, len, len_done);
}

___HIDDEN ___SCMOBJ ___device_process_write_raw_virt
   ___P((___device_stream *self,
         ___U8 *buf,
         ___stream_index len,
         ___stream_index *len_done),
        (self,
         buf,
         len,
         len_done)
___device_stream *self;
___U8 *buf;
___stream_index len;
___stream_index *len_done;)
{
  return ___device_pipe_write_raw_virt (self, buf, len, len_done);
}

___HIDDEN ___SCMOBJ ___device_process_width_virt
   ___P((___device_stream *self),
        (self)
___device_stream *self;)
{
  return ___FIX(80);
}

___HIDDEN ___SCMOBJ ___device_process_default_options_virt
   ___P((___device_stream *self),
        (self)
___device_stream *self;)
{
  return ___device_pipe_default_options_virt (self);
}


___HIDDEN ___SCMOBJ ___device_process_options_set_virt
   ___P((___device_stream *self,
         ___SCMOBJ options),
        (self,
         options)
___device_stream *self;
___SCMOBJ options;)
{
  return ___device_pipe_options_set_virt (self, options);
}


___HIDDEN ___device_process_vtbl ___device_process_table =
{
  {
    {
      ___device_process_kind,
      ___device_stream_select_virt,
      ___device_stream_release_virt,
      ___device_stream_force_output_virt,
      ___device_stream_close_virt
    },
    ___device_process_select_raw_virt,
    ___device_process_release_raw_virt,
    ___device_process_force_output_raw_virt,
    ___device_process_close_raw_virt,
    ___device_process_seek_raw_virt,
    ___device_process_read_raw_virt,
    ___device_process_write_raw_virt,
    ___device_process_width_virt,
    ___device_process_default_options_virt,
    ___device_process_options_set_virt
  }
};

#ifdef USE_POSIX

___SCMOBJ ___device_process_setup_from_pid
   ___P((___device_process **dev,
         ___device_group *dgroup,
         pid_t pid,
         int fd_stdin,
         int fd_stdout,
         int direction),
        (dev,
         dgroup,
         pid,
         fd_stdin,
         fd_stdout,
         direction)
___device_process **dev;
___device_group *dgroup;
pid_t pid;
int fd_stdin;
int fd_stdout;
int direction;)
{
  ___device_process *d;

#ifdef USE_FDSET_RESIZING

  if (!___fdset_resize (fd_stdin, fd_stdout))
    return ___FIX(___HEAP_OVERFLOW_ERR);

#endif

  d = ___CAST(___device_process*,
              ___ALLOC_MEM(sizeof (___device_process)));

  if (d == NULL)
    return ___FIX(___HEAP_OVERFLOW_ERR);

  /*
   * Setup file descriptors to perform nonblocking I/O.
   */

  if ((fd_stdout >= 0 &&
       (direction & ___DIRECTION_RD) &&
       (___set_fd_blocking_mode (fd_stdout, 0) < 0)) ||
      (fd_stdin >= 0 &&
       (direction & ___DIRECTION_WR) &&
       (___set_fd_blocking_mode (fd_stdin, 0) < 0)))
    {
      ___SCMOBJ e = err_code_from_errno ();
      ___FREE_MEM(d);
      return e;
    }

  d->base.base.base.vtbl = &___device_process_table;
  d->base.fd_rd = fd_stdout;
  d->base.fd_wr = fd_stdin;
  d->base.poll_interval_nsecs = 0; /* writing end already opened */
  d->pid = pid;
  d->status = -1;
  d->got_status = 0;
  d->cleanuped = 0;
  d->event_check_interval_nsecs = 0;

  *dev = d;

  return ___device_stream_setup
           (&d->base.base,
            dgroup,
            direction,
            0, /* no specific io_settings */
            0);
}

#endif

#ifdef USE_WIN32

___SCMOBJ ___device_process_setup_from_process
   ___P((___device_process **dev,
         ___device_group *dgroup,
         PROCESS_INFORMATION pi,
         HANDLE hstdin,
         HANDLE hstdout,
         int direction),
        (dev,
         dgroup,
         pi,
         hstdin,
         hstdout,
         direction)
___device_process **dev;
___device_group *dgroup;
PROCESS_INFORMATION pi;
HANDLE hstdin;
HANDLE hstdout;
int direction;)
{
  ___device_process *d;

  d = ___CAST(___device_process*,
              ___ALLOC_MEM(sizeof (___device_process)));

  if (d == NULL)
    return ___FIX(___HEAP_OVERFLOW_ERR);

  d->base.base.base.vtbl = &___device_process_table;
  d->base.h_rd = hstdout;
  d->base.h_wr = hstdin;
  d->base.poll_interval_nsecs = 0; /* writing end already opened */
  d->pi = pi;
  d->status = -1;
  d->got_status = 0;
  d->cleanuped = 0;
  d->event_check_interval_nsecs = 0;

  *dev = d;

  return ___device_stream_setup
           (&d->base.base,
            dgroup,
            direction,
            0, /* no specific io_settings */
            0);
}

#endif


/*---------------------------------------------------------------------------*/

#ifdef USE_NETWORKING

/* TLS support */

#ifdef USE_OPENSSL

___HIDDEN int openssl_initialized = 0;


/* TLS context */

typedef struct ___tls_context_t
{
  /* TLS protocol options */
  ___U16 min_tls_version;
  ___U16 options;

  /* Client and Server options */
  char *certificate_path;
  char *private_key_path;

  /* Server-only options */
  char *dh_params_path;
  char *elliptic_curve_name;
  char *client_ca_path;

  /* OpenSSL context */
  SSL_CTX *tls_ctx;
} ___tls_context;

___SCMOBJ ___release_rc_tls_context
   ___P((void *x),
        (x)
void *x;)
{
  ___tls_context *c = ___CAST(___tls_context*, x);

  if (c->certificate_path != NULL)
    ___release_string (c->certificate_path);
  if (c->private_key_path != NULL)
    ___release_string (c->private_key_path);
  if (c->dh_params_path != NULL)
    ___release_string (c->dh_params_path);
  if (c->elliptic_curve_name != NULL)
    ___release_string (c->elliptic_curve_name);
  if (c->client_ca_path != NULL)
    ___release_string (c->client_ca_path);

  if (c->tls_ctx != NULL)
    SSL_CTX_free (c->tls_ctx);

  ___release_rc(c);

  return ___FIX(___NO_ERR);
}

/* Fix for vulnerability http://www.cvedetails.com/cve/CVE-2009-3555/ */
#if OPENSSL_VERSION_NUMBER < 0x009080cfL

___HIDDEN void server_tls_info_callback
   ___P((const SSL *tls, int where, int ret),
        (tls, where, ret)
const SSL *tls;
int where;
int ret;)
{
  if (0 != (where & SSL_CB_HANDSHAKE_START))
    {
      ___device_tcp_client *dev = SSL_get_app_data(tls);
      ++dev->renegotiations;
    }
}

#endif

#ifndef OPENSSL_NO_DH

/* 1024-bit MODP Group with 160-bit prime order subgroup (RFC5114)
 * -----BEGIN DH PARAMETERS-----
 * MIIBDAKBgQCxC4+WoIDgHd6S3l6uXVTsUsmfvPsGo8aaap3KUtI7YWBz4oZ1oj0Y
 * mDjvHi7mUsAT7LSuqQYRIySXXDzUm4O/rMvdfZDEvXCYSI6cIZpzck7/1vrlZEc4
 * +qMaT/VbzMChUa9fDci0vUW/N982XBpl5oz9p21NpwjfH7K8LkpDcQKBgQCk0cvV
 * w/00EmdlpELvuZkF+BBN0lisUH/WQGz/FCZtMSZv6h5cQVZLd35pD1UE8hMWAhe0
 * sBuIal6RVH+eJ0n01/vX07mpLuGQnQ0iY/gKdqaiTAh6CR9THb8KAWm2oorWYqTR
 * jnOvoy13nVkY0IvIhY9Nzvl8KiSFXm7rIrOy5QICAKA=
 * -----END DH PARAMETERS-----
 */
___HIDDEN const unsigned char dh1024_p[]={
  0xB1,0x0B,0x8F,0x96,0xA0,0x80,0xE0,0x1D,0xDE,0x92,0xDE,0x5E,
  0xAE,0x5D,0x54,0xEC,0x52,0xC9,0x9F,0xBC,0xFB,0x06,0xA3,0xC6,
  0x9A,0x6A,0x9D,0xCA,0x52,0xD2,0x3B,0x61,0x60,0x73,0xE2,0x86,
  0x75,0xA2,0x3D,0x18,0x98,0x38,0xEF,0x1E,0x2E,0xE6,0x52,0xC0,
  0x13,0xEC,0xB4,0xAE,0xA9,0x06,0x11,0x23,0x24,0x97,0x5C,0x3C,
  0xD4,0x9B,0x83,0xBF,0xAC,0xCB,0xDD,0x7D,0x90,0xC4,0xBD,0x70,
  0x98,0x48,0x8E,0x9C,0x21,0x9A,0x73,0x72,0x4E,0xFF,0xD6,0xFA,
  0xE5,0x64,0x47,0x38,0xFA,0xA3,0x1A,0x4F,0xF5,0x5B,0xCC,0xC0,
  0xA1,0x51,0xAF,0x5F,0x0D,0xC8,0xB4,0xBD,0x45,0xBF,0x37,0xDF,
  0x36,0x5C,0x1A,0x65,0xE6,0x8C,0xFD,0xA7,0x6D,0x4D,0xA7,0x08,
  0xDF,0x1F,0xB2,0xBC,0x2E,0x4A,0x43,0x71,
};

___HIDDEN const unsigned char dh1024_g[]={
  0xA4,0xD1,0xCB,0xD5,0xC3,0xFD,0x34,0x12,0x67,0x65,0xA4,0x42,
  0xEF,0xB9,0x99,0x05,0xF8,0x10,0x4D,0xD2,0x58,0xAC,0x50,0x7F,
  0xD6,0x40,0x6C,0xFF,0x14,0x26,0x6D,0x31,0x26,0x6F,0xEA,0x1E,
  0x5C,0x41,0x56,0x4B,0x77,0x7E,0x69,0x0F,0x55,0x04,0xF2,0x13,
  0x16,0x02,0x17,0xB4,0xB0,0x1B,0x88,0x6A,0x5E,0x91,0x54,0x7F,
  0x9E,0x27,0x49,0xF4,0xD7,0xFB,0xD7,0xD3,0xB9,0xA9,0x2E,0xE1,
  0x90,0x9D,0x0D,0x22,0x63,0xF8,0x0A,0x76,0xA6,0xA2,0x4C,0x08,
  0x7A,0x09,0x1F,0x53,0x1D,0xBF,0x0A,0x01,0x69,0xB6,0xA2,0x8A,
  0xD6,0x62,0xA4,0xD1,0x8E,0x73,0xAF,0xA3,0x2D,0x77,0x9D,0x59,
  0x18,0xD0,0x8B,0xC8,0x85,0x8F,0x4D,0xCE,0xF9,0x7C,0x2A,0x24,
  0x85,0x5E,0x6E,0xEB,0x22,0xB3,0xB2,0xE5,
};

#endif

/* This option was introduced in OpenSSL v0.9.9 */
#if OPENSSL_VERSION_NUMBER >= 0x00909000L && !defined SSL_OP_NO_COMPRESSION
#define SSL_OP_NO_COMPRESSION 0
#endif


#ifdef USE_WIN32

#define ___OPENSSL_PATH_CE_SELECT(latin1,utf8,ucs2,ucs4,wchar,native) utf8

#else

#define ___OPENSSL_PATH_CE_SELECT(latin1,utf8,ucs2,ucs4,wchar,native) \
___PATH_CE_SELECT(latin1,utf8,ucs2,ucs4,wchar,native)

#endif


___SCMOBJ ___os_make_tls_context
   ___P((___SCMOBJ min_tls_version,
         ___SCMOBJ options,
         ___SCMOBJ certificate_path,
         ___SCMOBJ private_key_path,
         ___SCMOBJ dh_params_path,
         ___SCMOBJ elliptic_curve_name,
         ___SCMOBJ client_ca_path),
        (min_tls_version,
         options,
         certificate_path,
         private_key_path,
         dh_params_path,
         elliptic_curve_name,
         client_ca_path)
___SCMOBJ min_tls_version;
___SCMOBJ options;
___SCMOBJ certificate_path;
___SCMOBJ private_key_path;
___SCMOBJ dh_params_path;
___SCMOBJ elliptic_curve_name;
___SCMOBJ client_ca_path;)
{
  ___SCMOBJ scm_e;
  ___SCMOBJ scm_ctx;
  int err;
  long tls_options;
  long openssl_version = 0;

  /* Server mode parameters */
#ifndef OPENSSL_NO_DH

  DH *dh;
  BIGNUM *bp, *bg;

#endif

#if OPENSSL_VERSION_NUMBER >= 0x0090800fL && !defined OPENSSL_NO_ECDH

  EC_KEY *ecdh;
  int nid;

#endif

  STACK_OF(X509_NAME) *client_ca_list = NULL;

#define OPENSSL_CHECK_ERROR(ret) \
  do {                                  \
    if ((ret) == 0)                     \
      {                                 \
        return ___FIX(___TLS_ERR(ret)); \
      }                                 \
  } while (0)

  /* TLS library Initialization */
  /* Reference for TLS initialization:
     https://github.com/lighttpd/lighttpd1.4/blob/master/src/network.c */
  if (openssl_initialized == 0)
    {
#if OPENSSL_VERSION_NUMBER >= 0x10100000L
      if (!OPENSSL_init_ssl(0, NULL))
        return ___FIX(___TLS_LIBRARY_INIT_ERR);
#else
      if (!SSL_library_init())
        return ___FIX(___TLS_LIBRARY_INIT_ERR);

      SSL_load_error_strings();
      OpenSSL_add_all_algorithms();
#endif


      /* OpenSSL version format after 0.9.3:
         MMNNFFPPS: major minor fix patch status
         The status nibble has one of the values 0 for development, 1 to e for
         betas; 1 to 14, and f for release.
         The loaded OpenSSL library must be equal or newer than the one used
         during compilation. Also, it needs to have the same Major, Minor and
         Fix parts. */
      openssl_version = SSLeay();
      if (openssl_version < OPENSSL_VERSION_NUMBER ||
          (openssl_version>>12) != (OPENSSL_VERSION_NUMBER>>12) )
        return ___FIX(___TLS_LIBRARY_VERSION_ERR);

      openssl_initialized = 1;
    }
  /* Check Entropy */
  if (RAND_status() == 0)
    return ___FIX(___TLS_NOT_ENOUGH_ENTROPY_ERR);

  /* Context initialization */
  ___tls_context *c = ___CAST(___tls_context*,
                              ___alloc_rc ( ___PSA(___PSTATE)
                                           sizeof (___tls_context)));

  if (c == NULL)
    return ___FIX(___HEAP_OVERFLOW_ERR);

  c->min_tls_version = ___INT(min_tls_version);
  c->options = ___INT(options);

  c->certificate_path = NULL;
  c->private_key_path = NULL;
  c->dh_params_path = NULL;
  c->elliptic_curve_name = NULL;
  c->client_ca_path = NULL;
  c->tls_ctx = NULL;

  if ((scm_e = ___SCMOBJ_to_STRING
                 (___PSA(___PSTATE)
                  certificate_path,
                  ___CAST(void**,&c->certificate_path),
                  3,
                  ___CE(___OPENSSL_PATH_CE_SELECT),
                  0)
       != ___FIX(___NO_ERR)) ||
      (scm_e = ___SCMOBJ_to_STRING
                 (___PSA(___PSTATE)
                  private_key_path,
                  ___CAST(void**,&c->private_key_path),
                  4,
                  ___CE(___OPENSSL_PATH_CE_SELECT),
                  0)
       != ___FIX(___NO_ERR)) ||
      (scm_e = ___SCMOBJ_to_STRING
                 (___PSA(___PSTATE)
                  dh_params_path,
                  ___CAST(void**,&c->dh_params_path),
                  5,
                  ___CE(___OPENSSL_PATH_CE_SELECT),
                  0)
       != ___FIX(___NO_ERR)) ||
      (scm_e = ___SCMOBJ_to_CHARSTRING
                 (___PSA(___PSTATE)
                  elliptic_curve_name,
                  &c->elliptic_curve_name,
                  6)
       != ___FIX(___NO_ERR)) ||
      (scm_e = ___SCMOBJ_to_STRING
                 (___PSA(___PSTATE)
                  client_ca_path,
                  ___CAST(void**,&c->client_ca_path),
                  7,
                  ___CE(___OPENSSL_PATH_CE_SELECT),
                  0)
       != ___FIX(___NO_ERR)))
    {
      ___release_rc_tls_context (c);
      return scm_e;
    }

  /* TLS Context */

  /* Server mode */
  if (c->options & ___TLS_OPTION_SERVER_MODE)
    {
      /* References for server setup:
         https://github.com/lighttpd/lighttpd1.4/blob/master/src/network.c
         https://github.com/git-mirror/nginx/commit/10e9cec1feca191ea0b00ca729be534e372bdd66#diff-0584d16332cf0d6dd9adb990a3c76a0cR566 */

      /* TLS protocol bugs: workaround options
         Ref: https://www.openssl.org/docs/ssl/SSL_CTX_set_options.html */
      tls_options =
        SSL_OP_ALL
        /* Fix for http://www.cvedetails.com/cve/CVE-2009-3555/ (use in all versions) */
        | SSL_OP_NO_SESSION_RESUMPTION_ON_RENEGOTIATION
        /* Fix against CRIME attack */
        | SSL_OP_NO_COMPRESSION;

      c->tls_ctx = SSL_CTX_new (SSLv23_server_method());
      OPENSSL_CHECK_ERROR (___CAST(___UWORD,c->tls_ctx));

      /* Required identifier for client certificate verification to work with sessions */
      OPENSSL_CHECK_ERROR (SSL_CTX_set_session_id_context
                           (c->tls_ctx,
                            ___CAST(const unsigned char*,"gambit"),
                            6));

      /* OPTION: re-activate empty fragments countermeasure against BEAST attack.
         The countermeasure breaks some TLS implementations, so it is deactivated by
         default by SSL_OP_ALL */
      if (c->options & ___TLS_OPTION_INSERT_EMPTY_FRAGMENTS)
        {
#ifdef SSL_OP_DONT_INSERT_EMPTY_FRAGMENTS

        tls_options &= ~SSL_OP_DONT_INSERT_EMPTY_FRAGMENTS;

#else

        ___release_rc_tls_context (c);
        return ___FIX(___TLS_UNSUPPORTED_EMPTY_FRAGS_ERR);

#endif
        }

      OPENSSL_CHECK_ERROR (tls_options &
                           SSL_CTX_set_options (c->tls_ctx, tls_options));

      switch (c->min_tls_version)
        {
        case 0x0303:
          OPENSSL_CHECK_ERROR ((SSL_OP_NO_TLSv1_1 &
                                SSL_CTX_set_options (c->tls_ctx,
                                                     SSL_OP_NO_TLSv1_1)));
        case 0x302:
          OPENSSL_CHECK_ERROR ((SSL_OP_NO_TLSv1 &
                                SSL_CTX_set_options (c->tls_ctx,
                                                     SSL_OP_NO_TLSv1)));
        case 0x301:
#ifndef OPENSSL_NO_SSL3
          OPENSSL_CHECK_ERROR ((SSL_OP_NO_SSLv3 &
                                SSL_CTX_set_options (c->tls_ctx,
                                                     SSL_OP_NO_SSLv3)));
        case 0x300:
#ifndef OPENSSL_NO_SSL2
          OPENSSL_CHECK_ERROR ((SSL_OP_NO_SSLv2 &
                                SSL_CTX_set_options (c->tls_ctx,
                                                     SSL_OP_NO_SSLv2)));
        case 0x200:
#endif
#endif
          break;
        default:
          return ___FIX(___TLS_WRONG_TLS_VERSION_ERR);
        }

      /* OPTION: Diffie-Hellman key exchange algorithm support */
      if (c->options & ___TLS_OPTION_USE_DIFFIE_HELLMAN)
        {
#ifndef OPENSSL_NO_DH
          /* OPTION: Provided DH parameters file */
          if (c->dh_params_path != NULL)
            {
              /* DH parameters from file */
              FILE *dh_fp;
              int err;
              dh_fp = fopen (c->dh_params_path, "r");
              if (dh_fp == NULL)
                {
                  ___release_rc_tls_context (c);
                  return ___FIX(___TLS_READ_DH_PARAMS_ERR);
                }
              dh = PEM_read_DHparams (dh_fp, NULL, NULL, NULL);
              fclose (dh_fp);
              if (dh == NULL)
                {
                  ___release_rc_tls_context (c);
                  return ___FIX(___TLS_READ_DH_PARAMS_ERR);
                }
              DH_check (dh, &err);
              if (err != 0)
                {
                  ___release_rc_tls_context (c);
                  return ___FIX(___TLS_READ_DH_PARAMS_ERR);
                }
            }
          else
            {
              /* Default DH parameters from RFC5114 */
              dh = DH_new();
              if (dh == NULL)
                {
                  ___release_rc_tls_context (c);
                  return ___FIX(___TLS_DH_PARAMS_ERR);
                }
              bp = BN_bin2bn (dh1024_p, sizeof(dh1024_p), NULL);
              bg = BN_bin2bn (dh1024_g, sizeof(dh1024_g), NULL);
              if (bp == NULL || bg == NULL)
                {
                  BN_free(bp);
                  BN_free(bg);
                  DH_free (dh);
                  ___release_rc_tls_context (c);
                  return ___FIX(___TLS_DH_PARAMS_ERR);
                }
            }
#if OPENSSL_VERSION_NUMBER >= 0x10100000L
          DH_set0_pqg(dh,bp,NULL,bg);
#else
          dh->p=bp;
          dh->g=bg;
#endif
          SSL_CTX_set_tmp_dh (c->tls_ctx, dh);
          OPENSSL_CHECK_ERROR (SSL_OP_SINGLE_DH_USE &
                               SSL_CTX_set_options (c->tls_ctx,
                                                    SSL_OP_SINGLE_DH_USE));
          if (dh != NULL)
            DH_free (dh);
#else

          ___release_rc_tls_context (c);
          return ___FIX(___TLS_UNSUPPORTED_DH_ERR);

#endif
        }

      /* OPTION: Use Elliptic-Curve Diffie-Hellman key exchange */
      if ((c->options & ___TLS_OPTION_USE_ELLIPTIC_CURVES) &&
          (c->options & ___TLS_OPTION_USE_DIFFIE_HELLMAN))
        {
#if OPENSSL_VERSION_NUMBER >= 0x0090800fL && !defined OPENSSL_NO_ECDH

          if (c->elliptic_curve_name != NULL)
            {
              /* OpenSSL only supports the "named curves" from RFC 4492,
                 section 5.1.1. */
              nid = OBJ_sn2nid (c->elliptic_curve_name);
              if (nid == 0)
                {
                  ___release_rc_tls_context (c);
                  return ___FIX(___TLS_UNKNOWN_ELLIPTIC_CURVE_ERR);
                }
            }
          else
            {
              nid = OBJ_sn2nid("prime256v1");
            }
          ecdh = EC_KEY_new_by_curve_name(nid);
          if (ecdh == NULL)
            {
              ___release_rc_tls_context (c);
              return ___FIX(___TLS_ELLIPTIC_CURVE_ERR);
            }
          SSL_CTX_set_tmp_ecdh (c->tls_ctx,ecdh);
          OPENSSL_CHECK_ERROR (SSL_OP_SINGLE_ECDH_USE &
                               SSL_CTX_set_options (c->tls_ctx,
                                                    SSL_OP_SINGLE_ECDH_USE));
          EC_KEY_free (ecdh);

#else

          ___release_rc_tls_context (c);
          return ___FIX(___TLS_UNSUPPORTED_ELLIPTIC_CURVES_ERR);

#endif
        }

      /* OPTION: Authenticate client. This requires a PEM file with accepted CAs */
      if ((c->options & ___TLS_OPTION_REQUEST_CLIENT_AUTHENTICATION) &&
          (c->client_ca_path != NULL))
        {
          client_ca_list = SSL_load_client_CA_file (c->client_ca_path);
          if (client_ca_list == NULL)
            {
              ___release_rc_tls_context (c);
              return ___FIX(___TLS_READ_CA_FILE_ERR);
            }
          SSL_CTX_set_client_CA_list(c->tls_ctx, client_ca_list);
          SSL_CTX_set_verify (c->tls_ctx,
                              SSL_VERIFY_PEER | SSL_VERIFY_FAIL_IF_NO_PEER_CERT,
                              NULL);
        }

      /* OPTION: Public certificate and private key files and verification */
      if ((c->certificate_path != NULL) &&
          (c->private_key_path != NULL))
        {
          if (SSL_CTX_use_certificate_file (c->tls_ctx,
                                            c->certificate_path,
                                            SSL_FILETYPE_PEM) <= 0)
            {
              ___release_rc_tls_context (c);
              return ___FIX(___TLS_CERTIFICATE_FILE_ERR);
            }
          if (SSL_CTX_use_PrivateKey_file
              (c->tls_ctx, c->private_key_path, SSL_FILETYPE_PEM) <= 0)
            {
              ___release_rc_tls_context (c);
              return ___FIX(___TLS_PRIVATE_KEY_FILE_ERR);
            }
          if (SSL_CTX_check_private_key (c->tls_ctx) <= 0)
            {
              ___release_rc_tls_context (c);
              return ___FIX(___TLS_PRIVATE_KEY_CERT_MISMATCH_ERR);
            }
        }

      SSL_CTX_set_mode (c->tls_ctx,
                        SSL_MODE_ENABLE_PARTIAL_WRITE
                        | SSL_MODE_ACCEPT_MOVING_WRITE_BUFFER
#ifdef SSL_MODE_RELEASE_BUFFERS
                        | SSL_MODE_RELEASE_BUFFERS
#endif
                        );

#if OPENSSL_VERSION_NUMBER < 0x009080cfL

      /* Link back device state to TLS state (used in info callback)
         Fix for vulnerability http://www.cvedetails.com/cve/CVE-2009-3555/ */
      SSL_set_app_data (c->tls, dev);
      SSL_CTX_set_info_callback (c->tls_ctx, server_tls_info_callback);

#endif
    }
  /* Client mode */
  else
    {
      /* TLS protocol bugs: workaround options
         Ref: https://www.openssl.org/docs/ssl/SSL_CTX_set_options.html */
      tls_options =
        SSL_OP_ALL |
        SSL_OP_NO_SESSION_RESUMPTION_ON_RENEGOTIATION |
        SSL_OP_NO_COMPRESSION;

      c->tls_ctx = SSL_CTX_new (SSLv23_client_method());
      OPENSSL_CHECK_ERROR (___CAST(___UWORD,c->tls_ctx));

      /* Required identifier for client certificate verification to work with
         sessions. */
      /* TODO: should this ID be unique per Gambit instance? */
      OPENSSL_CHECK_ERROR (SSL_CTX_set_session_id_context
                           (c->tls_ctx,
                            ___CAST(const unsigned char*,"gambit"),
                            6));

      /* OPTION: re-activate empty fragments (countermeasure against BEAST
         attack). The countermeasure breaks some TLS implementations, so it is
         deactivated by default by the SSL_OP_ALL flag */
      if (c->options & ___TLS_OPTION_INSERT_EMPTY_FRAGMENTS)
        {
#ifdef SSL_OP_DONT_INSERT_EMPTY_FRAGMENTS

          tls_options &= ~SSL_OP_DONT_INSERT_EMPTY_FRAGMENTS;

#else

          ___release_rc_tls_context (c);
          return ___FIX(___TLS_UNSUPPORTED_EMPTY_FRAGS_ERR);

#endif
        }

      OPENSSL_CHECK_ERROR (tls_options &
                           SSL_CTX_set_options (c->tls_ctx, tls_options));

      switch (c->min_tls_version)
        {
        case 0x0303:
          OPENSSL_CHECK_ERROR ((SSL_OP_NO_TLSv1_1 &
                                SSL_CTX_set_options (c->tls_ctx,
                                                     SSL_OP_NO_TLSv1_1)));
        case 0x302:
          OPENSSL_CHECK_ERROR ((SSL_OP_NO_TLSv1 &
                                SSL_CTX_set_options (c->tls_ctx,
                                                     SSL_OP_NO_TLSv1)));
        case 0x301:
#ifndef OPENSSL_NO_SSL3
          OPENSSL_CHECK_ERROR ((SSL_OP_NO_SSLv3 &
                                SSL_CTX_set_options (c->tls_ctx,
                                                     SSL_OP_NO_SSLv3)));
        case 0x300:
#ifndef OPENSSL_NO_SSL2
          OPENSSL_CHECK_ERROR ((SSL_OP_NO_SSLv2 &
                                SSL_CTX_set_options (c->tls_ctx,
                                                     SSL_OP_NO_SSLv2)));
        case 0x200:
#endif
#endif
          break;
        default:
          ___release_rc_tls_context (c);
          return ___FIX(___TLS_WRONG_TLS_VERSION_ERR);
        }

      /* OPTION: Public certificate and private key files and verification */
      if ((c->certificate_path != NULL) &&
          (c->private_key_path != NULL))
        {
          if (SSL_CTX_use_certificate_file (c->tls_ctx,
                                            c->certificate_path,
                                            SSL_FILETYPE_PEM) <= 0)
            {
              ___release_rc_tls_context (c);
              return ___FIX(___TLS_CERTIFICATE_FILE_ERR);
            }
          if (SSL_CTX_use_PrivateKey_file (c->tls_ctx,
                                           c->private_key_path,
                                           SSL_FILETYPE_PEM) <= 0)
            {
              ___release_rc_tls_context (c);
              return ___FIX(___TLS_PRIVATE_KEY_FILE_ERR);
            }
          if (SSL_CTX_check_private_key (c->tls_ctx) <= 0)
            {
              ___release_rc_tls_context (c);
              return ___FIX(___TLS_PRIVATE_KEY_CERT_MISMATCH_ERR);
            }
        }

      SSL_CTX_set_mode (c->tls_ctx,
                        SSL_MODE_ENABLE_PARTIAL_WRITE |
                        SSL_MODE_ACCEPT_MOVING_WRITE_BUFFER);

      /* always verify server certificate */
      SSL_CTX_set_default_verify_paths (c->tls_ctx);
      SSL_CTX_set_verify (c->tls_ctx, SSL_VERIFY_PEER, NULL);
  }

  if ((scm_e =___NONNULLPOINTER_to_SCMOBJ
               (___PSTATE,
                ___CAST(void*,c),
                ___FAL,
                ___release_rc_tls_context,
                &scm_ctx,
                ___RETURN_POS)) != ___FIX(___NO_ERR))
    {
      ___release_rc_tls_context (c);
      return scm_e;
    }

  return ___release_scmobj (scm_ctx);
}

/* TLS support functions */

___HIDDEN void clear_tls_error_queue
   ___PVOID
{
  ERR_clear_error();
}

/* TLS multithreading support */

#ifndef ___SINGLE_THREADED_VMS

___HIDDEN ___MUTEX *tls_mutex_buf = NULL;

___HIDDEN void tls_locking_function
   ___P((int mode, int n, const char * file, int line),
        (mode, n, file, line)
int mode;
int n;
const char *file;
int line;)
{
  if (mode & CRYPTO_LOCK)
    ___MUTEX_LOCK (tls_mutex_buf[n]);
  else
    ___MUTEX_UNLOCK (tls_mutex_buf[n]);
}

___HIDDEN  unsigned long tls_id_function
   ___PVOID
{
  return ((unsigned long)___THREAD_ID);
}

struct CRYPTO_dynlock_value
{
  ___MUTEX mutex;
};

___HIDDEN struct CRYPTO_dynlock_value *tls_dyn_create_function
   ___P((const char *file, int line),
        (file, line)
const char *file;
int line;)
{
  struct CRYPTO_dynlock_value *value;
  value = (struct CRYPTO_dynlock_value*)
    ___ALLOC_MEM(sizeof(struct CRYPTO_dynlock_value));

  if (!value)
    return NULL;

  ___MUTEX_INIT (value->mutex);
  return value;
}

___HIDDEN void tls_dyn_lock_function
   ___P((int mode,
         struct CRYPTO_dynlock_value *l,
         const char *file,
         int line),
        (mode, l, file, line)
int mode;
struct CRYPTO_dynlock_value *l;
const char *file;
int line;)
{
  if (mode & CRYPTO_LOCK)
    ___MUTEX_LOCK (l->mutex);
  else
    ___MUTEX_UNLOCK (l->mutex);
}

___HIDDEN void tls_dyn_destroy_function
   ___P((struct CRYPTO_dynlock_value *l,
         const char *file,
         int line),
        (l, file, line)
struct CRYPTO_dynlock_value *l;
const char *file;
int line;)
{
  ___MUTEX_DESTROY (l->mutex);
  ___FREE_MEM(l);
}

___HIDDEN int tls_threading_setup
   ___PVOID
{
  int i;
  tls_mutex_buf = (___MUTEX*)___ALLOC_MEM(CRYPTO_num_locks() * sizeof(___MUTEX));

  if (!tls_mutex_buf)
    return 0;

  for (i = 0;  i < CRYPTO_num_locks();  i++)
    ___MUTEX_INIT (tls_mutex_buf[i]);

#if OPENSSL_VERSION_NUMBER < 0x10001000L
  CRYPTO_set_id_callback (tls_id_function);
#else
  CRYPTO_THREADID_set_callback (tls_id_function);
#endif
  CRYPTO_set_locking_callback (tls_locking_function);

  CRYPTO_set_dynlock_create_callback (tls_dyn_create_function);
  CRYPTO_set_dynlock_lock_callback (tls_dyn_lock_function);
  CRYPTO_set_dynlock_destroy_callback (tls_dyn_destroy_function);

  return 1;
}

___HIDDEN int tls_threading_cleanup
   ___PVOID
{
  int i;

  if (!tls_mutex_buf)
    return 0;

#if OPENSSL_VERSION_NUMBER < 0x10001000L
  CRYPTO_set_id_callback (NULL);
#else
  CRYPTO_THREADID_set_callback (NULL);
#endif
  CRYPTO_set_locking_callback (NULL);

  CRYPTO_set_dynlock_create_callback (NULL);
  CRYPTO_set_dynlock_lock_callback (NULL);
  CRYPTO_set_dynlock_destroy_callback (NULL);

  for (i = 0; i < CRYPTO_num_locks(); i++)
    ___MUTEX_DESTROY (tls_mutex_buf[i]);

  ___FREE_MEM(tls_mutex_buf);
  tls_mutex_buf = NULL;

  return 1;
}

#endif
#endif
#endif


#if !defined (USE_OPENSSL) || !defined (USE_NETWORKING)

typedef void ___tls_context;

___SCMOBJ ___os_make_tls_context
   ___P((___SCMOBJ min_tls_version,
         ___SCMOBJ options,
         ___SCMOBJ certificate_path,
         ___SCMOBJ private_key_path,
         ___SCMOBJ dh_params_path,
         ___SCMOBJ elliptic_curve_name,
         ___SCMOBJ client_ca_path),
        (min_tls_version,
         options,
         certificate_path,
         private_key_path,
         dh_params_path,
         elliptic_curve_name,
         client_ca_path)
___SCMOBJ min_tls_version;
___SCMOBJ options;
___SCMOBJ certificate_path;
___SCMOBJ private_key_path;
___SCMOBJ dh_params_path;
___SCMOBJ elliptic_curve_name;
___SCMOBJ client_ca_path;)
{
  return ___FIX(___UNIMPL_ERR);
}

#endif


