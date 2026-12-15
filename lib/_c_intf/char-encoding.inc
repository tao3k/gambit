/*---------------------------------------------------------------------------*/

/* Utilities for UTF-8 encoding of characters. */


/*
 * '___UTF_8_bytes (c)' returns the number of bytes that are needed to
 * encode the character 'c' using the UTF-8 variable-length encoding.
 * If the character is not legal, 0 is returned.
 */

int ___UTF_8_bytes
   ___P((___UCS_4 c),
        (c)
___UCS_4 c;)
{
  if (c <= 0x7f) return 1;
  if (c <= 0x7ff) return 2;
  if (c <= 0xffff)
    {
#ifdef ___REJECT_ILLEGAL_UCS_4
      if (c > 0xd7ff && (c <= 0xdfff || c > 0xfffd)) return 0;
#endif
      return 3;
    }
  if (c <= 0x1fffff) return 4;
  if (c <= 0x3ffffff) return 5;
#ifdef ___REJECT_ILLEGAL_UCS_4
  if (c > 0x7fffffff) return 0;
#endif
  return 6;
}


/*
 * '___UTF_8_put (ptr, c)' converts the character 'c' into its UTF-8
 * variable-length encoding.  'ptr' is a pointer to a byte pointer
 * designating the start of the UTF-8 encoding.  On return the byte
 * pointer points to the first byte following the UTF-8 encoding.  If
 * the character is not legal, the pointer is not updated.
 */

void ___UTF_8_put
   ___P((___UTF_8STRING *ptr,
         ___UCS_4 c),
        (ptr,
         c)
___UTF_8STRING *ptr;
___UCS_4 c;)
{
  ___UTF_8STRING p = *ptr;
  if (c <= 0x7f)
    {
      *p++ = c;
      *ptr = p;
    }
  else
    {
      int bytes;
      if (c <= 0x7ff) bytes = 2;
      else if (c <= 0xffff)
        {
#ifdef ___REJECT_ILLEGAL_UCS_4
          if (c > 0xd7ff && (c <= 0xdfff || c > 0xfffd)) return;
#endif
          bytes = 3;
        }
      else if (c <= 0x1fffff) bytes = 4;
      else if (c <= 0x3ffffff) bytes = 5;
#ifdef ___REJECT_ILLEGAL_UCS_4
      else if (c > 0x7fffffff) return;
#endif
      else bytes = 6;
      p += bytes;
      *ptr = p;
      switch (bytes)
        {
          case 6:  *--p = 0x80+(c&0x3f); c >>= 6;
          case 5:  *--p = 0x80+(c&0x3f); c >>= 6;
          case 4:  *--p = 0x80+(c&0x3f); c >>= 6;
          case 3:  *--p = 0x80+(c&0x3f); c >>= 6;
          default: *--p = 0x80+(c&0x3f); c >>= 6;
        }
      *--p = 0xff - (0xff>>bytes) + c;
    }
}


/*
 * '___UTF_8_get (ptr)' converts a UTF-8 variable-length encoding to
 * the character it encodes.  'ptr' is a pointer to a byte pointer
 * designating the start of the UTF-8 encoding.  If the encoding is
 * legal, the byte pointer will point to the first byte following the
 * UTF-8 encoding and the character is returned.  If the encoding is
 * illegal, the byte pointer is not updated and 0 is returned.
 */

___UCS_4 ___UTF_8_get
   ___P((___UTF_8STRING *ptr),
        (ptr)
___UTF_8STRING *ptr;)
{
  ___UTF_8STRING p = *ptr;
  unsigned char byte = *p++;
  ___UCS_4 c;
  int bits;
  if (byte <= 0x7f)
    {
      *ptr = p;
      return byte;
    }
  if (byte <= 0xbf || byte > 0xfd)
    return 0; /* illegal first byte */
  c = byte; /* upper bits are removed later */
  bits = 6;
  while (byte & 0x40)
    {
      unsigned char next = *p++;
      if (next <= 0x7f || next > 0xbf)
        return 0; /* faulty byte found after the first byte */
      c = (c << 6) + (next & 0x3f);
      byte <<= 1;
      bits += 5;
    }
  c &= ___CAST(___U32,1<<bits)-1;
#ifdef ___REJECT_ILLEGAL_UCS_4
  if ((c > 0xd7ff && c <= 0xdfff) ||
      (c > 0xfffd && c <= 0xffff))
    return 0; /* it is not a legal UCS-4 character */
  if (c < 0x80 ||
      c < ((___UCS_4)1<<(bits-5)))
    return 0; /* character was not encoded with the shortest sequence */
#endif
  *ptr = p;
  return c;
}


/*---------------------------------------------------------------------------*/

/*
 * Decoding/encoding of a buffer of characters (of type ___C) to a
 * buffer of bytes (of type ___U8) in a certain encoding.
 */


#define bytes_per_ISO_8859_1 1
#define max_ISO_8859_1       0xff

#define bytes_per_UTF_8  1 /* optimization for 1 byte case */
#define max_UTF_8        0x7f

#define bytes_per_UTF_16 2 /* optimization for 2 byte case */
#define max_UTF_16       0x10ffff

#define bytes_per_UCS_2  2
#define max_UCS_2        0xffff

#define bytes_per_UCS_4  4
#define max_UCS_4        0x7fffffff


#define DECODE_EOL(loop_label) \
if (c != ___UNICODE_LINEFEED) \
  { \
    if (c != ___UNICODE_RETURN) \
      { \
        state = ___DECODE_STATE_MASK(state)+___DECODE_STATE_NONE; \
        *clo++ = c; \
        if (clo < chi) \
          goto loop_label; \
      } \
    else \
      { \
        int eol = ___EOL_ENCODING(state); \
        if (eol != ___EOL_ENCODING_LF) \
          { \
            if (eol != ___EOL_ENCODING_CR) \
              { \
                int rs = ___DECODE_STATE(state); \
                if (rs == ___DECODE_STATE_LF) \
                  { \
                    state += ___DECODE_STATE_NONE-___DECODE_STATE_LF; \
                    goto loop_label; \
                  } \
                state += ___DECODE_STATE_CR-rs; \
              } \
            c = char_EOL; \
          } \
        *clo++ = c; \
        if (clo < chi) \
          goto loop_label; \
      } \
  } \
else \
  { \
    int eol = ___EOL_ENCODING(state); \
    if (eol != ___EOL_ENCODING_CR) \
      { \
        if (eol != ___EOL_ENCODING_LF) \
          { \
            int rs = ___DECODE_STATE(state); \
            if (rs == ___DECODE_STATE_CR) \
              { \
                state += ___DECODE_STATE_NONE-___DECODE_STATE_CR; \
                goto loop_label; \
              } \
            state += ___DECODE_STATE_LF-rs; \
          } \
        c = char_EOL; \
      } \
    *clo++ = c; \
    if (clo < chi) \
      goto loop_label; \
  }


#define DECODE_CHARS_LOOP(loop_label,bytes_per_char,max_char,get_char) \
loop_label: \
blo += bytes_per_char; \
if (blo <= bhi) \
  { \
    c = get_char(-1); \
    if (max_char <= ___MAX_CHR || \
        c <= ___MAX_CHR) \
      { \
        DECODE_EOL(loop_label) \
      } \
    else if (blo - bytes_per_char == byte_buf) \
      result = ___ILLEGAL_CHAR; \
    else \
      blo -= bytes_per_char; \
  } \
else \
  { \
    blo -= bytes_per_char; \
    if (bytes_per_char > 1 && \
        blo == byte_buf) \
      result = ___INCOMPLETE_CHAR; \
  } \
break;


#define ENCODE_EOL(loop_label,bytes_per_char,put_char) \
switch (___EOL_ENCODING(state)) \
  { \
  case ___EOL_ENCODING_CR: \
    put_char(-1,___UNICODE_RETURN); \
    break; \
  case ___EOL_ENCODING_CRLF: \
    blo += bytes_per_char; \
    if (blo > bhi) \
      { \
        blo -= 2*bytes_per_char; \
        clo--; \
        goto encode_chars_end; \
      } \
    put_char(-2,___UNICODE_RETURN); \
  default: \
    put_char(-1,___UNICODE_LINEFEED); \
    break; \
  } \
if (!___FULLY_BUFFERED(state)) \
  goto encode_chars_end; /* must empty byte buffer */ \
else if (clo < chi) \
  goto loop_label;


#define ENCODE_CHARS_LOOP(loop_label,bytes_per_char,max_char,put_char) \
loop_label: \
c = *clo++; \
if (___MAX_CHR <= max_char || \
    c <= max_char) \
  { \
    blo += bytes_per_char; \
    if (blo <= bhi) \
      { \
        if (c != char_EOL) \
          { \
            put_char(-1,c); \
            if (clo < chi) \
              goto loop_label; \
          } \
        else \
          { \
            ENCODE_EOL(loop_label,bytes_per_char,put_char); \
          } \
      } \
    else \
      { \
        blo -= bytes_per_char; \
        clo--; \
        goto encode_chars_end; \
      } \
  } \
else \
  { \
    clo--; \
    if (clo == char_buf) \
      result = ___ILLEGAL_CHAR; \
    goto encode_chars_end; \
  } \
break;


#define get_ISO_8859_1(i) \
blo[(i)*bytes_per_ISO_8859_1]

#define get_UTF_8(i) \
blo[(i)*bytes_per_UTF_8]

#define get_UTF_16BE(i) \
(___CAST(___UTF_16,blo[(i)*bytes_per_UTF_16+0]) << 8) + \
___CAST(___UTF_16,blo[(i)*bytes_per_UTF_16+1])

#define get_UTF_16LE(i) \
(___CAST(___UTF_16,blo[(i)*bytes_per_UTF_16+1]) << 8) + \
___CAST(___UTF_16,blo[(i)*bytes_per_UTF_16+0])

#define get_UCS_2BE(i) \
(___CAST(___UCS_2,blo[(i)*bytes_per_UCS_2+0]) << 8) + \
___CAST(___UCS_2,blo[(i)*bytes_per_UCS_2+1])

#define get_UCS_2LE(i) \
(___CAST(___UCS_2,blo[(i)*bytes_per_UCS_2+1]) << 8) + \
___CAST(___UCS_2,blo[(i)*bytes_per_UCS_2+0])

#define get_UCS_4BE(i) \
(((((___CAST(___UCS_4,blo[(i)*bytes_per_UCS_4+0]) << 8) + \
    ___CAST(___UCS_4,blo[(i)*bytes_per_UCS_4+1])) << 8) + \
  ___CAST(___UCS_4,blo[(i)*bytes_per_UCS_4+2])) << 8) + \
___CAST(___UCS_4,blo[(i)*bytes_per_UCS_4+3])

#define get_UCS_4LE(i) \
(((((___CAST(___UCS_4,blo[(i)*bytes_per_UCS_4+3]) << 8) + \
    ___CAST(___UCS_4,blo[(i)*bytes_per_UCS_4+2])) << 8) + \
  ___CAST(___UCS_4,blo[(i)*bytes_per_UCS_4+1])) << 8) + \
___CAST(___UCS_4,blo[(i)*bytes_per_UCS_4+0])

#define put_ISO_8859_1(i,c) \
blo[(i)*bytes_per_ISO_8859_1] = (c);

#define put_UTF_8(i,c) \
blo[(i)*bytes_per_UTF_8] = (c);

#define put_UTF_16BE(i,c) \
blo[(i)*bytes_per_UTF_16+1] = (c) & 0xff; \
blo[(i)*bytes_per_UTF_16+0] = ((c)>>8) & 0xff;

#define put_UTF_16LE(i,c) \
blo[(i)*bytes_per_UTF_16+0] = (c) & 0xff; \
blo[(i)*bytes_per_UTF_16+1] = ((c)>>8) & 0xff;

#define put_UCS_2BE(i,c) \
blo[(i)*bytes_per_UCS_2+1] = (c) & 0xff; \
blo[(i)*bytes_per_UCS_2+0] = ((c)>>8) & 0xff;

#define put_UCS_2LE(i,c) \
blo[(i)*bytes_per_UCS_2+0] = (c) & 0xff; \
blo[(i)*bytes_per_UCS_2+1] = ((c)>>8) & 0xff;

#define put_UCS_4BE(i,c) \
blo[(i)*bytes_per_UCS_4+3] = (c) & 0xff; \
blo[(i)*bytes_per_UCS_4+2] = ((c)>>8) & 0xff; \
blo[(i)*bytes_per_UCS_4+1] = ((c)>>16) & 0xff; \
blo[(i)*bytes_per_UCS_4+0] = ((c)>>24) & 0xff;

#define put_UCS_4LE(i,c) \
blo[(i)*bytes_per_UCS_4+0] = (c) & 0xff; \
blo[(i)*bytes_per_UCS_4+1] = ((c)>>8) & 0xff; \
blo[(i)*bytes_per_UCS_4+2] = ((c)>>16) & 0xff; \
blo[(i)*bytes_per_UCS_4+3] = ((c)>>24) & 0xff;


int chars_from_bytes
   ___P((___C *char_buf,
         int *char_buf_avail,
         ___U8 *byte_buf,
         int *byte_buf_avail,
         int *decoding_state),
        (char_buf,
         char_buf_avail,
         byte_buf,
         byte_buf_avail,
         decoding_state)
___C *char_buf;
int *char_buf_avail;
___U8 *byte_buf;
int *byte_buf_avail;
int *decoding_state;)
{
  int result;
  ___UCS_4 c;
  ___C *clo = char_buf;
  ___C *chi = char_buf + *char_buf_avail;
  ___U8 *blo = byte_buf;
  ___U8 *bhi = byte_buf + *byte_buf_avail;
  int state = *decoding_state;

  result = ___CONVERSION_DONE;

  /* fill character buffer as much as possible */

  if (clo < chi && blo < bhi)
    {
      /* there is still some space in the character buffer and byte buffer */

      dispatch_on_char_encoding:

      switch (___CHAR_ENCODING(state))
        {
        default:
        case ___CHAR_ENCODING_ASCII:
        case ___CHAR_ENCODING_ISO_8859_1:
          DECODE_CHARS_LOOP(decode_next_ISO_8859_1,
                            bytes_per_ISO_8859_1,
                            0xff,
                            get_ISO_8859_1);

        case ___CHAR_ENCODING_UTF_8:
          {
            decode_next_UTF_8:
            blo += bytes_per_UTF_8;
            if (blo <= bhi)
              {
                c = get_UTF_8(-1);
                if (c <= 0x7f)
                  {
                    DECODE_EOL(decode_next_UTF_8);
                  }
                else if (c <= 0xbf || c > 0xfd)
                  {
                    if (blo - bytes_per_UTF_8 == byte_buf)
                      result = ___ILLEGAL_CHAR;
                    else
                      blo -= bytes_per_UTF_8;
                  }
                else
                  {
                    ___U8* orig_blo = blo;
                    ___U8 b0 = c;
                    int bits = 6;
                    while (b0 & 0x40)
                      {
                        ___U8 next = *blo++;
                        if (blo > bhi)
                          {
                            blo = orig_blo-bytes_per_UTF_8;
                            if (blo == byte_buf)
                              result = ___INCOMPLETE_CHAR;
                            goto end_UTF_8;
                          }
                        if (next <= 0x7f || next > 0xbf)
                          {
                            if (orig_blo-bytes_per_UTF_8 == byte_buf)
                              result = ___ILLEGAL_CHAR;
                            else
                              blo = orig_blo-bytes_per_UTF_8;
                            goto end_UTF_8;
                          }
                        c = (c << 6) + (next & 0x3f);
                        b0 <<= 1;
                        bits += 5;
                      }
                    c &= (___CAST(___UCS_4,1)<<bits)-1;
                    if (c >= 0x80 &&
                        c >= (___CAST(___UCS_4,1)<<(bits-5)) &&
                        c <= ___MAX_CHR)
                      {
                        state =
                          ___DECODE_STATE_MASK(state)+___DECODE_STATE_NONE;
                        *clo++ = c;
                        if (clo < chi)
                          goto decode_next_UTF_8;
                      }
                    else
                      {
                        if (orig_blo-bytes_per_UTF_8 == byte_buf)
                          result = ___ILLEGAL_CHAR;
                        else
                          blo = orig_blo-bytes_per_UTF_8;
                      }
                    end_UTF_8:;
                  }
              }
            else
              blo -= bytes_per_UTF_8;
            break;
          }

        case ___CHAR_ENCODING_UTF_16:
          {
            blo += bytes_per_UTF_16;
            if (blo <= bhi)
              {
                ___UCS_4 cle;
                c = get_UTF_16BE(-1);
                if (c == ___UNICODE_BOM)
                  {
                    state += ___CHAR_ENCODING_UTF_16BE-___CHAR_ENCODING_UTF_16;
                    goto decode_next_UTF_16BE;
                  }
                cle = ((c&0xff) << 8) +
                      ((c>>8)&0xff);
                if (cle == ___UNICODE_BOM)
                  {
                    state += ___CHAR_ENCODING_UTF_16LE-___CHAR_ENCODING_UTF_16;
                    goto decode_next_UTF_16LE;
                  }
                blo -= bytes_per_UTF_16;
#ifdef ___DEFAULT_CHAR_ENCODING_TO_BIG_ENDIAN
                state += ___CHAR_ENCODING_UTF_16BE-___CHAR_ENCODING_UTF_16;
                goto decode_next_UTF_16BE;
#else
                state += ___CHAR_ENCODING_UTF_16LE-___CHAR_ENCODING_UTF_16;
                goto decode_next_UTF_16LE;
#endif
              }
            else
              {
                blo -= bytes_per_UTF_16;
                if (bytes_per_UTF_16 > 1 &&
                    blo == byte_buf)
                  result = ___INCOMPLETE_CHAR;
              }
            break;
          }

        case ___CHAR_ENCODING_UTF_16BE:
          {
            decode_next_UTF_16BE:
            blo += bytes_per_UTF_16;
            if (blo <= bhi)
              {
                c = get_UTF_16BE(-1);
                if (c <= 0xd7ff)
                  {
                    if (c <= ___MAX_CHR)
                      {
                        DECODE_EOL(decode_next_UTF_16BE);
                      }
                    else
                      {
                        if (blo-bytes_per_UTF_16 == byte_buf)
                          result = ___ILLEGAL_CHAR;
                        else
                          blo = blo-bytes_per_UTF_16;
                      }
                  }
                else if (c > 0xdfff)
                  {
                    if (c <= ___MAX_CHR)
                      {
                        state =
                          ___DECODE_STATE_MASK(state)+___DECODE_STATE_NONE;
                        *clo++ = c;
                        if (clo < chi)
                          goto decode_next_UTF_16BE;
                      }
                    else
                      {
                        if (blo-bytes_per_UTF_16 == byte_buf)
                          result = ___ILLEGAL_CHAR;
                        else
                          blo = blo-bytes_per_UTF_16;
                      }
                  }
                else if (c > 0xdbff)
                  {
                    if (blo-bytes_per_UTF_16 == byte_buf)
                      result = ___ILLEGAL_CHAR;
                    else
                      blo = blo-bytes_per_UTF_16;
                  }
                else
                  {
                    blo += bytes_per_UTF_16;
                    if (blo <= bhi)
                      {
                        ___UCS_4 x = get_UTF_16BE(-1);
                        if (x > 0xdbff &&
                            x <= 0xdfff &&
                            (c = (c << 10) + x -
                                 ((0xd800 << 10) + 0xdc00 - 0x10000))
                            <= ___MAX_CHR)
                          {
                            state =
                              ___DECODE_STATE_MASK(state)+___DECODE_STATE_NONE;
                            *clo++ = c;
                            if (clo < chi)
                              goto decode_next_UTF_16BE;
                          }
                        else
                          {
                            if (blo-2*bytes_per_UTF_16 == byte_buf)
                              result = ___ILLEGAL_CHAR;
                            else
                              blo = blo-2*bytes_per_UTF_16;
                          }
                      }
                    else
                      {
                        if (blo-2*bytes_per_UTF_16 == byte_buf)
                          result = ___ILLEGAL_CHAR;
                        else
                          blo = blo-2*bytes_per_UTF_16;
                      }
                  }
              }
            else
              blo -= bytes_per_UTF_16;
            break;
          }

        case ___CHAR_ENCODING_UTF_16LE:
          {
            decode_next_UTF_16LE:
            blo += bytes_per_UTF_16;
            if (blo <= bhi)
              {
                c = get_UTF_16LE(-1);
                if (c <= 0xd7ff)
                  {
                    if (c <= ___MAX_CHR)
                      {
                        DECODE_EOL(decode_next_UTF_16LE);
                      }
                    else
                      {
                        if (blo-bytes_per_UTF_16 == byte_buf)
                          result = ___ILLEGAL_CHAR;
                        else
                          blo = blo-bytes_per_UTF_16;
                      }
                  }
                else if (c > 0xdfff)
                  {
                    if (c <= ___MAX_CHR)
                      {
                        state =
                          ___DECODE_STATE_MASK(state)+___DECODE_STATE_NONE;
                        *clo++ = c;
                        if (clo < chi)
                          goto decode_next_UTF_16LE;
                      }
                    else
                      {
                        if (blo-bytes_per_UTF_16 == byte_buf)
                          result = ___ILLEGAL_CHAR;
                        else
                          blo = blo-bytes_per_UTF_16;
                      }
                  }
                else if (c > 0xdbff)
                  {
                    if (blo-bytes_per_UTF_16 == byte_buf)
                      result = ___ILLEGAL_CHAR;
                    else
                      blo = blo-bytes_per_UTF_16;
                  }
                else
                  {
                    blo += bytes_per_UTF_16;
                    if (blo <= bhi)
                      {
                        ___UCS_4 x = get_UTF_16LE(-1);
                        if (x > 0xdbff &&
                            x <= 0xdfff &&
                            (c = (c << 10) + x -
                                 ((0xd800 << 10) + 0xdc00 - 0x10000))
                            <= ___MAX_CHR)
                          {
                            state =
                              ___DECODE_STATE_MASK(state)+___DECODE_STATE_NONE;
                            *clo++ = c;
                            if (clo < chi)
                              goto decode_next_UTF_16LE;
                          }
                        else
                          {
                            if (blo-2*bytes_per_UTF_16 == byte_buf)
                              result = ___ILLEGAL_CHAR;
                            else
                              blo = blo-2*bytes_per_UTF_16;
                          }
                      }
                    else
                      {
                        if (blo-2*bytes_per_UTF_16 == byte_buf)
                          result = ___ILLEGAL_CHAR;
                        else
                          blo = blo-2*bytes_per_UTF_16;
                      }
                  }
              }
            else
              blo -= bytes_per_UTF_16;
            break;
          }

        case ___CHAR_ENCODING_UTF_FALLBACK_ASCII:
        case ___CHAR_ENCODING_UTF_FALLBACK_ISO_8859_1:
        case ___CHAR_ENCODING_UTF_FALLBACK_UTF_8:
        case ___CHAR_ENCODING_UTF_FALLBACK_UTF_16:
        case ___CHAR_ENCODING_UTF_FALLBACK_UTF_16BE:
        case ___CHAR_ENCODING_UTF_FALLBACK_UTF_16LE:
          {
            if (blo < bhi)
              {
                ___U8 b0 = blo[0];
                if (b0 >= 0xfe)
                  {
                    /* start of UTF-16BE or UTF-16LE BOM */
                    if (blo+1 < bhi)
                      {
                        if (blo[1] == (b0 ^ 1))
                          {
                            /* complete BOM */
                            blo += 2; /* skip BOM */
                            if (b0 == 0xfe)
                              {
                                state += ___CHAR_ENCODING_UTF_16BE -
                                         ___CHAR_ENCODING(state);
                                goto decode_next_UTF_16BE;
                              }
                            else
                              {
                                state += ___CHAR_ENCODING_UTF_16LE -
                                         ___CHAR_ENCODING(state);
                                goto decode_next_UTF_16LE;
                              }
                          }
                        else
                          {
                            /* not a UTF-16BE BOM, so use fallback encoding */
                            state += ___CHAR_ENCODING_ASCII -
                                     ___CHAR_ENCODING_UTF_FALLBACK_ASCII;
                            goto dispatch_on_char_encoding;
                          }
                      }
                  }
                else
                  {
                    /* check start of UTF-8 BOM */
                    if ((b0 != 0xef) ||
                        (blo+1 < bhi && blo[1] != 0xbb) ||
                        (blo+2 < bhi && blo[2] != 0xbf))
                      {
                        /* not a UTF-8 BOM, so use fallback encoding */
                        state += ___CHAR_ENCODING_ASCII -
                                 ___CHAR_ENCODING_UTF_FALLBACK_ASCII;
                        goto dispatch_on_char_encoding;
                      }
                    else if (blo+2 < bhi)
                      {
                        /* complete UTF-8 BOM */
                        blo += 3; /* skip BOM */
                        state += ___CHAR_ENCODING_UTF_8 -
                                 ___CHAR_ENCODING(state);
                        goto decode_next_UTF_8;
                      }
                  }
              }
            result = ___INCOMPLETE_CHAR;
            break;
          }

        case ___CHAR_ENCODING_UCS_2:
          {
            blo += bytes_per_UCS_2;
            if (blo <= bhi)
              {
                ___UCS_4 cle;
                c = get_UCS_2BE(-1);
                if (c == ___UNICODE_BOM)
                  {
                    state += ___CHAR_ENCODING_UCS_2BE-___CHAR_ENCODING_UCS_2;
                    goto decode_next_UCS_2BE;
                  }
                cle = ((c&0xff) << 8) +
                      ((c>>8)&0xff);
                if (cle == ___UNICODE_BOM)
                  {
                    state += ___CHAR_ENCODING_UCS_2LE-___CHAR_ENCODING_UCS_2;
                    goto decode_next_UCS_2LE;
                  }
                blo -= bytes_per_UCS_2;
#ifdef ___DEFAULT_CHAR_ENCODING_TO_BIG_ENDIAN
                state += ___CHAR_ENCODING_UCS_2BE-___CHAR_ENCODING_UCS_2;
                goto decode_next_UCS_2BE;
#else
                state += ___CHAR_ENCODING_UCS_2LE-___CHAR_ENCODING_UCS_2;
                goto decode_next_UCS_2LE;
#endif
              }
            else
              {
                blo -= bytes_per_UCS_2;
                if (bytes_per_UCS_2 > 1 &&
                    blo == byte_buf)
                  result = ___INCOMPLETE_CHAR;
              }
            break;
          }

        case ___CHAR_ENCODING_UCS_2BE:
          DECODE_CHARS_LOOP(decode_next_UCS_2BE,
                            bytes_per_UCS_2,
                            0xffff,
                            get_UCS_2BE);

        case ___CHAR_ENCODING_UCS_2LE:
          DECODE_CHARS_LOOP(decode_next_UCS_2LE,
                            bytes_per_UCS_2,
                            0xffff,
                            get_UCS_2LE);

        case ___CHAR_ENCODING_UCS_4:
          {
            blo += bytes_per_UCS_4;
            if (blo <= bhi)
              {
                ___UCS_4 cle;
                c = get_UCS_4BE(-1);
                if (c == ___UNICODE_BOM)
                  {
                    state += ___CHAR_ENCODING_UCS_4BE-___CHAR_ENCODING_UCS_4;
                    goto decode_next_UCS_4BE;
                  }
                cle = ((((((c&0xff) << 8) +
                          ((c>>8)&0xff)) << 8) +
                        ((c>>16)&0xff)) << 8) +
                      ((c>>24)&0xff);
                if (cle == ___UNICODE_BOM)
                  {
                    state += ___CHAR_ENCODING_UCS_4LE-___CHAR_ENCODING_UCS_4;
                    goto decode_next_UCS_4LE;
                  }
                blo -= bytes_per_UCS_4;
#ifdef ___DEFAULT_CHAR_ENCODING_TO_BIG_ENDIAN
                state += ___CHAR_ENCODING_UCS_4BE-___CHAR_ENCODING_UCS_4;
                goto decode_next_UCS_4BE;
#else
                state += ___CHAR_ENCODING_UCS_4LE-___CHAR_ENCODING_UCS_4;
                goto decode_next_UCS_4LE;
#endif
              }
            else
              {
                blo -= bytes_per_UCS_4;
                if (bytes_per_UCS_4 > 1 &&
                    blo == byte_buf)
                  result = ___INCOMPLETE_CHAR;
              }
            break;
          }

        case ___CHAR_ENCODING_UCS_4BE:
          DECODE_CHARS_LOOP(decode_next_UCS_4BE,
                            bytes_per_UCS_4,
                            0xffffffff,
                            get_UCS_4BE);

        case ___CHAR_ENCODING_UCS_4LE:
          DECODE_CHARS_LOOP(decode_next_UCS_4LE,
                            bytes_per_UCS_4,
                            0xffffffff,
                            get_UCS_4LE);
        }
    }

  /*
   * When the byte buffer is empty or there is at least one byte that
   * was converted into some characters (but possibly 0 in the case of
   * a BOM), result == ___CONVERSION_DONE.  The byte_buf_avail and
   * char_buf_avail are adjusted to indicate how many bytes were
   * processed and how many characters were added to the character
   * buffer.  The conversion ends when the character buffer is filled
   * or the byte buffer is emptied or at the first byte sequence that
   * cannot form a complete character or that forms an illegal
   * character.  Errors are only reported when they are at the head of
   * the byte buffer (i.e. not even one valid character or BOM can be
   * formed from the byte buffer).  When the bytes in the byte buffer
   * don't form a complete character, result == ___INCOMPLETE_CHAR and
   * byte_buf_avail will be updated to *not* skip these bytes.  When
   * the bytes in the byte buffer form an illegal character, result ==
   * ___ILLEGAL_CHAR and byte_buf_avail will be updated to skip these
   * bytes.
   */

  *char_buf_avail = chi - clo;
  *byte_buf_avail = bhi - blo;
  *decoding_state = state;

  return result;
}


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


