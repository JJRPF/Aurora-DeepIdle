Title: sio: an M1 or M2 takes the M1/M2 tables wherever iBoot remaps its firmware

**What:** 9fd0d63e chose the SIO boot table layout from where iBoot remapped the firmware: low (0x200000) means M1/M2 and the earlier layout, 1 TiB means the M4 generation and the T6041 layout. An M2 under a newer iBoot remaps high too. The J414s (T6020) on system firmware 27.2 with a 13.5 OS has its SIO segments at 0x10000000000, so it gets the T6041 tables. But its firmware is still the M2 one, which reports protocol 9 and takes the earlier layout. Given 36-byte shim records and nine device types, it crashes at its first DMA channel configuration, the HDMI audio channel:

```
apple-sio 39bc00000.sio: RTKit: co-processor has crashed
  ESR = 0x96000044, FAR = 0xffffffff00029014
```

(the last message before it is CONFIGURE for channel 0x66, HDMI dp-audio; FAR = x08 0xffffffff00004000 + x10 0x25014, an address computed from the misread shim table). HDMI audio never plays, and on today's kernels the crashed SIO also blocks system sleep until reboot (aurora-silicon/linux#<LINUX>).

This keeps the table address from the remap (past the segments when high) but takes the layout from the chip: an M1 or M2 gets the earlier tables plus the T6030 list for protocol 10, as on a low window (e6d3b082, 4c2883f6). The high-window layout stays for the chips it was measured on.

Why a chip check: the layout follows the SIO firmware, which follows the chip. The loader can't see the firmware's protocol (only the OS does, when the firmware starts), and the M2's ADT is the same under 13.5 and 27.2 (as e6d3b082 notes), so nothing in the ADT tells the two firmware families apart. T6030 is already chosen by chip for the same reason.

**Tested:** J414s (T6020, OS firmware 13.5, system firmware 27.2), this change on the loader it was built from (`193dcca3` + this commit, nothing else changed; the image's other parts reproduce the running boot.bin byte for byte): <RESULTS>. Before: the DT carried the T6041 layout (shims 0xd8 = 6x36, types 0x48 = 9x8, no -v10 list) and the SIO crashed at the first HDMI stream, every time.

**Risk:** two-way door · M1 and M2 Macs whose iBoot remaps the SIO high (today: M2 on system firmware 27.x). Low-window M1/M2, T6030 and the high-window M4/M5 chips get the same tables as before.
