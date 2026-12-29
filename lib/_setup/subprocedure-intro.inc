___HIDDEN ___SCMOBJ ___subprocedure_parent_intro
   ___P((___SCMOBJ proc),
        (proc)
___SCMOBJ proc;)
{
  ___SCMOBJ probe = proc;

  do
    {
      probe -= ___LABEL_SIZE * ___WS;
    } while (!___TESTSUBTYPETAG(probe, ___sVECTOR));

  return probe;
}


___SCMOBJ ___make_subprocedure
   ___P((___SCMOBJ proc,
         ___SCMOBJ id),
        (proc,
         id)
___SCMOBJ proc;
___SCMOBJ id;)
{
#ifdef ___SUPPORT_LOWLEVEL_EXEC

  if (___LOWLEVEL_LABEL(proc))
    {
      ___SCMOBJ probe = ___LOWLEVEL_LABEL_PARENT_GET(proc);

      if (___FIXLT(id, ___FIX(0)) ||
          ___FIXGE(id, ___LOWLEVEL_LABEL_NBLBLS_GET(probe)))
        return ___FAL;

      while (___FIXGT(id, ___FIX(0)))
        {
          probe = ___LOWLEVEL_LABEL_NEXT_GET(probe);
          id = ___FIXSUB(id, ___FIX(1));
        }

      return probe;
    }

#endif

  {
    ___SCMOBJ intro = ___subprocedure_parent_intro (proc);

    if (___FIXLT(id, ___FIX(0)) ||
        ___FIXGE(id, ___FIX(___HD_FIELDS(___SUBTYPED_HEADER(intro)))))
      return ___FAL;

    return intro + (___INT(id)+1) * ___LABEL_SIZE * ___WS;
  }
}


___SCMOBJ ___subprocedure_id
   ___P((___SCMOBJ proc),
        (proc)
___SCMOBJ proc;)
{
#ifdef ___SUPPORT_LOWLEVEL_EXEC

  if (___LOWLEVEL_LABEL(proc))
    {
      ___SCMOBJ probe = ___LOWLEVEL_LABEL_PARENT_GET(proc);
      ___SCMOBJ id = ___FIX(0);

      while (!___EQP(proc, probe))
        {
          probe = ___LOWLEVEL_LABEL_NEXT_GET(probe);
          id = ___FIXADD(id, ___FIX(1));
        }

      return id;
    }

#endif

  return ___FIX((proc - ___subprocedure_parent_intro (proc)) / (___LABEL_SIZE * ___WS) - 1);
}


___SCMOBJ ___subprocedure_parent
   ___P((___SCMOBJ proc),
        (proc)
___SCMOBJ proc;)
{
  return ___make_subprocedure (proc, ___FIX(0));
}


___SCMOBJ ___subprocedure_parent_info
   ___P((___SCMOBJ proc),
        (proc)
___SCMOBJ proc;)
{
#ifdef ___SUPPORT_LOWLEVEL_EXEC

  if (___LOWLEVEL_LABEL(proc))
    return ___LOWLEVEL_LABEL_INFO_GET(___LOWLEVEL_LABEL_PARENT_GET(proc));

#endif

#ifdef ___SUPPORT_LABEL_VALUES
  {
    ___SCMOBJ ___temp;
    ___SCMOBJ info = ___LABEL_INFO_GET(___subprocedure_parent_intro (proc));
    return ___PAIRP(info) ? ___CDR(info) : ___FAL;
  }
#else
  return ___LABEL_INFO_GET(___subprocedure_parent_intro (proc));
#endif
}


___SCMOBJ ___subprocedure_parent_name
   ___P((___SCMOBJ proc),
        (proc)
___SCMOBJ proc;)
{
#ifdef ___SUPPORT_LOWLEVEL_EXEC

  if (___LOWLEVEL_LABEL(proc))
    return ___LOWLEVEL_LABEL_NAME_GET(___LOWLEVEL_LABEL_PARENT_GET(proc));

#endif

#ifdef ___SUPPORT_LABEL_VALUES
  {
    ___SCMOBJ ___temp;
    ___SCMOBJ info = ___LABEL_INFO_GET(___subprocedure_parent_intro (proc));
    return ___PAIRP(info) ? ___CAR(info) : info;
  }
#else
  return ___LABEL_NAME_GET(___subprocedure_parent_intro (proc));
#endif
}


___SCMOBJ ___subprocedure_nb_parameters
   ___P((___SCMOBJ proc),
        (proc)
___SCMOBJ proc;)
{
   return ___FIX(___PRD_NBPARMS(___SUBTYPED_HEADER(proc)));
}


___SCMOBJ ___subprocedure_nb_closed
   ___P((___SCMOBJ proc),
        (proc)
___SCMOBJ proc;)
{
  return ___FIX(___PRD_NBCLOSED(___SUBTYPED_HEADER(proc)));
}


#ifdef ___USE_print_source_location


void ___print_source_location
   ___P((___source_location *loc),
        (loc)
___source_location *loc;)
{
  ___printf ("%s:%d:", loc->file, loc->line);
}


#endif


#ifdef ___DEBUG_CTRL_FLOW_HISTORY


void ___print_ctrl_flow_history_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  int i;

  for (i=0; i<___CTRL_FLOW_HISTORY_LENGTH; i++)
    {
      ___source_location *loc =
        &___ps->ctrl_flow_history[(___ps->ctrl_flow_history_index+i) %
                                  ___CTRL_FLOW_HISTORY_LENGTH];
      if (loc->line > 0)
        {
          ___print_source_location (loc);
          ___printf ("\n");
        }
    }
}


void ___print_ctrl_flow_history_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int i;

  ___printf ("Most recent control-flow history:\n");

  for (i=0; i<___vms->processor_count; i++)
    {
      ___printf ("\nP%d:\n", i);
      ___print_ctrl_flow_history_pstate (___PSTATE_FROM_PROCESSOR_ID(i,___vms));
    }
}


void ___print_ctrl_flow_history ___PVOID
{
  ___print_ctrl_flow_history_vmstate (___VMSTATE);
}


void ___print_ctrl_flow_last_seen_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___source_location *loc =
    &___ps->ctrl_flow_history[(___ps->ctrl_flow_history_index+___CTRL_FLOW_HISTORY_LENGTH-1) %
                              ___CTRL_FLOW_HISTORY_LENGTH];

  if (loc->line > 0)
    ___print_source_location (loc);
  else
      ___printf ("unknown");

  ___printf ("\n");
}


void ___print_ctrl_flow_last_seen_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int i;

  ___printf ("Control-flow last seen:\n");

  for (i=0; i<___vms->processor_count; i++)
    {
      ___printf ("P%d: ", i);
      ___print_ctrl_flow_last_seen_pstate (___PSTATE_FROM_PROCESSOR_ID(i,___vms));
    }
}


void ___print_ctrl_flow_last_seen ___PVOID
{
  ___print_ctrl_flow_last_seen_vmstate (___VMSTATE);
}


#endif


#ifdef ___DEBUG_HOST_CHANGES

___EXP_FUNC(void,___register_host_entry)
   ___P((___PSD
         ___WORD start,
         char *module_name,
         char *file,
         int line),
        (___PSV
         start,
         module_name,
         file,
         line)
___PSDKR
___WORD start;
char *module_name;
char *file;
int line;)
{
  ___PSGET
  ___SCMOBJ sym;
  ___source_location loc;

  loc.file = file;
  loc.line = line;

  ___print_source_location (&loc);

  ___printf (" ");

  if ((sym = ___find_global_var_bound_to (___ps->pc)) != ___NUL ||
      (sym = ___find_global_var_bound_to (start)) != ___NUL)
    {
      ___SCMOBJ name = ___SYMKEY_NAME_FIELD(sym);
      int i;
      for (i=0; i<___INT(___STRINGLENGTH(name)); i++)
        ___printf ("%c", ___ORD(___STRINGREF(name,___FIX(i))));
    }
  else
    {
      ___printf ("|%s| host=0x%08x", module_name, start);
    }

  if (start == ___ps->pc)
    ___printf ("\n");
  else
    ___printf (" (subprocedure %d)\n",
               ___CAST(___label_struct*,___ps->pc) -
               ___CAST(___label_struct*,start));

}

#endif


