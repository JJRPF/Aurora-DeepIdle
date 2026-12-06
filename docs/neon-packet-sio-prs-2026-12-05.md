You are an independent, critical code reviewer for two draft pull requests to Aurora Silicon (a Linux-on-Apple-Silicon project). You cannot run tools; everything you need is below. Be concrete and skeptical: find correctness bugs, missed cases, rule violations, overclaims in the PR text, and better designs. Do not rewrite everything; list findings ranked by severity, each with the evidence and a concrete fix.

## Project rules that apply (from the project's pre-PR checklist, hard rules)
- No model gating: no chip/SoC/board/firmware-version gates unless truly unavoidable; decide from what the machine reports (ADT/DT properties, firmware capability fields). If a gate is unavoidable, the commit message says why and uses the narrowest property.
- No hacks: default kernel command line, no sleeps/retries over races, no magic numbers.
- Evidence: a hardware run on affected hardware at the PR head; PR body has Tested: and Risk: lines.
- Chicken and egg: if a property must first come from the boot loader, land that side first; the consumer reads it with today's behaviour as the fallback.
- No AI attribution anywhere.

## Machine and findings (J414s, MacBook Pro 14" M2 Pro, T6020, OS firmware stub 13.5, system firmware 27.2)
- The SIO coprocessor (DMA engine used for HDMI/DP audio) reports "SIO protocol v9".
- The boot loader ("aura", an m1n1 derivative) builds the SIO's boot tables and passes them in the DT as apple,sio-firmware-params (key/value pairs: table IOVA page, size). On this Mac the DT has: 0x1a map ranges size 0x40 (4x16), 0x22 DMA shims size 0xd8 (6x36), 0x1c device types 0x48 (9x8), and NO apple,sio-firmware-params-v10. The SIO firmware segments sit at IOVA 0x10000000000 (1 TiB) => the loader's sio_segments_high() returns 1 => it used copy_rules_t6041 (the M4 "high-window" layout).
- The SIO crashes at the first HDMI stream: last host message is CONFIGURE for channel 0x66 (HDMI dp-audio); crash dump ESR 0x96000044 (data abort, write, translation fault), FAR 0xffffffff00029014 = x08 (0xffffffff00004000) + x10 (0x25014); x06 holds the CONFIGURE message. The loader's own comment says an M2 SIO given the wrong layout "crashes at its first DMA channel configuration".
- Separately, once crashed, the SIO blocks every system sleep (sio_suspend -> apple_rtkit_sleep_stop on a crashed RTKit -> -22) until reboot.
- Other history: Mac mini M2 (T8112) on 27.2 system firmware has a LOW-window SIO whose firmware reports protocol 10 and works with the T6030 layout (commits 9222b403, e6d3b082 below). So the remap address depends on SoC+iBoot, not just generation. Whether a T6020 running the 27.2 OS stub (protocol 10, high window) works with the T6041 layout it gets today is UNKNOWN (not tested by me).

## Relevant aura (loader) code today: src/sio.c
```c
};
#define SPACER "\xff\xff\xff\xff"
struct copy_rule copy_rules[] = {
    {
        .prop = "asio-ascwrap-tunables",
        .fw_param = PARAM_TUNABLES,
    },
    {
        .blobsize = 0x1b80,
        .fw_param = PARAM_UNK_000b,
    },
    {
        .blobsize = 0x1e000,
        .fw_param = PARAM_PANIC_BUFFER,
    },
    {
        // performance endpoint? FIFO?
        .blobsize = 0x4000,
        .fw_param = PARAM_UNK_030d,
    },
    {
        .prop = "map-range",
        .fw_param = PARAM_MAP_RANGE,
        .blobsize = 16,
        .keyed = true,
        .keys = {SPACER, SPACER, SPACER, "MISC", NULL},
    },
    {
        .prop = "dmashim",
        .fw_param = PARAM_DMASHIM_DATA,
        .blobsize = 32,
        .keyed = true,
        .keys = {"SSPI", "SUAR", "SAUD", "ADMA", "AAUD", NULL},
    },
    {
        // it seems 'device_type' must go after 'dmashim'
        .prop = "device-type",
        .fw_param = PARAM_DEVICE_TYPE,
        .blobsize = 8,
        .keyed = true,
        .keys = {"dSPI", "dUAR", "dMCA", "dDPA", "dPDM", "dALE", "dAMC", "dAPD", NULL},
    },
};
/*
 * SIO firmware protocol 10 (T6030) takes six DMA shim records of 36 bytes, the
 * ADT's 32 bytes and an interrupt (none for any of them), and nine device types.
 * The ADT still describes the shims and device types as above.
 */
static struct copy_rule copy_rules_v10[] = {
    {
        .prop = "asio-ascwrap-tunables",
        .fw_param = PARAM_TUNABLES,
    },
    {
        .blobsize = 0x1b80,
        .fw_param = PARAM_UNK_000b,
    },
    {
        .blobsize = 0x1e000,
        .fw_param = PARAM_PANIC_BUFFER,
    },
    {
        .blobsize = 0x4000,
        .fw_param = PARAM_UNK_030d,
    },
    {
        .prop = "map-range",
        .fw_param = PARAM_MAP_RANGE,
        .blobsize = 16,
        .keyed = true,
        .keys = {SPACER, SPACER, SPACER, "MISC", NULL},
    },
    {
        .prop = "dmashim",
        .fw_param = PARAM_DMASHIM_DATA,
        .blobsize = 32,
        .irq = true,
        .keyed = true,
        .keys = {"SSPI", "SUAR", "SAUD", "ADMA", "AAUD", SPACER, NULL},
    },
    {
        .prop = "device-type",
        .fw_param = PARAM_DEVICE_TYPE,
        .blobsize = 8,
        .keyed = true,
        .keys = {"dSPI", "dUAR", "dMCA", "dDPA", "dPDM", "dALE", "dAMC", "dAPD", SPACER, NULL},
    },
};
/*
 * The SIO firmware that iBoot remaps above 4 GiB (T6040/T6041, T8140, T6050: sio_segments_high())
 * also reports protocol 10, but its tables differ from T6030's: only the shim records the ADT
 * describes end in the all-ones selector (the empty slots stay zero), and the response array (key
 * 0x0b) belongs to the OS driver, which publishes it as an entry count along with the segment
 * array. The tables live in the SIO DART's address space, which there begins after the preloaded
 * firmware's segments (sio_iova_base()).
 */
static struct copy_rule copy_rules_t6041[] = {
    {
        .prop = "asio-ascwrap-tunables",
        .fw_param = PARAM_TUNABLES,
    },
    {
        .blobsize = 0x1e000,
        .fw_param = PARAM_PANIC_BUFFER,
    },
    {
        .blobsize = 0x4000,
        .fw_param = PARAM_UNK_030d,
    },
    {
        .prop = "map-range",
        .fw_param = PARAM_MAP_RANGE,
        .blobsize = 16,
        .keyed = true,
        .keys = {SPACER, SPACER, SPACER, "MISC", NULL},
    },
    {
        .prop = "dmashim",
        .fw_param = PARAM_DMASHIM_DATA,
        .blobsize = 32,
        .irq = true,
        .irq_present = true,
        .keyed = true,
        .keys = {"SSPI", "SUAR", "SAUD", "ADMA", "AAUD", SPACER, NULL},
    },
    {
        .prop = "device-type",
        .fw_param = PARAM_DEVICE_TYPE,
        .blobsize = 8,
        .keyed = true,
        .keys = {"dSPI", "dUAR", "dMCA", "dDPA", "dPDM", "dALE", "dAMC", "dAPD", SPACER, NULL},
    },
};
/*
 * iBoot preloads the SIO firmware and describes its segments in the ADT's segment-ranges, with the
 * address each is remapped to in the SIO's DART. That address says which address space the
 * firmware runs in, and so where its tables go and which layout it takes:
 * - on M1 and M2 (T8103, T8112, T600x) the segments sit low (remap 0x200000), and the tables go at
 *   0x30000, below them, in the earlier layout;
 * - from the M4 generation on (T6040/T6041, T8140, T6050; the T8132 and T8152 ADTs too) they sit
 *   at 1 TiB (remap 0x10000000000), where 0x30000 is outside the space, so the tables go on the
 *   first 16K page past the segments, in the T6041 layout.
 * An M1 or M2 under a newer iBoot (the J414s, T6020, on system firmware 27.2 with a 13.5 OS) has
 * its segments at 1 TiB too, so the tables go past them, but its firmware is still the M1/M2 one:
 * it takes the earlier layout, or T6030's for protocol 10 (sio_m1_m2()).
 * Returns 1 for segments above 4 GiB, 0 for low or no segments and -1 for a malformed property,
 * with the end of the highest segment in *end.
 */
static int sio_segments_high(int node, u64 *end)
{
    u32 len;
    const struct adt_segment_ranges *seg = adt_getprop(adt, node, "segment-ranges", &len);
    *end = 0;
    if (!seg || !len) {
        printf("sio: no firmware segments in the ADT\n");
        return 0;
    }
    if (len % sizeof(*seg)) {
        printf("sio: bad segment-ranges\n");
        return -1;
    }
    u64 lowest = UINT64_MAX;
    for (u32 i = 0; i < len / sizeof(*seg); i++) {
        if (!seg[i].remap || !seg[i].size || seg[i].remap > UINT64_MAX - seg[i].size) {
            printf("sio: bad firmware segment %u\n", i);
            return -1;
        }
        lowest = min(lowest, seg[i].remap);
        *end = max(*end, seg[i].remap + seg[i].size);
    }
    return (lowest >> 32) ? 1 : 0;
}
/*
 * Where the tables go in the SIO's address space: 0x30000 when the firmware's segments sit low, or
 * the first 16K page past them when iBoot remapped them into the high window. T6030's firmware
 * takes them at 0x30000 (7e7981d2, measured on that SoC), so it keeps that address.
 */
/*
 * The table layout follows the firmware, which follows the chip: an M1 or M2 runs the M1/M2 SIO
 * firmware wherever iBoot remaps it. Given the T6041 tables, its protocol-9 firmware crashes at
 * its first DMA channel configuration (a write fault in the shim registers).
 */
static bool sio_m1_m2(void)
{
    switch (chip_id) {
        case T8103:
        case T8112:
        case T6000:
        case T6001:
        case T6002:
        case T6020:
        case T6021:
        case T6022:
            return true;
        default:
            return false;
    }
}
static int add_v10_list(struct sio_data *siodata, int node)
{
    int num_fwdata = siodata->num_fwdata;
    u64 last_size = num_fwdata ? siodata->fwdata[num_fwdata - 1].size : 0;

    for (int i = 0; i < (int)ARRAY_SIZE(copy_rules_v10); i++) {
        struct copy_rule *rule = &copy_rules_v10[i];

        if (rule->fw_param == PARAM_DMASHIM_DATA || rule->fw_param == PARAM_DEVICE_TYPE) {
            if (add_rule(siodata, node, rule, siodata->fwparams_v10, &siodata->num_fwparams_v10))
                goto undo;
            continue;
        }
        /* The other tables are the same in both layouts. */
        for (int j = 0; j + 1 < siodata->num_fwparams; j += 2) {
            if (siodata->fwparams[j].key != (u32)rule->fw_param)
                continue;
            if (siodata->num_fwparams_v10 + 1 >= MAX_FWPARAMS)
                goto undo;
            siodata->fwparams_v10[siodata->num_fwparams_v10++] = siodata->fwparams[j];
            siodata->fwparams_v10[siodata->num_fwparams_v10++] = siodata->fwparams[j + 1];
        }
    }
    printf("sio: and the T6030 tables for protocol 10\n");
    return 0;

undo:
    /* The top-of-memory allocator can't give the memory back; it just goes unused. */
    for (int i = num_fwdata; i < MAX_FWDATA; i++)
        siodata->fwdata[i] = (struct sio_mapping){0};
    if (num_fwdata)
        siodata->fwdata[num_fwdata - 1].size = last_size;
    siodata->num_fwdata = num_fwdata;
    siodata->num_fwparams_v10 = 0;
    return -1;
}
struct sio_data *sio_setup_fwdata(const char *adt_path)
{
    struct sio_data *siodata = calloc(1, sizeof(struct sio_data));

    if (!siodata)
        return NULL;

    int node = adt_path_offset(adt, adt_path);
    if (node < 0) {
        printf("%s: missing node %s\n", __func__, adt_path);
        goto err;
    }

    u64 segments_end;
    int high = sio_segments_high(node, &segments_end);
    if (high < 0 || sio_iova_base(high, segments_end, &siodata->iova_base))
        goto err;

    struct copy_rule *rules = copy_rules;
    int nrules = ARRAY_SIZE(copy_rules);
    const char *layout = "earlier";

    /*
     * T6030 reports the same protocol 10 as the high-window firmware but takes its own layout
     * (7e7981d2), and nothing in the ADT tells the two apart.
     */
    if (chip_id == T6030) {
        rules = copy_rules_v10;
        nrules = ARRAY_SIZE(copy_rules_v10);
        layout = "T6030";
    } else if (high && !sio_m1_m2()) {
        rules = copy_rules_t6041;
        nrules = ARRAY_SIZE(copy_rules_t6041);
        layout = "high-window";
    }
    printf("sio: %s tables at 0x%lx\n", layout, siodata->iova_base);

    for (int i = 0; i < nrules; i++)
        if (add_rule(siodata, node, &rules[i], siodata->fwparams, &siodata->num_fwparams))
            goto err;

    /*
     * Which layout a low-window SIO firmware takes follows the protocol it reports when it starts,
     * and only the OS sees that: the M2's 13.5 firmware reports protocol 9 and takes the earlier
     * tables; its 27.2 firmware, with the same ADT, reports protocol 10 and takes T6030's (given
     * the earlier ones, it crashes at its first DMA channel configuration). Build both: the
     * earlier tables, and a second parameter list with T6030's shim records and device types in
     * place of the earlier ones. The OS sends the list for the protocol the firmware reports.
     */
    if (rules == copy_rules && add_v10_list(siodata, node))
        printf("sio: no tables for protocol 10; the earlier ones stand\n");

    mapping_fixup(siodata);

    return siodata;

err:
```

## Loader commit history (messages)
```
9fd0d63e sio: choose the table address and layout from where iBoot remapped the firmware
The address of the SIO boot tables and their layout were chosen by chip
ID. T6041 came first, then T6040, then T8140, then T6050, one commit
each, and every other chip fell through to 0x30000 and the earlier
layout.

What the list stood for is in the ADT. iBoot preloads the SIO firmware
and segment-ranges gives the address each segment is remapped to in
the SIO's DART:

- M1 and M2 (T8103, T8112, T600x) remap at 0x200000, a low window that
  takes the tables at 0x30000 in the earlier layout, as it always has;
- T6040, T6041, T8140 and T8152, and the T8132 ADTs, remap at
  0x10000000000. That is the space where 718b5de7 found 0x30000 outside
  the window, and where the T6041 layout and the first page past the
  segments are needed. T6050 needs the same, per 3b3e814c, so its live
  ADT has the segments there too.

Select the high-window layout and address when the lowest segment is
remapped above 4 GiB. A missing or empty segment-ranges keeps the
earlier layout and says so. A malformed one still fails the SIO setup,
which leaves the node off. T6030 keeps its own v10 layout at 0x30000.
It reports the same protocol as the high-window firmware, so nothing in
the ADT separates them, and 7e7981d2 measured that layout on it.

An empty non-keyed property (T6050's asio-ascwrap-tunables) now sends no
parameter on any chip, not only on T6050. A zero-length table is not a
parameter on any SoC.

Log the layout and address chosen.

The gates came from 718b5de7 and 972d028c by Ryan Murray, c583339d by
Ryan, and 3b3e814c by DjDeveloperr. T6030's layout came from 7e7981d2 by
Eryk Wieliczko.


9222b403 sio: give the low-window SIO on system firmware 27 the protocol-10 tables
The Mac mini M2 (T8112) on 27.2 system firmware runs a SIO firmware that
reports protocol 10. aura built it the earlier tables (five 32-byte DMA
shim records, eight device types). The firmware starts with them, but
crashes at the first DMA channel configuration ("Fifo allocation
overflow 2048:0"), so HDMI and DisplayPort audio cannot play.

With T6030's protocol-10 layout (six 36-byte shim records, nine device
types) the same firmware configures both DisplayPort audio channels and
streams; the AES engine on the same SIO is unaffected.

The ADT on 27.2 describes the SIO exactly as on 13.5, as T6030's does
for its own two layouts, so nothing in it tells the layouts apart. The
generation of the system firmware the SIO firmware is paired with is
the narrowest thing that does: low-window SIOs on firmware 27 or later
take the protocol-10 layout. High-window SIOs keep the T6041 tables.


e6d3b082 sio: give the low-window SIO both table layouts, the OS picks by protocol
The M2's SIO firmware on system firmware 13.5 reports protocol 9 and
takes the earlier boot tables; on 27.2, with an ADT the same as the 13.5
one's, it reports protocol 10 and takes T6030's six 36-byte shim records
and nine device types. Given the earlier tables, the 27.2 firmware
crashes at its first DMA channel configuration ("Fifo allocation
overflow"), so DisplayPort/HDMI audio on the Mac mini M2 never ran.

Only the OS sees the protocol (in the SIO's STARTED message), after the
boot loader has built the tables. So instead of choosing by the paired
firmware's version (the previous commit), build both: the earlier
tables as before in apple,sio-firmware-params, and a second list,
apple,sio-firmware-params-v10, with T6030's shim records and device
types in place of the earlier ones (the other tables are the same in
both layouts and are shared). The OS sends the list for the protocol
the firmware reports. T6030 and the high-window SIOs are unchanged.

Stage 1 is unchanged in size (_file_vital_end 0x10c080 before and
after; sio.o grows by 432 bytes inside the existing 64 KiB step).


```

## Kernel: how the OS picks a list (drivers/dma/apple-sio.c on main)
```c
static const char *sio_dt_params_name(struct sio_data *sio)
{
	struct device_node *np = sio->dev->of_node;

	if (sio->protocol != 10)
		return "apple,sio-firmware-params";
	if (!sio_t6030_check_node(np, "apple,sio-firmware-params-v10"))
		return "apple,sio-firmware-params-v10";
	if (!sio_t6030_check_node(np, "apple,sio-firmware-params"))
		return "apple,sio-firmware-params";

	sio->tables_mismatch = true;
	return NULL;
}
```

## DRAFT 1 (loader, design A = chip gate): diff on aura main
```diff
sio: an M1 or M2 takes the M1/M2 tables wherever iBoot remaps its firmware

9fd0d63e chose the SIO table layout from where iBoot remapped the
firmware: low (0x200000) on M1 and M2, 1 TiB from the M4 generation on.
An M2 under a newer iBoot remaps high too: the J414s (T6020) on system
firmware 27.2 with a 13.5 OS has its SIO segments at 0x10000000000. It
then got the T6041 tables, but its firmware is still the M2 one, which
reports protocol 9 and takes the earlier layout. Given 36-byte shim
records and nine device types, it crashes at its first DMA channel
configuration, a write fault in the shim registers:

  apple-sio 39bc00000.sio: RTKit: co-processor has crashed
  ESR    = 0x96000044
  FAR    = 0xffffffff00029014

The last message before it is CONFIGURE for the HDMI audio channel
(0x66), so HDMI audio never plays.

Keep the table address from the remap (past the segments when high),
but take the layout from the chip: an M1 or M2 gets the earlier tables
and the T6030 list for protocol 10, as on a low window, and the
high-window layout stays for the chips it was measured on.

Signed-off-by: Justin Pfister <git@jjrpf.com>


diff --git a/src/sio.c b/src/sio.c
index 13a75ace..db74b1c8 100644
--- a/src/sio.c
+++ b/src/sio.c
@@ -239,6 +239,9 @@ static struct copy_rule copy_rules_t6041[] = {
  * - from the M4 generation on (T6040/T6041, T8140, T6050; the T8132 and T8152 ADTs too) they sit
  *   at 1 TiB (remap 0x10000000000), where 0x30000 is outside the space, so the tables go on the
  *   first 16K page past the segments, in the T6041 layout.
+ * An M1 or M2 under a newer iBoot (the J414s, T6020, on system firmware 27.2 with a 13.5 OS) has
+ * its segments at 1 TiB too, so the tables go past them, but its firmware is still the M1/M2 one:
+ * it takes the earlier layout, or T6030's for protocol 10 (sio_m1_m2()).
  * Returns 1 for segments above 4 GiB, 0 for low or no segments and -1 for a malformed property,
  * with the end of the highest segment in *end.
  */
@@ -274,6 +277,28 @@ static int sio_segments_high(int node, u64 *end)
  * the first 16K page past them when iBoot remapped them into the high window. T6030's firmware
  * takes them at 0x30000 (7e7981d2, measured on that SoC), so it keeps that address.
  */
+/*
+ * The table layout follows the firmware, which follows the chip: an M1 or M2 runs the M1/M2 SIO
+ * firmware wherever iBoot remaps it. Given the T6041 tables, its protocol-9 firmware crashes at
+ * its first DMA channel configuration (a write fault in the shim registers).
+ */
+static bool sio_m1_m2(void)
+{
+    switch (chip_id) {
+        case T8103:
+        case T8112:
+        case T6000:
+        case T6001:
+        case T6002:
+        case T6020:
+        case T6021:
+        case T6022:
+            return true;
+        default:
+            return false;
+    }
+}
+
 static int sio_iova_base(int high, u64 end, u64 *base)
 {
     if (!high || chip_id == T6030) {
@@ -443,7 +468,7 @@ struct sio_data *sio_setup_fwdata(const char *adt_path)
         rules = copy_rules_v10;
         nrules = ARRAY_SIZE(copy_rules_v10);
         layout = "T6030";
-    } else if (high) {
+    } else if (high && !sio_m1_m2()) {
         rules = copy_rules_t6041;
         nrules = ARRAY_SIZE(copy_rules_t6041);
         layout = "high-window";
```

## Design B (alternative, not written yet)
Loader: leave every existing list as it is (high window keeps the T6041 layout in apple,sio-firmware-params). For a high-window SIO, additionally build the earlier layout (copy_rules) as a third list, apple,sio-firmware-params-v9, at the same high table base (past the segments), with the same undo-on-failure as add_v10_list. Kernel: in sio_dt_params_name(), when the firmware reports protocol 9 and apple,sio-firmware-params-v9 is present and valid, send it; otherwise today's behaviour. No chip check; protocol-10 firmwares (M4/M5 and any M1/M2 on the 27.x stub) get exactly what they get today. Costs: a second (kernel) PR; a few KiB of unused tables on M4-class Macs; the kernel must validate the -v9 list (sizes 5x32 shims, 8x8 types) like it validates -v10.

## DRAFT 1 PR text (loader)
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

## DRAFT 2 (kernel): dmaengine: apple-sio: don't let a crashed SIO hold up system sleep — full commit on aurora-silicon/linux main
```diff
dmaengine: apple-sio: don't let a crashed SIO hold up system sleep

A crashed SIO firmware runs nothing and moves no data, yet runtime and
system suspend still ask it to idle. The message can't be sent, so
every system sleep is refused until the next boot (J414s, T6020):

  apple-sio 39bc00000.sio: RTKit: Device is crashed, cannot send message
  apple-sio 39bc00000.sio: firmware did not stop for runtime suspend: -22
  apple-sio 39bc00000.sio: PM: dpm_run_callback(): sio_system_suspend [apple_sio] returns -22

Close admission when the firmware crashes, skip the stop in
sio_suspend() and sio_suspend_late(), and don't try to restart it in
sio_resume(). In sio_suspend_late(), a crashed SIO that the sleep's
commit would stop is reported quiesced, as an already stopped one is,
so the commit doesn't touch its ASC either. Nothing restarts a crashed
SIO, so it stays down until the next boot, as it does now, without
holding the system up.

sio-rpm-issue-tests gains the case (crash while active: runtime suspend
without a stop, no restart on resume, new work refused with -EIO) and
one mutation per guard.

Signed-off-by: Justin Pfister <git@jjrpf.com>


diff --git a/drivers/dma/apple-sio.c b/drivers/dma/apple-sio.c
index 424a8abb3c4d..e5792bd189b7 100644
--- a/drivers/dma/apple-sio.c
+++ b/drivers/dma/apple-sio.c
@@ -2205,6 +2205,8 @@ static void sio_rtk_crashed(void *cookie, const void *crashlog, size_t crashlog_
 	struct sio_data *sio = cookie;
 
 	dev_err(sio->dev, "SIO down (crashed)");
+	/* Nothing restarts it: admit no more work, and let sleep skip it. */
+	WRITE_ONCE(sio->rtk_unavailable, true);
 }
 
 /* The old accounting: a report is the current transfer's. */
@@ -3207,6 +3209,9 @@ static __maybe_unused int sio_suspend(struct device *dev)
 		return 0;
 	if (READ_ONCE(sio->removing))
 		return -EBUSY;
+	/* A crashed firmware runs nothing and moves no data: nothing to stop. */
+	if (apple_rtkit_is_crashed(sio->rtk))
+		return 0;
 
 	for (i = 0; i < sio->nchannels; i++) {
 		if (sio_chan_busy(&sio->channels[i]))
@@ -3242,6 +3247,9 @@ static __maybe_unused int sio_resume(struct device *dev)
 
 	if (!READ_ONCE(sio->rpm_stopped) && !READ_ONCE(sio->rtk_unavailable))
 		return 0;
+	/* Not restarted after a crash: it stays down, as sio_suspend() left it. */
+	if (apple_rtkit_is_crashed(sio->rtk))
+		return 0;
 
 	/*
 	 * A sibling domain (for example SPI or audio) can keep SIO's shared
@@ -3307,6 +3315,16 @@ static __maybe_unused int sio_suspend_late(struct device *dev)
 		return 0;
 	}
 
+	/*
+	 * A crashed firmware runs nothing and moves no data: it must not hold
+	 * the system up. It stays down; at the commit, nothing touches its ASC.
+	 */
+	if (apple_rtkit_is_crashed(sio->rtk)) {
+		if (sio->commit_registered || (sio->hw && sio->hw->commit_stop))
+			apple_sleep_coproc_set_quiesced(dev);
+		return 0;
+	}
+
 	for (i = 0; i < sio->nchannels; i++) {
 		if (sio_chan_busy(&sio->channels[i])) {
 			dev_err(dev, "channel %d is busy, refusing the sleep\n", i);
diff --git a/tools/asahi/run-host-tests.py b/tools/asahi/run-host-tests.py
index f91c3be71346..5220f2ce0c58 100644
--- a/tools/asahi/run-host-tests.py
+++ b/tools/asahi/run-host-tests.py
@@ -360,6 +360,8 @@ ASAHI_TESTS = {
                                      'drop-tx-pm-early', 'skip-issue-flush',
                                      'skip-remove-cancel', 'strand-on-resume-fail',
                                      'late-issue-rearms-tasklet',
+                                     'stop-crashed-firmware', 'restart-crashed-firmware',
+                                     'admit-after-crash',
                                      'clear-errors-on-start',
                                      'skip-remove-mailbox-off',
                                      'skip-remove-shutdown',
diff --git a/tools/asahi/sio-rpm-issue-tests.c b/tools/asahi/sio-rpm-issue-tests.c
index cd564b0bd494..c0a02add9c13 100644
--- a/tools/asahi/sio-rpm-issue-tests.c
+++ b/tools/asahi/sio-rpm-issue-tests.c
@@ -868,10 +868,11 @@ static int sio_stop_quiet(struct sio_chan *siochan)
 }
 #endif
 
+static bool g_crashed;
 static bool apple_rtkit_is_crashed(void *rtk)
 {
 	(void)rtk;
-	return false;
+	return g_crashed;
 }
 
 /* The model keeps no stale tags: every allocated tag waits for its reply. */
@@ -948,6 +949,7 @@ static void reset_env(struct sio_data *sio, struct device *dev, struct sio_hw_da
 	g_fail_sleep_stop = false;
 	g_fail_sleep_return = false;
 	g_fail_resume = false;
+	g_crashed = false;
 	g_unregistered = false;
 	g_rpm_barrier = false;
 	g_mailbox_off_calls = 0;
@@ -1444,7 +1446,26 @@ int main(void)
 	hw.commit_no_cpu_down = true;
 	assert(!sio_can_runtime_suspend(&sio));
 
-	printf("all 10 SIO runtime PM issue lifecycle scenarios passed\n");
+	/*
+	 * 11. The firmware crashes while active: runtime suspend completes
+	 *     without asking it to stop, the next resume does not restart it,
+	 *     and no new work is admitted.
+	 */
+	reset_env(&sio, &dev, &hw);
+	assert(sio_device_config(&ch->vc.chan, &cfg) == 0);
+	assert(g_config_calls == 1);
+	g_crashed = true;
+	sio_rtk_crashed(&sio, NULL, 0);
+	run_autosuspend(&dev);
+	assert(dev.rpm_status == RPM_SUSPENDED);
+	assert(g_stop_calls == 0);
+	ch->configured = false;
+	assert(sio_device_config(&ch->vc.chan, &cfg) == -EIO);
+	assert(g_reset_calls == 0);
+	assert(g_resume_calls == 0);
+	assert(g_config_calls == 1);
+
+	printf("all 11 SIO runtime PM issue lifecycle scenarios passed\n");
 #else
 	printf("all 6 SIO runtime PM issue lifecycle scenarios passed\n");
 #endif
diff --git a/tools/asahi/sio-rpm-issue-tests.py b/tools/asahi/sio-rpm-issue-tests.py
index 09088609378c..c2b963a5b4ad 100644
--- a/tools/asahi/sio-rpm-issue-tests.py
+++ b/tools/asahi/sio-rpm-issue-tests.py
@@ -73,6 +73,7 @@ FUNCTIONS = [
     "sio_remove",
     "sio_chan_busy",
     "sio_halt_cpu",
+    "sio_rtk_crashed",
     "sio_suspend",
     "sio_resume",
 ]
@@ -144,6 +145,23 @@ MUTATIONS = {
         "\t\tapple_rtkit_mailbox_off(sio->rtk);\n",
         "",
     ),
+    "stop-crashed-firmware": (
+        "\t/* A crashed firmware runs nothing and moves no data: nothing to stop. */\n"
+        "\tif (apple_rtkit_is_crashed(sio->rtk))\n"
+        "\t\treturn 0;\n",
+        "",
+    ),
+    "restart-crashed-firmware": (
+        "\t/* Not restarted after a crash: it stays down, as sio_suspend() left it. */\n"
+        "\tif (apple_rtkit_is_crashed(sio->rtk))\n"
+        "\t\treturn 0;\n",
+        "",
+    ),
+    "admit-after-crash": (
+        "\t/* Nothing restarts it: admit no more work, and let sleep skip it. */\n"
+        "\tWRITE_ONCE(sio->rtk_unavailable, true);\n",
+        "",
+    ),
     "skip-remove-shutdown": (
         "\t\tif (sio->arrays) {\n"
         "\t\t\tint err = apple_rtkit_shutdown(sio->rtk);",
@@ -238,6 +256,7 @@ def main():
                 "-Wextra",
                 "-Werror",
                 "-Wno-unused-function",
+                "-Wno-unused-parameter",
                 "-fsanitize=address,undefined",
                 "-fno-sanitize-recover=all",
                 "-D__packed=__attribute__((packed))",
```

## Context for draft 2: sio_suspend_late() as it is on main, and apple_sleep_coproc_set_quiesced()
```c
static __maybe_unused int sio_suspend_late(struct device *dev)
{
	struct sio_data *sio = dev_get_drvdata(dev);
	int i, ret;

	if (sio->asleep || sio->rpm_stopped) {
		if (sio->commit_registered || (sio->hw && sio->hw->commit_stop))
			apple_sleep_coproc_set_quiesced(dev);
		return 0;
	}

	if (!pm_suspend_via_firmware()) {
		if (sio->hw->stop_at_commit)
			device_set_wakeup_path(dev);
		return 0;
	}

	for (i = 0; i < sio->nchannels; i++) {
		if (sio_chan_busy(&sio->channels[i])) {
			dev_err(dev, "channel %d is busy, refusing the sleep\n", i);
			return -EBUSY;
		}
	}

	if (sio->commit_registered && apple_sleep_commit_stops_coprocs()) {
		if (sio->hw->commit_no_cpu_down) {
			apple_rtkit_hold_rx(sio->rtk);
			sio->rx_held = true;
		}
		apple_sleep_coproc_set_ready(dev, true);
		/*
		 * The commit stops it, through its ASC and mailbox, after the noirq
		 * phase: keep its power domain up until then, as genpd would power it
		 * down with the device runtime-suspended. Read with the domain down,
		 * both answer with an external abort.
		 */
		device_set_wakeup_path(dev);
		sio->commit_used = true;
		WRITE_ONCE(sio->asleep, true);
		return 0;
	}
	if (sio->hw->commit_stop) {
		apple_sleep_coproc_set_ready(dev, true);
		WRITE_ONCE(sio->asleep, true);
		return 0;
	}

	/* Idled any earlier, a refusal after it would leave it stopped. */
	if (sio->hw->stop_at_commit && apple_sleep_commit_stops_coprocs()) {
		dev_err(dev, "no stop at the sleep's commit: refusing the sleep\n");
		return -EBUSY;
	}

	ret = apple_rtkit_sleep_stop(sio->rtk, sio->base + REG_CPU_CONTROL);
	if (ret) {
		dev_err(dev, "firmware did not stop for sleep: %d\n", ret);
		if (apple_rtkit_sleep_return(sio->rtk, sio->base + REG_CPU_CONTROL)) {
			dev_err(dev, "firmware did not come back\n");
			WRITE_ONCE(sio->rtk_unavailable, true);
		}
		return ret;
	}
	WRITE_ONCE(sio->asleep, true);

	return 0;
}
void apple_sleep_coproc_set_quiesced(struct device *dev)
{
	struct apple_sleep_coproc *c;

	guard(mutex)(&apple_sleep_coprocs_lock);
	c = apple_sleep_coproc_find(dev);
	if (!c)
		return;
	c->ready = true;
	c->stopped = true;
	c->stop_ret = 0;
	c->wake_err = 0;
}
1465- * from a poll with interrupts off, so the table is read without its lock: entries only change
1466- * at registration.
1467- */
1468:void apple_sleep_coproc_crashed(struct device *dev)
1469-{
1470-	if (!apple_sleep || apple_sleep_coproc_find(dev))
1471-		return;
1472-	scoped_guard(spinlock_irqsave, &sleep_slp_ddr_lock) {
1473-		if (sleep_slp_ddr_crashed)
1474-			return;
1475-		sleep_slp_ddr_crashed = true;
1476-		sleep_slp_ddr_write();
1477-	}
1478-	dev_warn(apple_sleep->dev, "%s crashed: later sleeps take the deep path\n", dev_name(dev));
1479-}
1480-EXPORT_SYMBOL_GPL(apple_sleep_coproc_crashed);
```

## DRAFT 2 PR text
Title: dmaengine: apple-sio: don't let a crashed SIO hold up system sleep

**What:** Once the SIO firmware has crashed, every system sleep is refused until the next boot. A crashed firmware runs nothing and moves no data, but runtime and system suspend still ask it to idle, the message can't be sent, and `sio_suspend()` fails the whole suspend:

```
apple-sio 39bc00000.sio: RTKit: Device is crashed, cannot send message
apple-sio 39bc00000.sio: firmware did not stop for runtime suspend: -22
apple-sio 39bc00000.sio: PM: dpm_run_callback(): sio_system_suspend [apple_sio] returns -22
PM: Some devices failed to suspend, or early wake event detected
```

On a J414s (T6020, 13.5 stub) the SIO crashes at the first HDMI audio stream (a boot loader table layout problem, fixed separately in aurora-silicon/aura#<AURA>), so playing anything over HDMI ends system sleep for that boot.

This makes a crashed SIO stay out of the way:
- The crash callback closes admission (`rtk_unavailable`), so new channel configurations fail with `-EIO` instead of reaching a dead mailbox.
- `sio_suspend()` and `sio_suspend_late()` skip the stop when RTKit reports the firmware crashed. In `sio_suspend_late()`, an SIO that the sleep's commit would stop is reported quiesced, as an already stopped one is, so the commit doesn't touch its ASC either.
- `sio_resume()` doesn't try to restart a crashed firmware.

Nothing restarts a crashed SIO today, and this doesn't either: it stays down until the next boot, as now, but no longer blocks sleep. `sio-rpm-issue-tests` gains the case (crash while active: runtime suspend without a stop, no restart on resume, new work refused with `-EIO`) and one mutation per guard; the test fails on `main` without the fix.

**Tested:**
- J414s (T6020, OS firmware 13.5, system firmware 27.2) at <HEAD>, stock command line: crashed the SIO on purpose with an HDMI stream, then <RESULTS>. Before the fix on the same Mac: `pm_test=devices` refused by `sio_system_suspend` `-22` (`last_failed_dev 39bc00000.sio`).
- Earlier on the same Mac (the same change on an older base): refused (`pm_test=devices`) and deep sleep both passed with the SIO crashed, `suspend_stats` 2/0, both displays back; `pw-play` exited instead of hanging.
- `run-host-tests.py --only sio` <N>/<N>; the three new mutations are killed; `sio-rpm-issue-tests --ref <main>` fails the new case.

**Risk:** two-way door · only a SIO whose firmware has crashed: the new checks return early only when `apple_rtkit_is_crashed()`, so a healthy SIO on every SoC takes the same paths as before. The late-suspend change reports a crashed, commit-stopped SIO (T6030/T6041 class) as quiesced; that path is not exercised on hardware here (no crash on those Macs), only by reading `apple_sleep_coproc_set_quiesced()`.

**Not yet:** restarting a crashed SIO.

## Questions
1. Draft 2: correctness. Any path where a crashed SIO still blocks suspend, or where the new early returns are wrong for a healthy SIO? Is reporting quiesced for a crashed commit-stopped SIO right, given the set_quiesced contract above? Anything about runtime PM state (rpm_stopped/asleep) left inconsistent? Is the test convincing?
2. Loader: design A vs design B. Which is right under the rules, and why? Specifically: does A risk T6020 on the 27.2 OS stub (protocol 10, high window)? Anything in B that would break M4-class Macs?
3. PR texts: any overclaim, missing caveat, or wording a maintainer would push back on?
Answer in Markdown: a verdict per draft (OK / OK with changes / rework), then findings ranked by severity.
