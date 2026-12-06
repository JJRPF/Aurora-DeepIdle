Title: sio: give a high-window SIO the earlier tables too, the OS picks by protocol

**What:** (commit message 18c612fd) A high-window SIO also gets `apple,sio-firmware-params-v9`, the earlier layout (0x0b, five 32-byte shims, eight device types; other tables shared). The OS sends it to a protocol-9 firmware: the J414s on 27.2 system firmware with the 13.5 OS, whose SIO is remapped at 1 TiB but runs the M2 firmware. First lists unchanged everywhere; a high-window SIO gains one 16 KiB mapping (5 of 6).

**Tested:** J414s at <HEAD> + aurora-silicon/linux#<V9K>: <RESULTS: HDMI audio plays, no SIO crash, -v9 chosen>. Host: test_sio_v9_list (list, mapping count, undo at each allocation), v10 and reservation tests unchanged, full tests/python 1802 passed (2 test_loadobjs failures also on main). Stage 1 unchanged (_file_vital_end 0xfce68).

**Risk:** two-way door · high-window SIOs (M4 and later; M2 on 27.x): one extra DT property and mapping, nothing sent differently to protocol-10 firmware. Needs a run on a high-window protocol-10 Mac (M4) for the extra mapping.
