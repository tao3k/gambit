# Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

herefromlib = srfi/226
libfromhere = ../..
SUBDIRS =
HEADERS_SCM = 226\#.scm macros\#.scm
MODULES_SCM = 226.scm 226.sld prompt.sld continuation.sld shift-reset.sld inspection.sld continuation-mark.sld parameter.sld fluid.sld call-in-initial-continuation.sld promise.sld exception.sld condition.sld time.sld thread.sld thread-local.sld interrupt.sld \
  conditions.scm state-types.scm state-window.scm \
  state-cells.scm unwind.scm prompts.scm \
  cont-replay.scm cont-capture.scm cont-thunk.scm \
  cont-callin.scm marks.scm \
  control.scm threads.scm \
  test/test.scm
MAIN_MODULES = 226 prompt continuation shift-reset inspection continuation-mark parameter fluid call-in-initial-continuation promise exception condition time thread thread-local interrupt
OTHER_RCFILES = makefile

include $(libfromhere)/module-common.mk
