int chars_to_bytes
   ___P((___C *char_buf,
         int *char_buf_avail,
         ___U8 *byte_buf,
         int *byte_buf_avail,
         int *encoding_state),
        (char_buf,
         char_buf_avail,
         byte_buf,
         byte_buf_avail,
         encoding_state)
___C *char_buf;
int *char_buf_avail;
___U8 *byte_buf;
int *byte_buf_avail;
int *encoding_state;)
{
  int result;
  ___UCS_4 c;
  ___C *clo = char_buf;
  ___C *chi = char_buf + *char_buf_avail;
  ___U8 *blo = byte_buf;
  ___U8 *bhi = byte_buf + *byte_buf_avail;
  int state = *encoding_state;

  result = ___CONVERSION_DONE;

  /* empty character buffer as much as possible */

  if (clo < chi)
    {
      /* the character buffer is not empty */

      switch (___CHAR_ENCODING(state))
        {
        default:
        case ___CHAR_ENCODING_ASCII:
        case ___CHAR_ENCODING_ISO_8859_1:
          ENCODE_CHARS_LOOP(encode_next_ISO_8859_1,
                            bytes_per_ISO_8859_1,
                            max_ISO_8859_1,
                            put_ISO_8859_1);

        case ___CHAR_ENCODING_UTF_8:
          {
            encode_next_UTF_8:
            c = *clo++;
            if (___MAX_CHR <= max_UTF_8 ||
                c <= max_UTF_8)
              {
                blo += bytes_per_UTF_8;
                if (blo <= bhi)
                  {
                    if (c != char_EOL)
                      {
                        put_UTF_8(-1,c);
                        if (clo < chi)
                          goto encode_next_UTF_8;
                      }
                    else
                      {
                        ENCODE_EOL(encode_next_UTF_8,bytes_per_UTF_8,put_UTF_8);
                      }
                  }
                else
                  {
                    blo -= bytes_per_UTF_8;
                    clo--;
                    goto encode_chars_end;
                  }
              }
            else
              {
                ___U8 *p;
                int bytes;
                if      (c <= 0x7ff)      bytes = 2;
                else if (c <= 0xffff)     bytes = 3;
                else if (c <= 0x1fffff)   bytes = 4;
                else if (c <= 0x3ffffff)  bytes = 5;
                else if (c <= 0x7fffffff) bytes = 6;
                else
                  {
                    clo--;
                    if (clo == char_buf)
                      result = ___ILLEGAL_CHAR;
                    goto encode_chars_end;
                  }
                p = blo + bytes;
                if (p <= bhi)
                  {
                    blo = p;
                    switch (bytes)
                      {
                      case 6:  *--p = 0x80+(c&0x3f); c >>= 6;
                      case 5:  *--p = 0x80+(c&0x3f); c >>= 6;
                      case 4:  *--p = 0x80+(c&0x3f); c >>= 6;
                      case 3:  *--p = 0x80+(c&0x3f); c >>= 6;
                      default: *--p = 0x80+(c&0x3f); c >>= 6;
                      }
                    *--p = 0xff - (0xff>>bytes) + c;
                    if (clo < chi)
                      goto encode_next_UTF_8;
                  }
                else
                  {
                    clo--;
                    goto encode_chars_end;
                  }
              }
            break;
          }

        case ___CHAR_ENCODING_UTF_16:
          blo += bytes_per_UTF_16;
          if (blo > bhi)
            {
              blo -= bytes_per_UTF_16;
              goto encode_chars_end;
            }
#ifdef ___DEFAULT_CHAR_ENCODING_TO_BIG_ENDIAN
          put_UTF_16BE(-1,___UNICODE_BOM);
          state += ___CHAR_ENCODING_UTF_16BE-___CHAR_ENCODING_UTF_16;
          goto encode_next_UTF_16BE;
#else
          put_UTF_16LE(-1,___UNICODE_BOM);
          state += ___CHAR_ENCODING_UTF_16LE-___CHAR_ENCODING_UTF_16;
          goto encode_next_UTF_16LE;
#endif

        case ___CHAR_ENCODING_UTF_16BE:
          {
            encode_next_UTF_16BE:
            c = *clo++;
            if (c <= 0xdbff)
              {
                blo += bytes_per_UTF_16;
                if (blo <= bhi)
                  {
                    if (c != char_EOL)
                      {
                        put_UTF_16BE(-1,c);
                        if (clo < chi)
                          goto encode_next_UTF_16BE;
                      }
                    else
                      {
                        ENCODE_EOL(encode_next_UTF_16BE,bytes_per_UTF_16,put_UTF_16BE);
                      }
                  }
                else
                  {
                    blo -= bytes_per_UTF_16;
                    clo--;
                    goto encode_chars_end;
                  }
              }
            else if (c > 0xffff)
              {
                blo += 2*bytes_per_UTF_16;
                if (blo <= bhi)
                  {
                    c -= 0x10000;
                    put_UTF_16BE(-2,0xd800+((c>>10)&0x3ff));
                    put_UTF_16BE(-1,0xdc00+(c&0x3ff));
                    if (clo < chi)
                      goto encode_next_UTF_16BE;
                  }
                else
                  {
                    blo -= 2*bytes_per_UTF_16;
                    clo--;
                    goto encode_chars_end;
                  }
              }
            else if (c > 0xdfff)
              {
                blo += bytes_per_UTF_16;
                if (blo <= bhi)
                  {
                    put_UTF_16BE(-1,c);
                    if (clo < chi)
                      goto encode_next_UTF_16BE;
                  }
                else
                  {
                    blo -= bytes_per_UTF_16;
                    clo--;
                    goto encode_chars_end;
                  }
              }
            else
              {
                clo--;
                if (clo == char_buf)
                  result = ___ILLEGAL_CHAR;
                goto encode_chars_end;
              }
            break;
          }

        case ___CHAR_ENCODING_UTF_16LE:
          {
            encode_next_UTF_16LE:
            c = *clo++;
            if (c <= 0xdbff)
              {
                blo += bytes_per_UTF_16;
                if (blo <= bhi)
                  {
                    if (c != char_EOL)
                      {
                        put_UTF_16LE(-1,c);
                        if (clo < chi)
                          goto encode_next_UTF_16LE;
                      }
                    else
                      {
                        ENCODE_EOL(encode_next_UTF_16LE,bytes_per_UTF_16,put_UTF_16LE);
                      }
                  }
                else
                  {
                    blo -= bytes_per_UTF_16;
                    clo--;
                    goto encode_chars_end;
                  }
              }
            else if (c > 0xffff)
              {
                blo += 2*bytes_per_UTF_16;
                if (blo <= bhi)
                  {
                    c -= 0x10000;
                    put_UTF_16LE(-2,0xd800+((c>>10)&0x3ff));
                    put_UTF_16LE(-1,0xdc00+(c&0x3ff));
                    if (clo < chi)
                      goto encode_next_UTF_16LE;
                  }
                else
                  {
                    blo -= 2*bytes_per_UTF_16;
                    clo--;
                    goto encode_chars_end;
                  }
              }
            else if (c > 0xdfff)
              {
                blo += bytes_per_UTF_16;
                if (blo <= bhi)
                  {
                    put_UTF_16LE(-1,c);
                    if (clo < chi)
                      goto encode_next_UTF_16LE;
                  }
                else
                  {
                    blo -= bytes_per_UTF_16;
                    clo--;
                    goto encode_chars_end;
                  }
              }
            else
              {
                clo--;
                if (clo == char_buf)
                  result = ___ILLEGAL_CHAR;
                goto encode_chars_end;
              }
            break;
          }

        case ___CHAR_ENCODING_UTF_FALLBACK_ASCII:
        case ___CHAR_ENCODING_UTF_FALLBACK_ISO_8859_1:
        case ___CHAR_ENCODING_UTF_FALLBACK_UTF_8:
        case ___CHAR_ENCODING_UTF_FALLBACK_UTF_16:
        case ___CHAR_ENCODING_UTF_FALLBACK_UTF_16BE:
        case ___CHAR_ENCODING_UTF_FALLBACK_UTF_16LE:
          blo += 3;
          if (blo > bhi)
            {
              blo -= 3;
              goto encode_chars_end;
            }
          put_UTF_8(-3,0xef); /* UTF-8 BOM */
          put_UTF_8(-2,0xbb);
          put_UTF_8(-1,0xbf);
          state += ___CHAR_ENCODING_UTF_8 - ___CHAR_ENCODING(state);
          goto encode_next_UTF_8;

        case ___CHAR_ENCODING_UCS_2:
          blo += bytes_per_UCS_2;
          if (blo > bhi)
            {
              blo -= bytes_per_UCS_2;
              goto encode_chars_end;
            }
#ifdef ___DEFAULT_CHAR_ENCODING_TO_BIG_ENDIAN
          put_UCS_2BE(-1,___UNICODE_BOM);
          state += ___CHAR_ENCODING_UCS_2BE-___CHAR_ENCODING_UCS_2;
          goto encode_next_UCS_2BE;
#else
          put_UCS_2LE(-1,___UNICODE_BOM);
          state += ___CHAR_ENCODING_UCS_2LE-___CHAR_ENCODING_UCS_2;
          goto encode_next_UCS_2LE;
#endif

        case ___CHAR_ENCODING_UCS_2BE:
          ENCODE_CHARS_LOOP(encode_next_UCS_2BE,
                            bytes_per_UCS_2,
                            max_UCS_2,
                            put_UCS_2BE);

        case ___CHAR_ENCODING_UCS_2LE:
          ENCODE_CHARS_LOOP(encode_next_UCS_2LE,
                            bytes_per_UCS_2,
                            max_UCS_2,
                            put_UCS_2LE);

        case ___CHAR_ENCODING_UCS_4:
          blo += bytes_per_UCS_4;
          if (blo > bhi)
            {
              blo -= bytes_per_UCS_4;
              goto encode_chars_end;
            }
#ifdef ___DEFAULT_CHAR_ENCODING_TO_BIG_ENDIAN
          put_UCS_4BE(-1,___UNICODE_BOM);
          state += ___CHAR_ENCODING_UCS_4BE-___CHAR_ENCODING_UCS_4;
          goto encode_next_UCS_4BE;
#else
          put_UCS_4LE(-1,___UNICODE_BOM);
          state += ___CHAR_ENCODING_UCS_4LE-___CHAR_ENCODING_UCS_4;
          goto encode_next_UCS_4LE;
#endif

        case ___CHAR_ENCODING_UCS_4BE:
          ENCODE_CHARS_LOOP(encode_next_UCS_4BE,
                            bytes_per_UCS_4,
                            max_UCS_4,
                            put_UCS_4BE);

        case ___CHAR_ENCODING_UCS_4LE:
          ENCODE_CHARS_LOOP(encode_next_UCS_4LE,
                            bytes_per_UCS_4,
                            max_UCS_4,
                            put_UCS_4LE);
        }
    }

  encode_chars_end:

  /*
   * When the character buffer is empty or there is at least one
   * character that was converted into some bytes, result ==
   * ___CONVERSION_DONE.  The char_buf_avail and byte_buf_avail are
   * adjusted to indicate how many characters were processed and how
   * many bytes were added to the byte buffer.  The conversion ends
   * when the byte buffer is filled or the character buffer is emptied
   * or past the first character that is illegal.  Errors are only
   * reported when they are at the head of the character buffer.  When
   * the first character is an illegal character, result ==
   * ___ILLEGAL_CHAR and char_buf_avail and byte_buf_avail will not
   * change.
   */

  *char_buf_avail = chi - clo;
  *byte_buf_avail = bhi - blo;
  *encoding_state = state;

  return result;
}


