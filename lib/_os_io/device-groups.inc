/*---------------------------------------------------------------------------*/


___io_module ___io_mod =
{
  0,
  0

#ifdef ___IO_MODULE_INIT
  ___IO_MODULE_INIT
#endif
};


/*---------------------------------------------------------------------------*/

#ifdef USE_POSIX

___HIDDEN int ___fdset_realloc
   ___P((___processor_state ___ps,
         int newsize),
        (___ps,
         newsize)
___processor_state ___ps;
int newsize;)
{
  void *readfds = NULL;
  void *writefds = NULL;
  void *exceptfds = NULL;

  if (newsize > 0)
    {
      int newbytes = ___CEILING_DIV(newsize,8);

      readfds  = ___ALLOC_MEM(newbytes);
      if (readfds == NULL)
        goto error;

      writefds = ___ALLOC_MEM(newbytes);
      if (writefds == NULL)
        goto error;

#ifdef USE_exceptfds
      exceptfds = ___ALLOC_MEM(newbytes);
      if (exceptfds == NULL)
        goto error;
#endif
    }

  if (___ps->os.fdset.readfds != NULL)
    ___FREE_MEM(___ps->os.fdset.readfds);

  if (___ps->os.fdset.writefds != NULL)
    ___FREE_MEM(___ps->os.fdset.writefds);

#ifdef USE_exceptfds
  if (___ps->os.fdset.exceptfds != NULL)
    ___FREE_MEM(___ps->os.fdset.exceptfds);
#endif

  ___ps->os.fdset.readfds = readfds;
  ___ps->os.fdset.writefds = writefds;
  ___ps->os.fdset.exceptfds = exceptfds;
  ___ps->os.fdset.size = newsize;

  return 1;

 error:
  if (readfds != NULL)
    ___FREE_MEM(readfds);
  if (writefds != NULL)
    ___FREE_MEM(writefds);
  if (exceptfds != NULL)
    ___FREE_MEM(exceptfds);

  return 0;
}

___HIDDEN int ___fdset_init
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___ps->os.fdset.readfds = NULL;
  ___ps->os.fdset.writefds = NULL;
  ___ps->os.fdset.exceptfds = NULL;
  ___ps->os.fdset.size = 0;

#if defined(USE_kqueue) || defined(USE_epoll)
  return 1;
#else
  return ___fdset_realloc (___ps, ___VMSTATE_FROM_PSTATE(___ps)->os.fdset.size);
#endif
}

___HIDDEN void ___fdset_cleanup
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___fdset_realloc (___ps, 0);
}

#endif

#ifdef USE_FDSET_RESIZING

void ___fdset_resize_pstate
   ___P((___processor_state ___ps,
         int maxfd),
        (___ps,
         maxfd)
___processor_state ___ps;
int maxfd;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int newsize;

  newsize = ___vms->os.fdset.size;
  while (maxfd >= newsize)
    newsize = ___CEILING_DIV(3 * newsize, 2);
  /* align newsize to ___fdbits word boundaries */
  newsize = (newsize + ___FDBITS - 1) & ~(___FDBITS - 1);

  if (___PROCESSOR_ID(___ps, ___vms) == 0)
    ___vms->os.fdset.overflow = 0;

  BARRIER();

  if (newsize > ___ps->os.fdset.size && !___fdset_realloc (___ps, newsize))
    ___vms->os.fdset.overflow = 1;

  BARRIER();

  if (!___vms->os.fdset.overflow && ___PROCESSOR_ID(___ps, ___vms) == 0)
    ___vms->os.fdset.size = newsize;

}

#endif


/*---------------------------------------------------------------------------*/

/* Device groups. */


#ifndef ___SINGLE_THREADED_VMS
#define device_group_lock(dgroup)   ___MUTEX_LOCK((dgroup)->lock)
#define device_group_unlock(dgroup) ___MUTEX_UNLOCK((dgroup)->lock)
#else
#define device_group_lock(dgroup)   do {} while (0)
#define device_group_unlock(dgroup) do {} while (0)
#endif

___HIDDEN ___VOLATILE ___WORD global_device_gen = 0;

___HIDDEN ___WORD next_device_gen ___PVOID
{
  ___WORD g;
  do
    {
      g = ___FETCH_AND_ADD_WORD (&global_device_gen, 1) + 1;
    }
  while (g == 0);
  return g;
}

#ifdef USE_POSIX

___HIDDEN ___atomic_word_box sigchld_pending = ___AW_INIT(0);

___HIDDEN void device_add_ref ___P((___device *self),());
___SCMOBJ ___device_release ___P((___device *self),());
___HIDDEN void device_process_poll_and_release ___P((___device *dev),());

___HIDDEN void device_process_add_orphan
   ___P((___device_group *dgroup,
         pid_t pid),
        (dgroup,
         pid)
___device_group *dgroup;
pid_t pid;)
{
  if (dgroup != NULL && pid > 0)
    {
      ___orphan_pid_node *node =
        ___CAST(___orphan_pid_node*, ___ALLOC_MEM(sizeof (___orphan_pid_node)));
      if (node != NULL)
        {
          int status;
          pid_t r;
          node->pid = pid;
          device_group_lock (dgroup);
          node->next = dgroup->orphan_pids;
          dgroup->orphan_pids = node;
          /* Recheck after insertion so a child that exited between the caller's
             WNOHANG check and list insertion is reaped even if another core
             already consumed the sole sigchld_pending notification. */
          r = ___waitpid_no_EINTR (pid, &status, WNOHANG);
          if (r == pid || (r < 0 && errno == ECHILD))
            {
              dgroup->orphan_pids = node->next;
              device_group_unlock (dgroup);
              ___FREE_MEM(node);
              return;
            }
          device_group_unlock (dgroup);
          ___AW_STORE_RELEASE (&sigchld_pending, 1);
        }
    }
}

___HIDDEN void device_process_sweep_orphans
   ___P((___device_group *dgroup),
        (dgroup)
___device_group *dgroup;)
{
  ___device *stack_batch[64];
  ___device **batch = stack_batch;
  ___SIZE_T cap = 64;
  ___SIZE_T count = 0;

  if (dgroup == NULL)
    return;

  ___AW_STORE_RELEASE (&sigchld_pending, 0);
#ifndef ___SINGLE_THREADED_VMS
  ___SHARED_MEMORY_BARRIER ();
#endif

  device_group_lock (dgroup);
  {
    ___orphan_pid_node **pp = &dgroup->orphan_pids;
    while (*pp != NULL)
      {
        ___orphan_pid_node *node = *pp;
        int status;
        pid_t r = ___waitpid_no_EINTR (node->pid, &status, WNOHANG);
        if (r == node->pid || (r < 0 && errno == ECHILD))
          {
            *pp = node->next;
            ___FREE_MEM(node);
          }
        else
          pp = &node->next;
      }

    /* Also pin registered process devices so exited children are reaped
       promptly (preserving cached exit statuses) while ports stay reachable. */
    if (dgroup->list != NULL)
      {
        ___device *head = dgroup->list;
        ___device *cur = head;
        do
          {
            if (___device_kind (cur) == ___PROCESS_DEVICE_KIND)
              {
                if (count == cap)
                  {
                    ___SIZE_T new_cap = cap * 2;
                    ___device **nb =
                      ___CAST(___device**,
                              ___ALLOC_MEM(new_cap * sizeof (___device*)));
                    if (nb != NULL)
                      {
                        ___SIZE_T k;
                        for (k = 0; k < count; k++)
                          nb[k] = batch[k];
                        if (batch != stack_batch)
                          ___FREE_MEM(batch);
                        batch = nb;
                        cap = new_cap;
                      }
                  }
                if (count < cap)
                  {
                    device_add_ref (cur);
                    batch[count++] = cur;
                  }
              }
            cur = cur->next;
          } while (cur != head);
      }
  }
  device_group_unlock (dgroup);

  {
    ___SIZE_T k;
    for (k = 0; k < count; k++)
      device_process_poll_and_release (batch[k]);
  }

  if (batch != stack_batch)
    ___FREE_MEM(batch);
}

#endif

___SCMOBJ ___device_group_setup
   ___P((___device_group **dgroup),
        (dgroup)
___device_group **dgroup;)
{
  ___SCMOBJ e;
  ___device_group *g;

  g = ___CAST(___device_group*,
              ___ALLOC_MEM(sizeof (___device_group)));

  if (g == NULL)
    return ___FIX(___HEAP_OVERFLOW_ERR);

  g->list = NULL;
#ifndef ___SINGLE_THREADED_VMS
  ___MUTEX_INIT(g->lock);
#endif
#ifdef USE_POSIX
  g->orphan_pids = NULL;
#endif

  *dgroup = g;

  return ___FIX(___NO_ERR);
}


void ___device_group_cleanup
   ___P((___device_group *dgroup),
        (dgroup)
___device_group *dgroup;)
{
  ___device *prev_dev = NULL;

  for (;;)
    {
      ___device *dev;
      device_group_lock (dgroup);
      dev = dgroup->list;
      device_group_unlock (dgroup);
      if (dev == NULL || dev == prev_dev)
        break;
      prev_dev = dev;
      /*
       * Continue draining remaining devices even if one close fails so we
       * neither leak the rest of the group nor leave dangling dgroup pointers
       * after ___FREE_MEM(dgroup).
       */
      ___device_cleanup (dev);
    }

#ifdef USE_POSIX
  device_group_lock (dgroup);
  {
    ___orphan_pid_node *node = dgroup->orphan_pids;
    dgroup->orphan_pids = NULL;
    while (node != NULL)
      {
        ___orphan_pid_node *next = node->next;
        int status;
        ___waitpid_no_EINTR (node->pid, &status, WNOHANG);
        ___FREE_MEM(node);
        node = next;
      }
  }
  device_group_unlock (dgroup);
#endif

#ifndef ___SINGLE_THREADED_VMS
  ___MUTEX_DESTROY(dgroup->lock);
#endif

  ___FREE_MEM(dgroup);
}


void ___device_add_to_group
   ___P((___device_group *dgroup,
         ___device *dev),
        (dgroup,
         dev)
___device_group *dgroup;
___device *dev;)
{
  ___device *head;

  ___AW_STORE_RELEASE (&dev->dev_gen, next_device_gen ());

  device_group_lock (dgroup);

  head = dgroup->list;

  dev->group = dgroup;

  if (head == NULL)
    {
      dev->next = dev;
      dev->prev = dev;
      dgroup->list = dev;
    }
  else
    {
      ___device *tail = head->prev;
      dev->next = head;
      dev->prev = tail;
      tail->next = dev;
      head->prev = dev;
    }

  device_group_unlock (dgroup);
}

___HIDDEN int device_remove_from_group_once
   ___P((___device *dev),
        (dev)
___device *dev;)
{
  ___device_group *dgroup;

#ifndef ___SINGLE_THREADED_VMS
  ___SHARED_MEMORY_BARRIER ();
#endif
  dgroup = dev->group;
  if (dgroup == NULL)
    return 0;

  device_group_lock (dgroup);

  if (dev->group != dgroup)
    {
      device_group_unlock (dgroup);
      return 0;
    }

  {
    ___device *prev = dev->prev;
    ___device *next = dev->next;

    if (prev == dev)
      dgroup->list = NULL;
    else
      {
        if (dgroup->list == dev)
          dgroup->list = next;
        prev->next = next;
        next->prev = prev;
        dev->next = dev;
        dev->prev = dev;
      }

    dev->group = NULL;
  }

  device_group_unlock (dgroup);

  return 1;
}

void ___device_remove_from_group
   ___P((___device *dev),
        (dev)
___device *dev;)
{
  device_remove_from_group_once (dev);
}

___device_group *___global_device_group ___PVOID
{
  return ___io_mod.dgroup;
}


