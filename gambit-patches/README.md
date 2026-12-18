# Our fixes for Gambit

This branch carries changes for Gerbil. The table tracks fixes submitted to
Gambit and the changes we maintain in this fork.

| Commit | Change | Upstream |
|---|---|---|
| [`7f5bf517`](https://git.cons.io/mighty-gerbils/gambit/commit/7f5bf517372ab440d97ecd1b240d2e7476bf6f66) | [js] Make flexpt return 1 in the same special cases as pow in C | [#1075](https://github.com/gambit/gambit/pull/1075) (merged) |
| [`81f44415`](https://git.cons.io/mighty-gerbils/gambit/commit/81f444158984a69c5073312e75fcb71926ebab6d) | [js] Don't overflow the JavaScript stack when a deep recursion returns | [#1078](https://github.com/gambit/gambit/pull/1078) |
| [`7f77eaff`](https://git.cons.io/mighty-gerbils/gambit/commit/7f77eaff8e153f7921a1facacce244570d64af27) | [js] Fix the decoding of 4-byte UTF-8 and of u8vector ports | [#1077](https://github.com/gambit/gambit/pull/1077) |
| [`cf89de21`](https://git.cons.io/mighty-gerbils/gambit/commit/cf89de21f85d7e44dbb8ffd37b95fd26fa51acc0) | Count the largest flonum as finite on the universal targets | no PR yet |
| [`564d9dac`](https://git.cons.io/mighty-gerbils/gambit/commit/564d9dac454b991cfddc33110d00705985383390) | Accept any number of arguments in inlined fxmax, fxmin, flmax and flmin | no PR yet |
| [`2d97d2d0`](https://git.cons.io/mighty-gerbils/gambit/commit/2d97d2d04ca12dba2ea7c657efd0f3a03978f391) | Use typed arrays for the constants that are homogeneous vectors | no PR yet |
| [`900cd00f`](https://git.cons.io/mighty-gerbils/gambit/commit/900cd00f27ca63824f91fbfd35f53c0ca325f44c) | [js] Intern the symbol and the keyword named `__proto__` | no PR yet |
| [`1d3c35ab`](https://git.cons.io/mighty-gerbils/gambit/commit/1d3c35abbec3883f1f1ae76f135c46594e1ce9dc) | Define ##fast-call on the universal targets | [#1076](https://github.com/gambit/gambit/pull/1076) (closed) |
| [`8b7a9328`](https://git.cons.io/mighty-gerbils/gambit/commit/8b7a9328445c3a77cde966632311a94fdf4205ac) | Check the type of the index in safe vector accesses on the universal targets | no PR yet |
| [`8b345268`](https://git.cons.io/mighty-gerbils/gambit/commit/8b345268a02144de66c8da3a377d940ae3250ebe) | Return the old value from vector-inc! on the universal targets | no PR yet |
| [`6d005d73`](https://git.cons.io/mighty-gerbils/gambit/commit/6d005d734e728824a3805e52588e4de3699b22c1) | [js, python] Put a number in parentheses before a member access | no PR yet |
| [`6a546a7a`](https://git.cons.io/mighty-gerbils/gambit/commit/6a546a7a3e99a76058daf309baa935748010a49f) | Define the portable procedures of _kernel.scm on all targets | no PR yet |
| [`2f42548c`](https://git.cons.io/mighty-gerbils/gambit/commit/2f42548c9027e199e850f1ae1266dd47e5159740) | [js] Support file times, and closing an event queue | no PR yet |
| [`4cbedb31`](https://git.cons.io/mighty-gerbils/gambit/commit/4cbedb313e68512a9ea97ab1f16a7983a5968d19) | [js] Preempt threads in compiled code, and do not sleep in interpreted code | no PR yet |
| [`9e2b8927`](https://git.cons.io/mighty-gerbils/gambit/commit/9e2b8927dac25efe443b507257a4283f7b4e8962) | [js] Move the elements of vectors without a Scheme loop | no PR yet |
| [`04c2822d`](https://git.cons.io/mighty-gerbils/gambit/commit/04c2822de8387cfc533d4d9702c3d0870bdeea51) | Convert whole flonums to exact integers faster | [#1079](https://github.com/gambit/gambit/pull/1079) (merged) |
| [`28a205d8`](https://git.cons.io/mighty-gerbils/gambit/commit/28a205d84e20d7b6a9ba6deabc34cbb8b4233574) | Use named constants in the fast path of ##flonum->exact | [#1081](https://github.com/gambit/gambit/pull/1081) |
| [`ac2515e2`](https://git.cons.io/mighty-gerbils/gambit/commit/ac2515e26de55dc6966030c1296a26354105add4) | Implement ##structure-instance-of? in the universal backend | [#1080](https://github.com/gambit/gambit/pull/1080) |
| [`f35949fa`](https://git.cons.io/mighty-gerbils/gambit/commit/f35949faaa8c723f8d5184f47804af54e1e41fcf) | Use GCC `preserve_none` for Scheme hosts on x86-64 and AArch64 Linux | Gerbil fork only |
| [`08453444`](https://git.cons.io/mighty-gerbils/gambit/commit/08453444d3a62504a4c94e6c3e52043be1f6ed17) | Add the `#!missing-argument` special object | Gerbil fork only |
| [`56d7799a`](https://git.cons.io/mighty-gerbils/gambit/commit/56d7799a075dded66a3a16db7d69a55241a0b931) | [js] Read more JavaScript in SIX: objects, arrow functions, `??`, `?.`, spread, regular expressions and template literals; with [`20c242fb`](https://git.cons.io/mighty-gerbils/gambit/commit/20c242fb), `a?.5:b` is `a ? .5 : b` | [#1082](https://github.com/gambit/gambit/pull/1082) |
| [`f594c5aa`](https://git.cons.io/mighty-gerbils/gambit/commit/f594c5aa568a6631b83c6af5cdfda84076cf6a57) | [js] SIX: a lone `\` escapes to Scheme and a backquote opens a template literal; `##six-escape-to-scheme` set to `` #\` `` gives the old syntax | [#1082](https://github.com/gambit/gambit/pull/1082), as asked in its review |

When you add a fix, commit it with its tests, and then add it to this table. When Gambit merges one,
write that here too: the next merge of upstream may conflict with our version, and then upstream's
is the one to keep.

## Testing the Scheme host calling convention

With `--enable-trust-c-tco`, configure probes GCC 16 and later for
`preserve_none` on 64-bit x86 and Arm Linux. Check the result with
`grep '^CONF_PRESERVE_NONE=' config.log`. A value of `1` selects the new
convention. For a control build, set `gambit_cv_host_preserve_none=no`
in the environment before configuring.

Use separate clean builds for the comparison. The runtime, executables
and dynamically loaded modules must agree on the calling convention.
After building, run `./gambit-patches/test-host-abi.sh` from the Gambit
source root to exercise calls between single and multiple hosts.
