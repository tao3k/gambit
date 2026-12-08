___HIDDEN ___UCS_2 gambopt_env_name[] =
{'G', 'A', 'M', 'B', 'O', 'P', 'T', '\0'};

#ifdef ___DEFAULT_RUNTIME_OPTIONS
___HIDDEN ___UCS_2 default_runtime_options[] = ___DEFAULT_RUNTIME_OPTIONS;
#endif


___HIDDEN ___SCMOBJ usage_err
   ___P((int debug_settings),
        (debug_settings)
int debug_settings;)
{
  ___GSTATE->setup_params.debug_settings = debug_settings;

  if (___DEBUG_SETTINGS_LEVEL(debug_settings) != 0)
    {
      char *msgs[2];
      msgs[0] =
        "Usage: program [-:OPTION,OPTION...] ...\n"
        "The -: flag sets options for the Gambit runtime system. OPTION is one of:\n"
        "  min-heap=SIZE      set minimum heap size, shorthand: mSIZE\n"
        "  max-heap=SIZE      set maximum heap size, shorthand: hSIZE\n"
        "                     the heap SIZE may end with G, M or K (default)\n"
        "  live-ratio=RATIO   set heap live ratio after GC in percent, shorthand: lRATIO\n"
#ifndef ___SINGLE_THREADED_VMS
        "  parallelism=LEVEL  set parallelism level, shorthand: pLEVEL, where LEVEL can\n"
        "                     be positive (nb of processors), negative (nb of unused\n"
        "                     processors), or end with % (ratio of available processors)\n"
#endif
        "  gambit             set Gambit mode, shorthand: S (default mode)\n"
        "  r4rs | ... | r7rs  set RnRS mode (R7RS mode shorthand: s)\n"
        "  debug[=[OPT...]]   set debugging options, shorthand: d[OPT...], OPT is one of\n"
        "                      p|a       treat uncaught exceptions as errors\n"
        "                                (primordial-thread only|all threads)\n"
        "                      r|s|q     error handling (create a new REPL|start in\n"
        "                                single-step mode|quit with error status)\n"
        "                      R|D|Q     user interrupt handling (create a new REPL|\n"
        "                                defer handling|quit with error status)\n"
        "                      0..9      verbosity level (0 = quiet)\n"
        "                      b0..b9    backtrace detail level (0 = none)\n"
        "                      h0..h9    source highlighting level (0 = none)\n"
        "                      c         use console as REPL interaction channel\n"
        "                      -         use stdin/out as REPL interaction channel\n"
        "                      +         use stdin/out/err as REPL interaction channel\n"
        "                      @[HOST][:PORT]\n"
        "                                open connection to HOST:PORT for each thread\n"
        "                                needing a REPL interaction channel\n"
        "                                (defaults to 127.0.0.1:44556)\n"
        "                      $[INTF][:PORT]\n"
        "                                start a REPL server accepting incoming\n"
        "                                connections on INTF:PORT\n"
        "                                (defaults to 127.0.0.1:44555)\n"
        "  ~~NAME=DIR         override Gambit installation directory ~~NAME where NAME\n"
        "                     can be the special \"bin\" and \"lib\", or empty, or any id\n"
        "  search[=DIR]       add directory to module search order (or reset it)\n"
        "  whitelist[=SOURCE] add source to module auto-install whitelist (or reset it)\n"
        "  ask-install=WHEN   when an uninstalled module is not on the whitelist, ask\n"
        "                     user if it should be installed, where WHEN is one of\n"
        "                      never     never ask, i.e. don't install\n"
        "                      always    always ask\n"
        "                      repl      only if a REPL is running (default)\n"
        "  add-arg=ARGUMENT   add ARGUMENT to the command line before other arguments,\n"
        "                     shorthand: +ARGUMENT\n"
        "  io-settings=[IO...]        set general IO settings, shorthand: i[IO...]\n"
        "  file-settings=[IO...]      set general file IO settings, shorthand: f[IO...]\n"
        "  stdio-settings=[IO...]     set general stdio IO settings, shorthand: -[IO...]\n"
        "  0=[IO...]                  set stdin IO settings (1 and 2 for stdout/stderr)\n"
        "  terminal-settings=[IO...]  set terminal IO settings, shorthand: t[IO...]\n"
        "where IO is one of\n"
        "  A|1|2|4|6|8|U   character encoding (ASCII|ISO-8859-1|UCS-2/4|UTF-16/8|UTF)\n"
        "  L               use LC_ALL, LC_CTYPE, and LANG env vars to set char encoding\n"
        "  l|c|cl          end-of-line encoding (LF|CR|CR-LF)\n"
        "  u|n|f           buffering (unbuffered|newline buffered|fully buffered)\n"
        "  r|R             enable character encoding errors (on|off)\n"
        "  e|E             [for terminals only] enable line-editing (on|off)\n";
      msgs[1] = 0;
      ___display_error (msgs);
    }

  return ___FIXADD(___FIX(___EXIT_CODE_USAGE),___FIX(1));
}


___HIDDEN ___UCS_2STRING extract_string
   ___P((___UCS_2STRING *start),
        (start)
___UCS_2STRING *start;)
{
  ___UCS_2 c;
  ___UCS_2STRING end = *start;
  ___UCS_2STRING p1 = end;
  int n = 0;
  ___UCS_2STRING result;

  while ((c = *end) != '\0' && (c != ',' || end[1] == ','))
    {
      end++;
      if (c == ',')
        end++;
      n++;
    }

  *start = end;

  result = ___CAST(___UCS_2STRING,
                   ___ALLOC_MEM((n+1) * sizeof (___UCS_2)));

  if (result != 0)
    {
      ___UCS_2STRING p2 = result;
      while (p1 < end)
        {
          c = *p1++;
          if (c == ',')
            p1++;
          *p2++ = c;
        }
      *p2++ = '\0';
    }

  return result;
}


___HIDDEN int is_alpha
   ___P((___UCS_2 c),
        (c)
___UCS_2 c;)
{
  return ((c  >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'));
}


___HIDDEN int is_digit
   ___P((___UCS_2 c),
        (c)
___UCS_2 c;)
{
  return (c >= '0' && c <= '9');
}


___HIDDEN int is_alpha_or_digit
   ___P((___UCS_2 c),
        (c)
___UCS_2 c;)
{
  return is_alpha (c) ||  is_digit (c);
}


___HIDDEN ___UCS_2STRING extract_addr
   ___P((___UCS_2STRING *start),
        (start)
___UCS_2STRING *start;)
{
  ___UCS_2 c;
  ___UCS_2STRING end = *start;
  ___UCS_2STRING p1 = end;
  int n = 0;
  ___UCS_2STRING result;

  while (is_alpha_or_digit (c = *end) || c == '.' || c == '-')
    {
      end++;
      n++;
    }

  if (*end == ':' && is_digit (end[1]))
    {
      end += 2;
      n += 2;
      while (is_digit (*end))
        {
          end++;
          n++;
        }
    }

  *start = end;

  result = ___CAST(___UCS_2STRING,
                   ___ALLOC_MEM((n+1) * sizeof (___UCS_2)));

  if (result != 0)
    {
      ___UCS_2STRING p2 = result;
      while (p1 < end)
        *p2++ = *p1++;
      *p2++ = '\0';
    }

  return result;
}


___HIDDEN ___UCS_2STRING string_equal
   ___P((___UCS_2STRING str1,
         ___UCS_2STRING str2),
        (str1,
         str2)
___UCS_2STRING str1;
___UCS_2STRING str2;)
{
  ___UCS_2 c;

  while ((c = *str1) != '\0' && (c != ',' || str1[1] == ','))
    {
      str1++;
      if (c == ',')
        str1++;
      if (c != *str2++) return 0;
    }

  if (*str2 == '\0')
    return str1;
  else
    return 0;
}


___HIDDEN ___BOOL move_if_existing
   ___P((___UCS_2STRING *start,
         ___UCS_2STRING *strvec,
         int pos),
        (start,
         strvec,
         pos)
___UCS_2STRING *start;
___UCS_2STRING *strvec;
int pos;)
{
  if (strvec != 0)
    {
      int i;
      int n = 0;

      while (strvec[n] != 0) n++;

      for (i=0; i<n; i++)
        {
          ___UCS_2STRING str2 = strvec[i];
          ___UCS_2STRING str1 = string_equal (*start, str2);
          if (str1)
            {
              if (pos < i)
                {
                  while (pos < i)
                    {
                      strvec[i] = strvec[i-1];
                      i--;
                    }
                }
              else
                {
                  while (i < pos)
                    {
                      strvec[i] = strvec[i+1];
                      i++;
                    }
                }
              strvec[pos] = str2;
              *start = str1;
              return 1;
            }
        }
    }

  return 0;
}


___HIDDEN ___BOOL extend_strvec
   ___P((___UCS_2STRING **strvec,
         int pos,
         int nb_to_add,
         ___BOOL free_old),
        (strvec,
         pos,
         nb_to_add,
         free_old)
___UCS_2STRING **strvec;
int pos;
int nb_to_add;
___BOOL free_old;)
{
  int i;
  int n = 0;
  ___UCS_2STRING *old_strvec = *strvec;
  ___UCS_2STRING *new_strvec;

  if (old_strvec != 0)
    while (old_strvec[n] != 0) n++;

  new_strvec = ___CAST(___UCS_2STRING*,
                       ___ALLOC_MEM((n+nb_to_add+1) * sizeof (___UCS_2STRING)));

  if (new_strvec == 0)
    return 0;

  for (i=pos; i<n; i++)
    new_strvec[i+nb_to_add] = old_strvec[i];

  for (i=0; i<pos; i++)
    new_strvec[i] = old_strvec[i];

  new_strvec[n+nb_to_add] = 0;

  *strvec = new_strvec;

  if (free_old)
    ___FREE_MEM(old_strvec);

  return 1;
}


___HIDDEN void free_strvec
   ___P((___UCS_2STRING **strvec,
         int *len),
        (strvec,
         len)
___UCS_2STRING **strvec;
int *len;)
{
  while (*len > 0)
    ___free_UCS_2STRING ((*strvec)[--*len]);

  if (*strvec != 0)
    {
      ___FREE_MEM(*strvec);
      *strvec = 0;
    }
}


___HIDDEN int starts_with
   ___P((___UCS_2STRING start,
         char *prefix),
        (start,
         prefix)
___UCS_2STRING start;
char *prefix;)
{
  while (*prefix != '\0')
    {
      if (*start++ != *prefix++) return 0;
    }

  return 1;
}


___HIDDEN int permissive_suffix
   ___P((___UCS_2STRING start,
         char *suffix),
        (start,
         suffix)
___UCS_2STRING start;
char *suffix;)
{
  int len1 = 0;
  int len2 = 0;

  while (*start != '\0') { len1++; start++; }
  while (*suffix != '\0') { len2++; suffix++; }

  if (len2 > len1)
    return 0;

  while (len2-- > 0)
    {
      ___UCS_2 c1 = *--start;
      char c2 = *--suffix;
      /* permissive character comparison... 'a'=='A' and '_'=='-' */
      if (!(c1 == c2 ||
            (c2 >= 'A' && c2 <= 'Z' && c1 == (c2 + 'a' - 'A')) ||
            (c2 == '-' && c1 == '_')))
        return 0;
    }

  return 1;
}


___HIDDEN int option_equal
   ___P((___UCS_2STRING start,
         char *option),
        (start,
         option)
___UCS_2STRING start;
char *option;)
{
  while (*option != '\0')
    {
      if (*start++ != *option++) return 0;
    }

  return (*option == '\0' || *option == ' ' || *option == ',');
}


___HIDDEN ___UCS_2 lc_all_env_var[] =
{'L', 'C', '_', 'A', 'L', 'L', '\0'};

___HIDDEN ___UCS_2 lc_ctype_env_var[] =
{'L', 'C', '_', 'C', 'T', 'Y', 'P', 'E', '\0'};

___HIDDEN ___UCS_2 lc_lang_env_var[] =
{'L', 'A', 'N', 'G', '\0'};

___HIDDEN ___UCS_2STRING lc_env_vars[] =
{ lc_all_env_var, lc_ctype_env_var, lc_lang_env_var };


