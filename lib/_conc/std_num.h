/* File: "_conc/std_num.h" */

/* Decimal formatting, fixnum shift, and bounded tagged list-length helpers. */

#ifndef ___CONC_STD_NUM_H
#define ___CONC_STD_NUM_H

#include "prologue.h"

static inline uint64_t ___conc_i64_abs_u64(int64_t x)
{
  return (x < 0)
    ? ((uint64_t)(-(x + 1)) + UINT64_C(1))
    : (uint64_t)x;
}

/* Exact decimal digit count in [1..20] for any uint64_t in O(1) without loops.
 * Small values (< 10000) resolve via register compares with zero table load. */
___CONC_ALWAYS_INLINE unsigned int ___conc_u64_digits10(uint64_t u)
{
  static const uint64_t pow10[20] = {
    UINT64_C(0),
    UINT64_C(10),
    UINT64_C(100),
    UINT64_C(1000),
    UINT64_C(10000),
    UINT64_C(100000),
    UINT64_C(1000000),
    UINT64_C(10000000),
    UINT64_C(100000000),
    UINT64_C(1000000000),
    UINT64_C(10000000000),
    UINT64_C(100000000000),
    UINT64_C(1000000000000),
    UINT64_C(10000000000000),
    UINT64_C(100000000000000),
    UINT64_C(1000000000000000),
    UINT64_C(10000000000000000),
    UINT64_C(100000000000000000),
    UINT64_C(1000000000000000000),
    UINT64_C(10000000000000000000)
  };
  if (___CONC_LIKELY(u < UINT64_C(10000)))
    {
      if (u < UINT64_C(100))
        return (u < UINT64_C(10)) ? 1u : 2u;
      return (u < UINT64_C(1000)) ? 3u : 4u;
    }
  {
    unsigned int bit = 63u - ___conc_clz_u64(u | UINT64_C(1));
    unsigned int t = ((bit + 1u) * 1233u) >> 12u;
    return t + (unsigned int)(u >= pow10[t]);
  }
}

static inline const uint8_t *___conc_dec_pairs_table(void)
{
  static const uint8_t pairs[200] = {
    '0','0','0','1','0','2','0','3','0','4','0','5','0','6','0','7','0','8','0','9',
    '1','0','1','1','1','2','1','3','1','4','1','5','1','6','1','7','1','8','1','9',
    '2','0','2','1','2','2','2','3','2','4','2','5','2','6','2','7','2','8','2','9',
    '3','0','3','1','3','2','3','3','3','4','3','5','3','6','3','7','3','8','3','9',
    '4','0','4','1','4','2','4','3','4','4','4','5','4','6','4','7','4','8','4','9',
    '5','0','5','1','5','2','5','3','5','4','5','5','5','6','5','7','5','8','5','9',
    '6','0','6','1','6','2','6','3','6','4','6','5','6','6','6','7','6','8','6','9',
    '7','0','7','1','7','2','7','3','7','4','7','5','7','6','7','7','7','8','7','9',
    '8','0','8','1','8','2','8','3','8','4','8','5','8','6','8','7','8','8','8','9',
    '9','0','9','1','9','2','9','3','9','4','9','5','9','6','9','7','9','8','9','9'
  };
  return pairs;
}

/* Pre-widened UTF-32 two-digit table enabling paired 32-bit (64-bit) loads and
 * stores directly into Gambit UTF-32 string bodies without byte widening. */
static inline const uint32_t (*___conc_dec_pairs_u32_table(void))[2]
{
  static const uint32_t pairs_u32[100][2] = {
    {'0','0'},{'0','1'},{'0','2'},{'0','3'},{'0','4'},{'0','5'},{'0','6'},{'0','7'},{'0','8'},{'0','9'},
    {'1','0'},{'1','1'},{'1','2'},{'1','3'},{'1','4'},{'1','5'},{'1','6'},{'1','7'},{'1','8'},{'1','9'},
    {'2','0'},{'2','1'},{'2','2'},{'2','3'},{'2','4'},{'2','5'},{'2','6'},{'2','7'},{'2','8'},{'2','9'},
    {'3','0'},{'3','1'},{'3','2'},{'3','3'},{'3','4'},{'3','5'},{'3','6'},{'3','7'},{'3','8'},{'3','9'},
    {'4','0'},{'4','1'},{'4','2'},{'4','3'},{'4','4'},{'4','5'},{'4','6'},{'4','7'},{'4','8'},{'4','9'},
    {'5','0'},{'5','1'},{'5','2'},{'5','3'},{'5','4'},{'5','5'},{'5','6'},{'5','7'},{'5','8'},{'5','9'},
    {'6','0'},{'6','1'},{'6','2'},{'6','3'},{'6','4'},{'6','5'},{'6','6'},{'6','7'},{'6','8'},{'6','9'},
    {'7','0'},{'7','1'},{'7','2'},{'7','3'},{'7','4'},{'7','5'},{'7','6'},{'7','7'},{'7','8'},{'7','9'},
    {'8','0'},{'8','1'},{'8','2'},{'8','3'},{'8','4'},{'8','5'},{'8','6'},{'8','7'},{'8','8'},{'8','9'},
    {'9','0'},{'9','1'},{'9','2'},{'9','3'},{'9','4'},{'9','5'},{'9','6'},{'9','7'},{'9','8'},{'9','9'}
  };
  return pairs_u32;
}

/* Exact division-free reciprocal u / 100 for all u < 10000 (exact up to 43698):
 * eliminates 64-bit udiv latency on 3- and 4-digit decimal fixnum formatting. */
___CONC_ALWAYS_INLINE uint32_t ___conc_u32_div100_fast(uint32_t u)
{
  return (u * 5243u) >> 19u;
}

/* Exact division-free reciprocal u / 10000 for all u < 100000000 (exact up to
 * 301236061): splits 5..8-digit decimal values into two <10000 chunks without
 * entering the 64-bit general division loop. */
___CONC_ALWAYS_INLINE uint32_t ___conc_u32_div10000_fast(uint32_t u)
{
  return (uint32_t)(((uint64_t)u * UINT64_C(3518437209)) >> 45u);
}

/* Direct backwards base-10 formatting into destination string bodies (zero
 * intermediate stack buffer and zero secondary copy loop). Precondition:
 * len == ___conc_u64_digits10(u) + (sign_ch != 0u ? 1u : 0u). Returns 0u. */
___CONC_ALWAYS_INLINE unsigned int ___conc_format_u64_dec_u32(
    uint32_t *dst, unsigned int len, uint64_t u, uint32_t sign_ch)
{
  const uint32_t (*pairs)[2] = ___conc_dec_pairs_u32_table();
  unsigned int pos = len;
  if (___CONC_LIKELY(u < UINT64_C(10000)))
    {
      uint32_t v = (uint32_t)u;
      if (v >= 100u)
        {
          uint32_t q = ___conc_u32_div100_fast(v);
          uint32_t r = v - q * 100u;
          pos -= 2u;
          dst[pos] = pairs[r][0];
          dst[pos + 1u] = pairs[r][1];
          v = q;
        }
      if (v >= 10u)
        {
          pos -= 2u;
          dst[pos] = pairs[v][0];
          dst[pos + 1u] = pairs[v][1];
        }
      else
        dst[--pos] = (uint32_t)('0' + v);
      if (sign_ch != 0u)
        dst[--pos] = sign_ch;
      return pos;
    }
  if (___CONC_LIKELY(u < UINT64_C(100000000)))
    {
      uint32_t v = (uint32_t)u;
      uint32_t hi = ___conc_u32_div10000_fast(v);
      uint32_t lo = v - hi * 10000u;
      uint32_t lo_q = ___conc_u32_div100_fast(lo);
      uint32_t lo_r = lo - lo_q * 100u;
      pos -= 2u;
      dst[pos] = pairs[lo_r][0];
      dst[pos + 1u] = pairs[lo_r][1];
      pos -= 2u;
      dst[pos] = pairs[lo_q][0];
      dst[pos + 1u] = pairs[lo_q][1];
      if (hi >= 100u)
        {
          uint32_t q = ___conc_u32_div100_fast(hi);
          uint32_t r = hi - q * 100u;
          pos -= 2u;
          dst[pos] = pairs[r][0];
          dst[pos + 1u] = pairs[r][1];
          hi = q;
        }
      if (hi >= 10u)
        {
          pos -= 2u;
          dst[pos] = pairs[hi][0];
          dst[pos + 1u] = pairs[hi][1];
        }
      else
        dst[--pos] = (uint32_t)('0' + hi);
      if (sign_ch != 0u)
        dst[--pos] = sign_ch;
      return pos;
    }
  while (u >= UINT64_C(100))
    {
      uint64_t q = u / UINT64_C(100);
      unsigned int r = (unsigned int)(u - q * UINT64_C(100));
      u = q;
      pos -= 2u;
      dst[pos] = pairs[r][0];
      dst[pos + 1u] = pairs[r][1];
    }
  if (u >= UINT64_C(10))
    {
      unsigned int r = (unsigned int)u;
      pos -= 2u;
      dst[pos] = pairs[r][0];
      dst[pos + 1u] = pairs[r][1];
    }
  else
    dst[--pos] = (uint32_t)('0' + (unsigned int)u);
  if (sign_ch != 0u)
    dst[--pos] = sign_ch;
  return pos;
}

___CONC_ALWAYS_INLINE unsigned int ___conc_format_u64_dec_u16(
    uint16_t *dst, unsigned int len, uint64_t u, uint16_t sign_ch)
{
  const uint8_t *pairs = ___conc_dec_pairs_table();
  unsigned int pos = len;
  if (___CONC_LIKELY(u < UINT64_C(10000)))
    {
      uint32_t v = (uint32_t)u;
      if (v >= 100u)
        {
          uint32_t q = ___conc_u32_div100_fast(v);
          uint32_t r = v - q * 100u;
          pos -= 2u;
          dst[pos] = (uint16_t)pairs[r * 2u];
          dst[pos + 1u] = (uint16_t)pairs[r * 2u + 1u];
          v = q;
        }
      if (v >= 10u)
        {
          pos -= 2u;
          dst[pos] = (uint16_t)pairs[v * 2u];
          dst[pos + 1u] = (uint16_t)pairs[v * 2u + 1u];
        }
      else
        dst[--pos] = (uint16_t)('0' + v);
      if (sign_ch != 0u)
        dst[--pos] = sign_ch;
      return pos;
    }
  while (u >= UINT64_C(100))
    {
      uint64_t q = u / UINT64_C(100);
      unsigned int r = (unsigned int)(u - q * UINT64_C(100));
      u = q;
      pos -= 2u;
      dst[pos] = (uint16_t)pairs[r * 2u];
      dst[pos + 1u] = (uint16_t)pairs[r * 2u + 1u];
    }
  if (u >= UINT64_C(10))
    {
      unsigned int r = (unsigned int)u;
      pos -= 2u;
      dst[pos] = (uint16_t)pairs[r * 2u];
      dst[pos + 1u] = (uint16_t)pairs[r * 2u + 1u];
    }
  else
    dst[--pos] = (uint16_t)('0' + (unsigned int)u);
  if (sign_ch != 0u)
    dst[--pos] = sign_ch;
  return pos;
}

___CONC_ALWAYS_INLINE unsigned int ___conc_format_u64_dec_u8(
    uint8_t *dst, unsigned int len, uint64_t u, uint8_t sign_ch)
{
  const uint8_t *pairs = ___conc_dec_pairs_table();
  unsigned int pos = len;
  if (___CONC_LIKELY(u < UINT64_C(10000)))
    {
      uint32_t v = (uint32_t)u;
      if (v >= 100u)
        {
          uint32_t q = ___conc_u32_div100_fast(v);
          uint32_t r = v - q * 100u;
          pos -= 2u;
          dst[pos] = pairs[r * 2u];
          dst[pos + 1u] = pairs[r * 2u + 1u];
          v = q;
        }
      if (v >= 10u)
        {
          pos -= 2u;
          dst[pos] = pairs[v * 2u];
          dst[pos + 1u] = pairs[v * 2u + 1u];
        }
      else
        dst[--pos] = (uint8_t)('0' + v);
      if (sign_ch != 0u)
        dst[--pos] = sign_ch;
      return pos;
    }
  while (u >= UINT64_C(100))
    {
      uint64_t q = u / UINT64_C(100);
      unsigned int r = (unsigned int)(u - q * UINT64_C(100));
      u = q;
      pos -= 2u;
      dst[pos] = pairs[r * 2u];
      dst[pos + 1u] = pairs[r * 2u + 1u];
    }
  if (u >= UINT64_C(10))
    {
      unsigned int r = (unsigned int)u;
      pos -= 2u;
      dst[pos] = pairs[r * 2u];
      dst[pos + 1u] = pairs[r * 2u + 1u];
    }
  else
    dst[--pos] = (uint8_t)('0' + (unsigned int)u);
  if (sign_ch != 0u)
    dst[--pos] = sign_ch;
  return pos;
}

/* Exact Scheme arithmetic right-shift semantics on signed fixnums for
 * non-negative right-shift amount `shift` and bit width `fx_width`. */
static inline int64_t ___conc_fx_ash_right(
    int64_t x,
    uint32_t shift,
    uint32_t fx_width)
{
  if (shift == 0u)
    return x;
  if (shift < fx_width)
    return x >> shift;
  return (x < 0) ? -1 : 0;
}

/* Bounded fast-path admission for list length: returns 1 iff the inline
 * pointer-chasing scan reached the empty list (`is_null != 0`) within
 * `max_steps`, else 0 to delegate long/improper/promise/cyclic lists to the
 * interruptible checked slow host. */
___CONC_ALWAYS_INLINE int ___conc_list_len_fast_route(
    int is_null,
    int64_t steps,
    int64_t max_steps)
{
  return (is_null != 0 && steps >= 0 && steps <= max_steps) ? 1 : 0;
}

/* Overflow-safe guard for taking a 4-pair unrolled step inside bounded
 * short-list `length` / `##length` (`0 <= steps && steps + 4 <= max_steps`). */
___CONC_ALWAYS_INLINE int ___conc_list_len_quad_step_valid(
    int64_t steps,
    int64_t max_steps)
{
  return (steps >= 0 && max_steps >= 4 && steps <= max_steps - 4) ? 1 : 0;
}

/* Overflow-free tagged-fixnum list-length multi-step loop guard (`n_raw + step_raw <= cap_raw`). */
___CONC_ALWAYS_INLINE int ___conc_list_len_tagged_step_ok(
    uint64_t n_raw,
    uint64_t cap_raw,
    uint64_t step_raw)
{
  return (cap_raw >= step_raw && n_raw <= cap_raw - step_raw) ? 1 : 0;
}

/* Direct tagged-fixnum list-length fast-return guard (`is_null && n_raw <= cap_raw`). */
___CONC_ALWAYS_INLINE int ___conc_list_len_tagged_fast_ok(
    int is_null,
    uint64_t n_raw,
    uint64_t cap_raw)
{
  return (is_null != 0 && n_raw <= cap_raw) ? 1 : 0;
}

/* Direct short-list peel fast-return predicate (`is_null && peeled_len <= cap_len`). */
___CONC_ALWAYS_INLINE int ___conc_list_len_peel_ok(
    int is_null,
    uint64_t peeled_len,
    uint64_t cap_len)
{
  return (is_null != 0 && peeled_len <= cap_len) ? 1 : 0;
}

/* Normalized sub-second bounds predicates for real-time clock conversions. */
___CONC_ALWAYS_INLINE int ___conc_time_usec_valid(int64_t usec)
{
  return (usec >= INT64_C(0) && usec < INT64_C(1000000)) ? 1 : 0;
}

___CONC_ALWAYS_INLINE int ___conc_time_nsec_valid(int64_t nsec)
{
  return (nsec >= INT64_C(0) && nsec < INT64_C(1000000000)) ? 1 : 0;
}

/* Direct multiply-add real-time seconds conversion avoiding hardware `fdiv`:
 * converts `(secs, usec)` or `(secs, nsec)` into IEEE-754 double seconds. */
___CONC_ALWAYS_INLINE double ___conc_time_sec_usec_to_f64(
    int64_t secs,
    int64_t usec)
{
  return (double)secs + (double)usec * 1.0e-6;
}

___CONC_ALWAYS_INLINE double ___conc_time_sec_nsec_to_f64(
    int64_t secs,
    int64_t nsec)
{
  return (double)secs + (double)nsec * 1.0e-9;
}

#endif /* ___CONC_STD_NUM_H */
