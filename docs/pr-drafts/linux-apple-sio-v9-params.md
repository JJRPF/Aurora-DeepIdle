Title: dmaengine: apple-sio: send a protocol-9 firmware the loader's -v9 tables

**What:** (commit message 84a311a16550) For protocol 9: a valid -v9 list (sizes, mapped window) is sent; an invalid one warns; without it, a first list in the protocol-10 layout is refused (no DMA instead of a crash); any other first list as before. Other protocols unchanged.

**Tested:** J414s at <HEAD> with aura#<AURA>: <RESULTS>; and with the current loader (no -v9): SIO DMA refused, no crash. Host: --only sio 81/81 incl. sio-params-tests (6 scenarios, 4 mutations killed); W=1 clean.

**Risk:** two-way door · protocol-9 SIO firmware only (M1/M2 on 13.x); low-window M1/M2 send the same list as today (earlier layout passes neither the -v9 lookup nor the protocol-10 refusal).
