;;;----------------------------------------------------------------------------

;; Implementation of UDP ports.

(macro-case-target

 ((C)

(##include "udp-ports/make-udp-port.scm")
(##include "udp-ports/open-udp.scm")
(##include "udp-ports/udp-read-and-info.scm")
(##include "udp-ports/udp-write-and-dest.scm")

))

