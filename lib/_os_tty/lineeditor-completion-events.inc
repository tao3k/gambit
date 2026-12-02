typedef struct
  {
    extensible_string *buf;
    int word_start;
    int completion_point;
    int word_end;
    ___SCMOBJ next;
    int common_length;
  } visit_symbol_data;


___HIDDEN void visit_symbol
   ___P((___SCMOBJ sym,
         void *data),
        (sym,
         data)
___SCMOBJ sym;
void *data;)
{
  visit_symbol_data *dat = ___CAST(visit_symbol_data*,data);
  ___SCMOBJ name = ___SYMKEY_NAME_FIELD(sym);
  int n = ___INT(___STRINGLENGTH(name));
  int word_start = dat->word_start;
  int prefix = dat->completion_point - word_start;
  int len = dat->word_end - word_start;
  int i = 0;

  if (n <= prefix)
    return;

  for (i=0; i<prefix; i++)
    {
      ___C c1 = ___ORD(___STRINGREF(name,___FIX(i)));
      ___C c2 = dat->buf->buffer[word_start+i];
      if (c1 != c2)
        return;
    }

  while (i < n)
    {
      if (i < len)
        {
          ___C c1 = ___ORD(___STRINGREF(name,___FIX(i)));
          ___C c2 = dat->buf->buffer[word_start+i];
          if (c1 < c2)
            return;
          if (c1 > c2)
            goto found;
        }
      else
        goto found;
      i++;
    }

  return;

 found:

  if (dat->next == ___FAL)
    {
      dat->next = sym;
      dat->common_length = n;
    }
  else
    {
      ___SCMOBJ name2 = ___SYMKEY_NAME_FIELD(dat->next);
      int n2 = ___INT(___STRINGLENGTH(name2));
      i = 0;
      while (i < n)
        {
          if (i < n2)
            {
              ___C c1 = ___ORD(___STRINGREF(name,___FIX(i)));
              ___C c2 = ___ORD(___STRINGREF(name2,___FIX(i)));
              if (c1 < c2)
                goto found2;
              if (c1 > c2)
                goto done;
            }
          else
            goto done;
          i++;
        }
    found2:
      dat->next = sym;
    done:
      dat->common_length = i;
    }
}


___HIDDEN int complete_word
   ___P((extensible_string *buf,
         int word_start,
         int completion_point,
         int word_end,
         extensible_string *completion),
        (buf,
         word_start,
         completion_point,
         word_end,
         completion)
extensible_string *buf;
int word_start;
int completion_point;
int word_end;
extensible_string *completion;)
{
#define FOUND_COMPLETION 0
#define NO_COMPLETION    1
#define CANNOT_COMPLETE  2

  visit_symbol_data dat;

  if (completion_point <= word_start)
    return NO_COMPLETION;

  dat.buf = buf;
  dat.word_start = word_start;
  dat.completion_point = completion_point;
  dat.word_end = word_end;
  dat.next = ___FAL;
  dat.common_length = 0;

  if (!___for_each_symkey (___sSYMBOL, visit_symbol, ___CAST(void*,&dat)))
    return CANNOT_COMPLETE;

  if (dat.next != ___FAL)
    {
      ___SCMOBJ name = ___SYMKEY_NAME_FIELD(dat.next);
      int n = ___INT(___STRINGLENGTH(name));
      int i;

#define USE_EMACS_COMPLETION

#ifdef USE_EMACS_COMPLETION
      if (dat.common_length > word_end - word_start)
        n = dat.common_length;
#endif

      if (extensible_string_setup (completion, n) != ___FIX(___NO_ERR))
        return CANNOT_COMPLETE;

      for (i=0; i<n; i++)
        {
          ___C c = ___ORD(___STRINGREF(name,___FIX(i)));
          if (extensible_string_insert_at_end (completion, 1, &c)
              != ___FIX(___NO_ERR))
            {
              extensible_string_cleanup (completion);
              return CANNOT_COMPLETE;
            }
        }
      return FOUND_COMPLETION;
    }

  return NO_COMPLETION;
}


___HIDDEN ___SCMOBJ lineeditor_word_completion
   ___P((___device_tty *self),
        (self)
___device_tty *self;)
{
  /*
   * Complete current word.
   */

  ___device_tty *d = self;
  ___SCMOBJ e = ___FIX(___NO_ERR);
  int word_start;
  int completion_point;
  extensible_string completion;

  completion_point = d->current.completion_point;

  if (!lineeditor_word_boundary (d, BACK_SEXPR_PAREN, completion_point, &word_start))
    word_start = completion_point;

  switch (complete_word (&d->current.hist->edited,
                         word_start,
                         completion_point,
                         d->current.edit_point,
                         &completion))
    {
    case FOUND_COMPLETION:
      e = lineeditor_delete_then_insert_chars
            (d,
             word_start,
             0,
             completion.buffer,
             completion.length);
      extensible_string_cleanup (&completion);
      break;

    case NO_COMPLETION:
      if ((e = lineeditor_delete_then_insert_chars
                 (d,
                  completion_point,
                  0,
                  NULL,
                  0))
          == ___FIX(___NO_ERR))
        e = lineeditor_output_char_repetition
              (d,
               ___UNICODE_BELL,
               1,
               d->output_attrs);
      break;

    case CANNOT_COMPLETE:
    default:
      return ___FIX(___INVALID_OP_ERR);
    }

  d->current.completion_point = completion_point;

  return e;
}


___HIDDEN ___SCMOBJ lineeditor_move_history
   ___P((___device_tty *self,
         lineeditor_history *h),
        (self,
         h)
___device_tty *self;
lineeditor_history *h;)
{
  ___device_tty *d = self;
  ___SCMOBJ e;
  int old_length;
  int new_length;

  if ((e = lineeditor_history_begin_edit (d, h))
      != ___FIX(___NO_ERR))
    return e;

  if ((e = lineeditor_move_edit_point (d, 0))
      != ___FIX(___NO_ERR))
    return e;

  old_length = d->current.hist->edited.length;
  new_length = h->edited.length;

  d->current.mark_point = 0;
  d->current.hist = h;

  if ((e = lineeditor_update_region
             (d,
              0,
              (new_length > old_length) ? new_length : old_length))
      != ___FIX(___NO_ERR))
    return e;

  return lineeditor_move_edit_point (d, new_length);
}


___HIDDEN ___SCMOBJ lineeditor_move_history_relative
   ___P((___device_tty *self,
         ___BOOL back),
        (self,
         back)
___device_tty *self;
___BOOL back;)
{
  ___device_tty *d = self;
  lineeditor_history *h;
  lineeditor_history *limit;

  if (back)
    {
      h = d->current.hist->prev;
      limit = d->hist_last;
    }
  else
    {
      h = d->current.hist->next;
      limit = d->hist_last->next;
    }

  if (h == limit)
    return ___FIX(___INVALID_OP_ERR);

  return lineeditor_move_history (d, h);
}


___HIDDEN ___SCMOBJ lineeditor_line_done
   ___P((___device_tty *self,
         ___BOOL end_of_file),
        (self,
         end_of_file)
___device_tty *self;
___BOOL end_of_file;)
{
  ___device_tty *d = self;
  ___SCMOBJ e;
  extensible_string *edited = &d->current.hist->edited;
  extensible_string *input_line = &d->input_line;

  /*
   * Transfer the current edited line to the input.
   */

  if (input_line->buffer == NULL)
    {
      d->input_line_lo = 0;

      if ((e = extensible_string_copy
                 (edited->buffer,
                  edited->length,
                  input_line,
                  1))
          != ___FIX(___NO_ERR))
        return e;

      if (!end_of_file)
        {
          int old_length = input_line->length;
          if ((e = extensible_string_set_length (input_line, old_length+1, 0))
              != ___FIX(___NO_ERR))
            {
              extensible_string_cleanup (input_line);
              d->input_line.buffer = NULL;
              return e;
            }
          input_line->buffer[old_length] = char_EOL;
        }
    }

  /*
   * Update history (empty lines are not added).
   */

  if (edited->length == 0)
    {
      if ((e = lineeditor_move_edit_point (d, edited->length))
          == ___FIX(___NO_ERR) &&
          (end_of_file ||
           (e = lineeditor_newline (d))
           == ___FIX(___NO_ERR)))
        extensible_string_set_length
          (&d->hist_last->edited,
           0,
           1); /* ignore error */
    }
  else
    {
      /*
       * Make a copy of the current edited line for the history.
       */

      extensible_string actual;

      if ((e = extensible_string_copy
                 (edited->buffer,
                  edited->length,
                  &actual,
                  0))
          == ___FIX(___NO_ERR))
        {
          /*
           * Add the current edited line to the history.
           */

          lineeditor_history *next_line;

          if ((e = lineeditor_history_setup (d, &next_line))
              == ___FIX(___NO_ERR))
            {
              if ((e = lineeditor_history_begin_edit (d, next_line))
                  == ___FIX(___NO_ERR) &&
                  (e = lineeditor_move_edit_point (d, edited->length))
                  == ___FIX(___NO_ERR) &&
                  (e = lineeditor_newline (d))
                  == ___FIX(___NO_ERR))
                {
                  extensible_string_cleanup (&d->hist_last->actual);
                  d->hist_last->actual = actual;
                  lineeditor_history_add_last (d, next_line);
                  lineeditor_history_trim (d);
                }
              else
                lineeditor_history_cleanup (d, next_line); /* ignore error */
            }

          if (e != ___FIX(___NO_ERR))
            extensible_string_cleanup (&actual);
        }
    }

  if (e == ___FIX(___NO_ERR))
    {
      /*
       * Revert history lines to their nonedited state.
       */

      lineeditor_history *h = d->hist_last;

      for (;;)
        {
          h = h->prev;
          if (h == d->hist_last)
            break;
          lineeditor_history_end_edit (d, h);
        }

      /*
       * Prepare editing of next line.
       */

      d->editing_line = 0;
      d->prompt_length = 0;
    }

  return e;
}


___HIDDEN ___SCMOBJ lineeditor_end_paren_balance
   ___P((___device_tty *self),
        (self)
___device_tty *self;)
{
  ___device_tty *d = self;

  if (d->current.paren_balance_in_progress)
    {
      d->current.paren_balance_in_progress = 0;
      if (d->editing_line)
        return lineeditor_move_edit_point
                 (d,
                  d->current.edit_point);
    }

  return ___FIX(___NO_ERR);
}


___HIDDEN ___SCMOBJ lineeditor_process_single_event
   ___P((___device_tty *self,
         lineeditor_event *ev),
        (self,
         ev)
___device_tty *self;
lineeditor_event *ev;)
{
  ___device_tty *d = self;
  extensible_string *edited = &d->current.hist->edited;

  switch (ev->event_kind)
    {
    case LINEEDITOR_EV_NONE:
      return ___FIX(___NO_ERR);

    case LINEEDITOR_EV_EOF:
      return lineeditor_line_done (d, 1);

    case LINEEDITOR_EV_KEY:
      if (ev->event_char < ___UNICODE_SPACE || /* discard control characters */
          ev->event_char == ___UNICODE_RUBOUT)
        return ___FIX(___INVALID_OP_ERR);
      return lineeditor_insert_chars (d, &ev->event_char, 1);

    case LINEEDITOR_EV_RETURN:
      return lineeditor_line_done (d, 0);

    case LINEEDITOR_EV_BACK:
      return lineeditor_delete_chars (d, d->current.edit_point-1, 0);

    case LINEEDITOR_EV_BACK_WORD:
    case LINEEDITOR_EV_BACK_SEXPR:
      {
        int i;
        int dir = (ev->event_kind == LINEEDITOR_EV_BACK_WORD)
                  ? BACK_WORD
                  : BACK_SEXPR;
        if (!lineeditor_word_boundary (d, dir, d->current.edit_point, &i))
          return ___FIX(___INVALID_OP_ERR);
        return lineeditor_delete_chars (d, i, 1);
      }

    case LINEEDITOR_EV_TAB:
      return lineeditor_word_completion (d);

    case LINEEDITOR_EV_MARK:
      d->current.mark_point = d->current.edit_point;
      return ___FIX(___NO_ERR);

    case LINEEDITOR_EV_PASTE:
      return lineeditor_paste_from_clipboard (d);

    case LINEEDITOR_EV_CUT:
      return lineeditor_delete_chars (d, d->current.mark_point, 1);

    case LINEEDITOR_EV_CUT_RIGHT:
      return lineeditor_delete_chars (d, edited->length, 1);

    case LINEEDITOR_EV_CUT_LEFT:
      return lineeditor_delete_chars (d, 0, 1);

    case LINEEDITOR_EV_REFRESH:
      return lineeditor_refresh (d);

    case LINEEDITOR_EV_TRANSPOSE:
      {
        int i = d->current.edit_point;
        if (i <= 0 ||
            edited->length < 2)
          return ___FIX(___INVALID_OP_ERR);
        if (i == edited->length)
          return lineeditor_transpose_chars (d, i-2, i-1, i-1, i);
        else
          return lineeditor_transpose_chars (d, i-1, i, i, i+1);
      }

    case LINEEDITOR_EV_TRANSPOSE_WORD:
    case LINEEDITOR_EV_TRANSPOSE_SEXPR:
      {
        int start1;
        int end1;
        int start2;
        int end2;
        int dir = (ev->event_kind == LINEEDITOR_EV_TRANSPOSE_WORD)
                  ? FORW_WORD
                  : FORW_SEXPR;
        if (!lineeditor_word_boundary (d, dir, d->current.edit_point, &end2) ||
            !lineeditor_word_boundary (d, dir+1, end2, &start2) ||
            !lineeditor_word_boundary (d, dir+1, start2, &start1) ||
            !lineeditor_word_boundary (d, dir, start1, &end1))
          return ___FIX(___INVALID_OP_ERR);
        return lineeditor_transpose_chars (d, start1, end1, start2, end2);
      }

    case LINEEDITOR_EV_UP:
      return lineeditor_move_history_relative (d, 1);

    case LINEEDITOR_EV_DOWN:
      return lineeditor_move_history_relative (d, 0);

    case LINEEDITOR_EV_RIGHT:
      return lineeditor_move_edit_point (d, d->current.edit_point+1);

    case LINEEDITOR_EV_RIGHT_WORD:
    case LINEEDITOR_EV_RIGHT_SEXPR:
      {
        int i;
        int dir = (ev->event_kind == LINEEDITOR_EV_RIGHT_WORD)
                  ? FORW_WORD
                  : FORW_SEXPR;
        lineeditor_word_boundary (d, dir, d->current.edit_point, &i);
        return lineeditor_move_edit_point (d, i);
      }

    case LINEEDITOR_EV_LEFT:
      return lineeditor_move_edit_point (d, d->current.edit_point-1);

    case LINEEDITOR_EV_LEFT_WORD:
    case LINEEDITOR_EV_LEFT_SEXPR:
      {
        int i;
        int dir = (ev->event_kind == LINEEDITOR_EV_LEFT_WORD)
                  ? BACK_WORD
                  : BACK_SEXPR;
        lineeditor_word_boundary (d, dir, d->current.edit_point, &i);
        return lineeditor_move_edit_point (d, i);
      }

    case LINEEDITOR_EV_HOME:
      return lineeditor_move_edit_point (d, 0);

    case LINEEDITOR_EV_HOME_DOC:
      return lineeditor_move_history (d, d->hist_last->next);

    case LINEEDITOR_EV_INSERT:
      return ___FIX(___INVALID_OP_ERR);

    case LINEEDITOR_EV_DELETE:
      if (edited->length == 0)
        return lineeditor_line_done (d, 1);
      else
        return lineeditor_delete_chars (d, d->current.edit_point+1, 0);

    case LINEEDITOR_EV_DELETE_WORD:
    case LINEEDITOR_EV_DELETE_SEXPR:
      {
        int i;
        int dir = (ev->event_kind == LINEEDITOR_EV_DELETE_WORD)
                  ? FORW_WORD
                  : FORW_SEXPR;
        if (!lineeditor_word_boundary (d, dir, d->current.edit_point, &i))
          return ___FIX(___INVALID_OP_ERR);
        return lineeditor_delete_chars (d, i, 1);
      }

    case LINEEDITOR_EV_END:
      return lineeditor_move_edit_point (d, edited->length);

    case LINEEDITOR_EV_END_DOC:
      return lineeditor_move_history (d, d->hist_last);

    case LINEEDITOR_EV_F1:
    case LINEEDITOR_EV_META_F1:
    case LINEEDITOR_EV_F2:
    case LINEEDITOR_EV_META_F2:
    case LINEEDITOR_EV_F3:
    case LINEEDITOR_EV_META_F3:
    case LINEEDITOR_EV_F4:
    case LINEEDITOR_EV_META_F4:
#ifdef LINEEDITOR_SUPPORT_F5_TO_F12
    case LINEEDITOR_EV_F5:
    case LINEEDITOR_EV_META_F5:
    case LINEEDITOR_EV_F6:
    case LINEEDITOR_EV_META_F6:
    case LINEEDITOR_EV_F7:
    case LINEEDITOR_EV_META_F7:
    case LINEEDITOR_EV_F8:
    case LINEEDITOR_EV_META_F8:
    case LINEEDITOR_EV_F9:
    case LINEEDITOR_EV_META_F9:
    case LINEEDITOR_EV_F10:
    case LINEEDITOR_EV_META_F10:
    case LINEEDITOR_EV_F11:
    case LINEEDITOR_EV_META_F11:
    case LINEEDITOR_EV_F12:
    case LINEEDITOR_EV_META_F12:
#endif
      {
        ___C command[7];
        command[0] = ___UNICODE_SHARP;
        command[1] = ___UNICODE_VBAR;
        command[2] = ___UNICODE_VBAR;
        command[3] = ___UNICODE_SHARP;
        command[4] = ___UNICODE_COMMA;
        switch (ev->event_kind)
          {
#ifdef LINEEDITOR_SUPPORT_F5_TO_F12
          case LINEEDITOR_EV_F8:
            command[5] = ___UNICODE_LOWER_C;
            break;
          case LINEEDITOR_EV_F9:
            command[5] = ___UNICODE_MINUS;
            break;
          case LINEEDITOR_EV_F10:
            command[5] = ___UNICODE_PLUS;
            break;
          case LINEEDITOR_EV_F11:
            command[5] = ___UNICODE_LOWER_S;
            break;
          case LINEEDITOR_EV_F12:
            command[5] = ___UNICODE_LOWER_L;
            break;
#endif
          default:
            command[5] = ___UNICODE_LOWER_T;
            break;
          }
        command[6] = ___UNICODE_SEMICOLON;
        if (lineeditor_move_edit_point (d, 0)
            == ___FIX(___NO_ERR) &&
            lineeditor_delete_chars (d, edited->length, 0)
            == ___FIX(___NO_ERR) &&
            lineeditor_insert_chars (d, command, 7)
            == ___FIX(___NO_ERR))
          return lineeditor_line_done (d, 0);
        break;
      }
    }

  return ___FIX(___INVALID_OP_ERR);
}


___HIDDEN ___SCMOBJ lineeditor_process_events
   ___P((___device_tty *self),
        (self)
___device_tty *self;)
{
#define AGGREGATION_BUFFER_SIZE (80*50)

  ___device_tty *d = self;
  ___SCMOBJ e1;
  ___SCMOBJ e2;
  ___C aggregation_buffer[AGGREGATION_BUFFER_SIZE];
  lineeditor_event ev;
  int i;
  struct lineeditor_state_undo_struct previous;

  /*
   * Process events only if no input line is currently available.
   */

  if (d->input_line.buffer != NULL)
    return ___FIX(0);

  /*
   * Process events only if no line editing output is pending.
   */

  if ((e1 = lineeditor_output_drain (d)) != ___FIX(___NO_ERR))
    return e1;

  /*
   * Save state so that we can undo if there is an error.
   */

  d->current.paren_balance_trigger = 0;

  previous = d->current;

  i = 0;

  ev.event_kind = LINEEDITOR_EV_NONE;

  for (;;)
    {
      if ((e1 = lineeditor_get_event (d, &ev)) != ___FIX(___NO_ERR) ||
          ev.event_kind == LINEEDITOR_EV_NONE)
        break;

      if (ev.event_kind != LINEEDITOR_EV_KEY ||
          ev.event_char < ___UNICODE_SPACE ||
          ev.event_char == ___UNICODE_RUBOUT)
        break;

      aggregation_buffer[i++] = ev.event_char;

      ev.event_kind = LINEEDITOR_EV_NONE;

      if (i == AGGREGATION_BUFFER_SIZE)
        break;
    }

  e2 = lineeditor_insert_chars (d, aggregation_buffer, i);
  if (e1 == ___FIX(___NO_ERR))
    e1 = e2;

  e2 = lineeditor_process_single_event (d, &ev);
  if (e1 == ___FIX(___NO_ERR))
    {
      if (ev.event_kind == LINEEDITOR_EV_NONE)
        e1 = ___FIX(i);
      else
        e1 = ___FIX(i+1);
    }

  if (e1 == ___FIX(___INVALID_OP_ERR))
    {
      /*
       * Undo line editing operation.
       */

      ___C c = ___UNICODE_BELL;

      extensible_string_set_length
        (&d->output_char,
         0,
         1); /* ignore error */

      d->output_char.length = 0; /* in case set_length failed */
      d->output_char_lo = 0;

      d->current = previous;

      e1 = lineeditor_output (d, &c, 1);
    }

  if (d->current.paren_balance_trigger)
    {
      /*
       * Parenthesis balancing started in this round of event
       * processing.
       */

      ___time duration;

      ___time_get_current_time (&d->current.paren_balance_end);
      ___time_from_nsecs (&duration, 0, d->paren_balance_duration_nsecs);
      ___time_add (&d->current.paren_balance_end, duration);

      d->current.paren_balance_in_progress = 1;
    }
  else if (d->current.paren_balance_in_progress)
    {
      /*
       * Parenthesis balancing did not start in this round of event
       * processing and parenthesis balancing is in progress, check if
       * parenthesis balancing should end.
       */

      if (i > 0 || ev.event_kind != LINEEDITOR_EV_NONE)
        lineeditor_end_paren_balance (d); /* ignore error */
      else
        {
          ___time now;
          ___time_get_current_time (&now);
          if (!___time_less (now, d->current.paren_balance_end))
            lineeditor_end_paren_balance (d); /* ignore error */
        }
    }

  e2 = lineeditor_output_drain (d);
  if (e2 != ___FIX(___NO_ERR))
    e1 = e2;

  return e1;
}


___HIDDEN ___SCMOBJ lineeditor_read_line
   ___P((___device_tty *self),
        (self)
___device_tty *self;)
{
  ___device_tty *d = self;

  if (!d->editing_line)
    {
      d->editing_line = 1;
      d->current.edit_point = 0;
      d->current.completion_point = 0;
      d->current.mark_point = 0;
      d->current.hist = d->hist_last;
      d->current.line_start = d->terminal_row * d->terminal_nb_cols + d->terminal_col;
      if (lineeditor_process_events (d) <= ___FIX(0))
        d->editing_line = 0;
    }
  else
    lineeditor_process_events (d); /* ignore error */

  if (d->input_line.buffer == NULL)
    return ___ERR_CODE_EAGAIN;

  return ___FIX(___NO_ERR);
}


