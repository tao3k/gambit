/*---------------------------------------------------------------------------*/

/* Shell module initialization/finalization. */


___SCMOBJ ___setup_shell_module ___PVOID
{
  if (___shell_mod.refcount++ == 0)
    {
#ifdef USE_environ

      ___shell_mod.environ_unused_at_end = 0;
      ___shell_mod.environ_was_extended = 0;

#endif
    }

  return ___FIX(___NO_ERR);
}


void ___cleanup_shell_module ___PVOID
{
  if (--___shell_mod.refcount == 0)
    {
#ifdef USE_environ

      if (___shell_mod.environ_was_extended)
        ___FREE_MEM(environ);

#endif
    }
}


/*---------------------------------------------------------------------------*/
