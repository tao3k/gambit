# Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

herefromlib = srfi/226
libfromhere = ../..
SUBDIRS =
HEADERS_SCM = 226\#.scm _internal\#.scm
MODULES_SCM = 226.scm 226.sld state.scm unwind.scm prompt.scm cont.scm \
  marks.scm test/test.scm test/core.scm test/smp-linearizability.scm \
  test/unwind-and-marks.scm test/composable-replay.scm \
  test/lca-and-prefix.scm test/winding-and-barriers.scm \
  test/shadow-stack-gc.scm test/shadow-mark-stack-gc.scm
MAIN_MODULES = 226
OTHER_RCFILES = makefile

include $(libfromhere)/module-common.mk
