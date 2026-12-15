;;;----------------------------------------------------------------------------

;;; Implementation of TCP client device ports.

(macro-case-target

 ((C)

(##include "tcp-client-ports/open-tcp-client.scm")
(##include "tcp-client-ports/socket-info-and-net-codes.scm")
(##include "tcp-client-ports/address-infos.scm")

))

