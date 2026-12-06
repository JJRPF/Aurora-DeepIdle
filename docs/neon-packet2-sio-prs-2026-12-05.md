You are an independent, critical reviewer, second round. You reviewed three drafts earlier (your review is summarized below); the author reworked them. You cannot run tools; everything is below. Check that each of your findings was handled correctly, and look for new bugs the rework introduced. Same project rules: no chip/firmware gates where the machine reports the answer; chicken-and-egg (loader first, kernel falls back to today's behaviour without it); evidence at the PR head; no AI attribution.

## Your earlier findings, and what the author did
1. set_quiesced on a crashed commit-stopped SIO: unsafe, untested. -> Every crash guard now applies only to SIOs the driver stops (!stop_at_commit && !commit_stop); commit-stopped SIOs keep today's handling exactly (even admission).
2. Loader design A (chip gate) -> replaced by design B: a high-window SIO also gets apple,sio-firmware-params-v9 (earlier layout incl. key 0x0b); kernel sends it only when protocol == 9 and it validates; otherwise today's choice.
3. Design B traps: 0x0b included in the v9 list (note: the kernel's protocol-9 sender drops the loader's 0x0b/0x0c and supplies its own response mapping, see sio_send_v9_dt_params below); protocol == 9 not != 10; MAX_FWDATA/params headroom and stage-1 size checked (unchanged _file_vital_end, sio.o +3304 B; host test shows mappings stay at 4 of 6).
4. rpm_stopped inconsistency on crashed runtime suspend -> now set true on crashed suspend, cleared on crashed resume, so sio_remove skips the mailbox while suspended. Admission on already-configured channels: author found prep_dma_cyclic already refuses when rtk_unavailable (code below), so no change.
5. Tests: busy-at-crash, remove, commit-stopped-unchanged cases added; sio_suspend_late not extracted (its crashed path is a plain early return for driver-stopped SIOs only).
6. Ordering vs !pm_suspend_via_firmware: for driver-stopped SIOs that branch returns 0 without side effects (device_set_wakeup_path only when stop_at_commit), so left as is.

## Kernel commit A: crashed SIO (on aurora main)
```diff
commit 7b3d7d1d5bb51504fedb7153a0816392999bd118
Author: Justin Pfister <git@jjrpf.com>
Date:   Sat Dec 5 18:45:41 2026 -0500

    dmaengine: apple-sio: don't let a crashed SIO hold up system sleep
    
    A crashed SIO firmware runs nothing and moves no data, yet runtime and
    system suspend still ask it to idle. The message can't be sent, so
    every system sleep is refused until the next boot (J414s, T6020):
    
      apple-sio 39bc00000.sio: RTKit: Device is crashed, cannot send message
      apple-sio 39bc00000.sio: firmware did not stop for runtime suspend: -22
      apple-sio 39bc00000.sio: PM: dpm_run_callback(): sio_system_suspend [apple_sio] returns -22
    
    For a SIO that only its driver stops (neither stop_at_commit nor
    commit_stop): close admission when the firmware crashes; in
    sio_suspend() and sio_suspend_late() skip the stop, recording a
    runtime-suspended one as stopped so that remove doesn't reach for its
    mailbox with the domain down; and in sio_resume() don't try to restart
    it. Nothing restarts a crashed SIO, so it stays down until the next
    boot, as it does now, but no longer holds the system up.
    
    A SIO the sleep's commit stops is left as it is: its crash is the
    commit's to handle, and nothing here has been tried on one.
    
    sio-rpm-issue-tests gains both cases (a crash with a channel busy:
    suspend without a stop, no restart on resume, new work refused with
    -EIO, remove without the mailbox; a commit-stopped SIO unchanged) and
    one mutation per guard.
    
    Signed-off-by: Justin Pfister <git@jjrpf.com>

diff --git a/drivers/dma/apple-sio.c b/drivers/dma/apple-sio.c
index 424a8abb3c4d..7d530b49d2e3 100644
--- a/drivers/dma/apple-sio.c
+++ b/drivers/dma/apple-sio.c
@@ -2200,11 +2200,27 @@ static struct dma_chan *sio_dma_of_xlate(struct of_phandle_args *dma_spec,
 	return dma_get_slave_channel(&sio->channels[index].vc.chan);
 }
 
+/*
+ * Only the driver stops this SIO's firmware: the sleep's commit doesn't
+ * (neither stop_at_commit nor commit_stop). Once that firmware has crashed,
+ * it runs nothing, moves no data and nothing restarts it, so suspend has
+ * nothing to stop and resume nothing to restart. A SIO the commit stops keeps
+ * the commit's own handling.
+ */
+static bool sio_crashed_driver_stopped(const struct sio_data *sio)
+{
+	return !sio->hw->stop_at_commit && !sio->hw->commit_stop &&
+	       apple_rtkit_is_crashed(sio->rtk);
+}
+
 static void sio_rtk_crashed(void *cookie, const void *crashlog, size_t crashlog_size)
 {
 	struct sio_data *sio = cookie;
 
 	dev_err(sio->dev, "SIO down (crashed)");
+	/* Nothing restarts it: admit no more work. */
+	if (!sio->hw->stop_at_commit && !sio->hw->commit_stop)
+		WRITE_ONCE(sio->rtk_unavailable, true);
 }
 
 /* The old accounting: a report is the current transfer's. */
@@ -3207,6 +3223,11 @@ static __maybe_unused int sio_suspend(struct device *dev)
 		return 0;
 	if (READ_ONCE(sio->removing))
 		return -EBUSY;
+	/* Nothing to stop; record it as stopped, so nothing touches its mailbox. */
+	if (sio_crashed_driver_stopped(sio)) {
+		WRITE_ONCE(sio->rpm_stopped, true);
+		return 0;
+	}
 
 	for (i = 0; i < sio->nchannels; i++) {
 		if (sio_chan_busy(&sio->channels[i]))
@@ -3242,6 +3263,11 @@ static __maybe_unused int sio_resume(struct device *dev)
 
 	if (!READ_ONCE(sio->rpm_stopped) && !READ_ONCE(sio->rtk_unavailable))
 		return 0;
+	/* Nothing restarts a crashed firmware: it stays down, powered again. */
+	if (sio_crashed_driver_stopped(sio)) {
+		WRITE_ONCE(sio->rpm_stopped, false);
+		return 0;
+	}
 
 	/*
 	 * A sibling domain (for example SPI or audio) can keep SIO's shared
@@ -3307,6 +3333,10 @@ static __maybe_unused int sio_suspend_late(struct device *dev)
 		return 0;
 	}
 
+	/* Nothing to stop: a crashed firmware must not hold the system up. */
+	if (sio_crashed_driver_stopped(sio))
+		return 0;
+
 	for (i = 0; i < sio->nchannels; i++) {
 		if (sio_chan_busy(&sio->channels[i])) {
 			dev_err(dev, "channel %d is busy, refusing the sleep\n", i);
diff --git a/tools/asahi/sio-rpm-issue-tests.c b/tools/asahi/sio-rpm-issue-tests.c
index cd564b0bd494..8a98a30134c5 100644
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
@@ -1444,7 +1446,60 @@ int main(void)
 	hw.commit_no_cpu_down = true;
 	assert(!sio_can_runtime_suspend(&sio));
 
-	printf("all 10 SIO runtime PM issue lifecycle scenarios passed\n");
+	/*
+	 * 11. The firmware of a SIO only its driver stops crashes while active:
+	 *     runtime suspend completes without asking it to stop, even with a
+	 *     channel busy, and records it stopped; resume doesn't restart it;
+	 *     no new work is admitted; remove leaves the dark mailbox alone.
+	 */
+	reset_env(&sio, &dev, &hw);
+	assert(sio_device_config(&ch->vc.chan, &cfg) == 0);
+	assert(g_config_calls == 1);
+	g_crashed = true;
+	sio_rtk_crashed(&sio, NULL, 0);
+	assert(sio.rtk_unavailable);
+	ch->pending = 1;
+	assert(sio_suspend(&dev) == 0);
+	assert(sio.rpm_stopped);
+	assert(g_stop_calls == 0);
+	ch->pending = 0;
+	assert(sio_resume(&dev) == 0);
+	assert(!sio.rpm_stopped);
+	run_autosuspend(&dev);
+	assert(dev.rpm_status == RPM_SUSPENDED);
+	assert(sio.rpm_stopped);
+	assert(g_stop_calls == 0);
+	ch->configured = false;
+	assert(sio_device_config(&ch->vc.chan, &cfg) == -EIO);
+	assert(g_reset_calls == 0);
+	assert(g_resume_calls == 0);
+	assert(g_config_calls == 1);
+	run_autosuspend(&dev);
+	assert(sio.rpm_stopped);
+	{
+		struct platform_device pdev = { .dev = dev };
+
+		pdev.dev.drvdata = &sio;
+		sio.dev = &pdev.dev;
+		sio_remove(&pdev);
+		assert(g_mailbox_off_calls == 0);
+	}
+
+	/*
+	 * 12. A SIO the sleep's commit stops keeps today's handling after a
+	 *     crash: admission stays as it was and runtime suspend still asks
+	 *     the firmware to stop.
+	 */
+	reset_env(&sio, &dev, &hw);
+	hw.stop_at_commit = true;
+	assert(sio_device_config(&ch->vc.chan, &cfg) == 0);
+	g_crashed = true;
+	sio_rtk_crashed(&sio, NULL, 0);
+	assert(!sio.rtk_unavailable);
+	run_autosuspend(&dev);
+	assert(g_stop_calls == 1);
+
+	printf("all 12 SIO runtime PM issue lifecycle scenarios passed\n");
 #else
 	printf("all 6 SIO runtime PM issue lifecycle scenarios passed\n");
 #endif
```

## Kernel context: admission and remove
```c
		/*
		 * T6030: publish the whole descriptor, its other fields zero;
		 * a slot may come back from an earlier transfer.
		 */
		if (siochan->host->hw->clear_period_desc)
			memset(d, 0, sizeof(*d));
		d->flag = 1; /* not sure what's up with this */
		d->iova = buf_addr + period_len * i;
		d->size = period_len;
	}
	dma_wmb();

	return siotx;
}

static struct dma_async_tx_descriptor *sio_prep_dma_cyclic(
	/* Quiesce RTKit report producers before the final drain and tasklet kill. */
	if (!READ_ONCE(sio->rpm_stopped) && !READ_ONCE(sio->asleep)) {
		if (sio->arrays) {
			int err = apple_rtkit_shutdown(sio->rtk);

			if (err) {
				dev_err(sio->dev,
					"SIO shutdown failed: %d; retaining DMA buffers\n",
					err);
				sio->rtk_shutdown_failed = true;
			} else {
				sio->rtk_stopped = true;
			}
		}
		apple_rtkit_mailbox_off(sio->rtk);
```

## Kernel commit B: -v9 list choice (on aurora main)
```diff
commit 553f5233a1ef791b0efc9a4e5642913539dd02ec
Author: Justin Pfister <git@jjrpf.com>
Date:   Sat Dec 5 23:23:22 2026 -0500

    dmaengine: apple-sio: send a protocol-9 firmware the loader's -v9 tables
    
    On the J414s (T6020) with system firmware 27.2 and a 13.5 OS, iBoot
    remaps the SIO firmware at 1 TiB, so the boot loader builds it the
    high-window tables: six 36-byte DMA shim records and nine device types.
    But the firmware is the M2's, reports protocol 9 and takes the earlier
    layout (five 32-byte records, eight types). The driver sends it the
    high-window tables and it crashes at its first DMA channel
    configuration, the HDMI audio channel.
    
    Only the driver sees the protocol, so the loader now also builds the
    earlier tables for a high-window SIO, as apple,sio-firmware-params-v9
    (aurora-silicon/aura, the same way a low-window SIO gets a -v10 list).
    For a firmware that reports protocol 9, send that list when it holds
    the map ranges, shim records and device types once each, at the earlier
    sizes, inside a window the loader mapped, as the -v10 list is checked.
    Otherwise, and for every other protocol, the lists are chosen as
    before: an older loader gives no -v9 list, and the first list goes out
    as now.
    
    sio_t6030_check_params() and sio_t6030_check_node() take the table
    sizes to check against. sio-params-tests runs the choice over fake
    lists (protocol 9 with a valid, missing, wrong-size or unmapped -v9
    list; other protocols; protocol 10 unchanged), with a mutation for
    each condition.
    
    Signed-off-by: Justin Pfister <git@jjrpf.com>

diff --git a/drivers/dma/apple-sio.c b/drivers/dma/apple-sio.c
index 424a8abb3c4d..abf0fb8fdecd 100644
--- a/drivers/dma/apple-sio.c
+++ b/drivers/dma/apple-sio.c
@@ -349,21 +349,35 @@ struct sio_t6030_window {
 	u64 size;
 };
 
-static const struct {
+struct sio_table_size {
 	u32 key;
 	u32 size;
-} sio_t6030_tables[] = {
+};
+
+static const struct sio_table_size sio_t6030_tables[] = {
 	{ 0x1a, 4 * 16 },	/* map ranges */
 	{ 0x1c, 9 * 8 },	/* device types */
 	{ 0x22, 6 * 36 },	/* DMA shims */
 };
 
 /*
- * 0 when the parameters hold each protocol-10 table once, at its exact size, entirely inside one
- * of the windows the boot loader mapped for the SIO; -EINVAL otherwise.
+ * The same tables for a firmware that reports protocol 9: five 32-byte DMA shim records and
+ * eight device types. A loader that remaps the SIO high builds them as a second list,
+ * apple,sio-firmware-params-v9, beside the high-window tables of the first.
+ */
+static const struct sio_table_size sio_v9_tables[] = {
+	{ 0x1a, 4 * 16 },	/* map ranges */
+	{ 0x1c, 8 * 8 },	/* device types */
+	{ 0x22, 5 * 32 },	/* DMA shims */
+};
+
+/*
+ * 0 when the parameters hold each of tables once, at its exact size, entirely inside one of the
+ * windows the boot loader mapped for the SIO; -EINVAL otherwise.
  */
 static int sio_t6030_check_params(const u32 *params, unsigned int nparams,
-				  const struct sio_t6030_window *windows, unsigned int nwindows)
+				  const struct sio_t6030_window *windows, unsigned int nwindows,
+				  const struct sio_table_size *tables, unsigned int ntables)
 {
 	unsigned int i, j, t;
 
@@ -377,20 +391,20 @@ static int sio_t6030_check_params(const u32 *params, unsigned int nparams,
 			if (params[i] == params[j])
 				return -EINVAL;
 
-	for (t = 0; t < ARRAY_SIZE(sio_t6030_tables); t++) {
+	for (t = 0; t < ntables; t++) {
 		bool have_page = false, have_size = false, inside = false;
 		u64 start = 0, size = 0, end;
 
 		for (i = 0; i < nparams; i += 2) {
-			if (params[i] == sio_t6030_tables[t].key) {
+			if (params[i] == tables[t].key) {
 				start = (u64)params[i + 1] << 12;
 				have_page = true;
-			} else if (params[i] == sio_t6030_tables[t].key + 1) {
+			} else if (params[i] == tables[t].key + 1) {
 				size = params[i + 1];
 				have_size = true;
 			}
 		}
-		if (!have_page || !have_size || size != sio_t6030_tables[t].size)
+		if (!have_page || !have_size || size != tables[t].size)
 			return -EINVAL;
 		if (check_add_overflow(start, size, &end) || end > SIO_T6030_IOVA_LIMIT)
 			return -EINVAL;
@@ -459,7 +473,8 @@ static int sio_t6030_windows(struct device_node *np, struct sio_t6030_window *wi
 }
 
 /* 0 when the node's boot tables in propname are protocol-10 tables inside its mapped windows */
-static int sio_t6030_check_node(struct device_node *np, const char *propname)
+static int sio_t6030_check_node(struct device_node *np, const char *propname,
+				const struct sio_table_size *tables, unsigned int ntables)
 {
 	struct sio_t6030_window windows[SIO_T6030_WINDOWS_MAX];
 	u32 params[2 * SIO_T6030_PARAMS_MAX];
@@ -472,12 +487,13 @@ static int sio_t6030_check_node(struct device_node *np, const char *propname)
 	nwindows = sio_t6030_windows(np, windows, ARRAY_SIZE(windows));
 	if (nwindows < 0)
 		return nwindows;
-	return sio_t6030_check_params(params, nparams, windows, nwindows);
+	return sio_t6030_check_params(params, nparams, windows, nwindows, tables, ntables);
 }
 
 static int sio_t6030_check_boot_tables(struct device *dev)
 {
-	if (sio_t6030_check_node(dev->of_node, "apple,sio-firmware-params")) {
+	if (sio_t6030_check_node(dev->of_node, "apple,sio-firmware-params", sio_t6030_tables,
+				 ARRAY_SIZE(sio_t6030_tables))) {
 		dev_err(dev, "boot tables are not for SIO protocol 10; leaving the SIO stopped\n");
 		return -ENODEV;
 	}
@@ -2788,11 +2804,24 @@ static const char *sio_dt_params_name(struct sio_data *sio)
 {
 	struct device_node *np = sio->dev->of_node;
 
+	/*
+	 * A high-window SIO's first list has the protocol-10 layout, which a protocol-9 firmware
+	 * crashes on; the loader adds the earlier tables as -v9. Without them (an older loader), the
+	 * first list as before.
+	 */
+	if (sio->protocol == 9) {
+		if (!sio_t6030_check_node(np, "apple,sio-firmware-params-v9", sio_v9_tables,
+					  ARRAY_SIZE(sio_v9_tables)))
+			return "apple,sio-firmware-params-v9";
+		return "apple,sio-firmware-params";
+	}
 	if (sio->protocol != 10)
 		return "apple,sio-firmware-params";
-	if (!sio_t6030_check_node(np, "apple,sio-firmware-params-v10"))
+	if (!sio_t6030_check_node(np, "apple,sio-firmware-params-v10", sio_t6030_tables,
+				  ARRAY_SIZE(sio_t6030_tables)))
 		return "apple,sio-firmware-params-v10";
-	if (!sio_t6030_check_node(np, "apple,sio-firmware-params"))
+	if (!sio_t6030_check_node(np, "apple,sio-firmware-params", sio_t6030_tables,
+				  ARRAY_SIZE(sio_t6030_tables)))
 		return "apple,sio-firmware-params";
 
 	sio->tables_mismatch = true;
```

## Kernel context: protocol-9 sender and the sending function
```c
static const u16 sio_v9_param_order[] = {
	0x0f, 0x10,	/* panic buffer */
	0x1a, 0x1b,	/* map ranges */
	0x1e, 0x1f,	/* ASC-wrapper tunables */
	0x20, 0x21,	/* optional miscellaneous tunables */
	0x24, 0x25,	/* optional power-state register table */
	0x22, 0x23,	/* DMA shims */
	0x1c, 0x1d,	/* device types, after shims */
	0x30d, 0x30e,	/* performance endpoint, after control tables */
};
static int sio_send_dt_params(struct sio_data *sio)
{
	struct device_node *np = sio->dev->of_node;
	const char *propname;
	int nparams, err, i;

	if (sio->hw->send_dt_params)
		return sio->hw->send_dt_params(sio);

	propname = sio_dt_params_name(sio);
	if (!propname) {
		dev_err(sio->dev, "boot tables are not for SIO protocol 10; no DMA\n");
		return 0;
	}

	nparams = of_property_count_u32_elems(np, propname);
	if (nparams < 0) {
		err = nparams;
		goto badprop;
	}
	if (sio->protocol == 9) {
		const __be32 *params = of_get_property(np, propname, NULL);

		if (!params)
			return -EINVAL;
		return sio_send_v9_dt_params(sio, params, nparams, sio_set_param);
	}

	for (i = 0; i < nparams / 2; i++) {
		u32 key, val;

		err = of_property_read_u32_index(np, propname, 2 * i, &key);
		if (err)
			goto badprop;
		err = of_property_read_u32_index(np, propname, 2 * i + 1, &val);
		if (err)
			goto badprop;

		err = sio_set_param(sio, key, val);
		if (err)
			return err;
	}

	return 0;

badprop:
	return dev_err_probe(sio->dev, err, "failed to read '%s'\n", propname);
}
```

## Loader commit (aura)
```diff
commit dd55286eef1bd90366fdc5864cbc31a5f60b9c3b
Author: Justin Pfister <git@jjrpf.com>
Date:   Sat Dec 5 23:16:22 2026 -0500

    sio: give a high-window SIO the earlier tables too, the OS picks by protocol
    
    The J414s (T6020) on system firmware 27.2 with a 13.5 OS has its SIO
    firmware remapped at 1 TiB, so it gets the high-window tables. But that
    firmware is the M2's: it reports protocol 9 and takes the earlier
    layout. Given 36-byte shim records and nine device types, it crashes at
    its first DMA channel configuration (the HDMI audio channel, data abort
    writing at FAR 0xffffffff00029014), so HDMI audio never plays.
    
    Neither the window nor anything else in the ADT tells which protocol
    the firmware will report: only the OS sees it, in the STARTED message.
    So, as e6d3b082 does for a low-window SIO, build a second list: a
    high-window SIO also gets apple,sio-firmware-params-v9, with the
    earlier tables at the same high address (the response array, key
    0x0b; five 32-byte shim records; eight device types) and the other
    tables shared with the first list. The OS sends it to a firmware that
    reports protocol 9, and the first list to any other.
    
    The first list is unchanged everywhere, so is everything else a
    protocol-10 firmware gets; the new list only costs a high-window SIO
    about 7 KiB of tables in the page already mapped for them. Like the
    protocol-10 list, it is optional: a failure to build it undoes it.
    add_v10_list() becomes add_second_list(), given the rules and which
    parameters get their own tables, for both lists.
    
    Stage 1 is unchanged in size (_file_vital_end 0xfce68 before and
    after; sio.o grows by 3304 bytes). test_sio_v9_list checks the list
    from a fake high-window ADT (the first list unchanged, the earlier
    layout in the second, the shared tables the same, every table mapped
    past the segments) and the undo when each of its allocations fails.
    
    Signed-off-by: Justin Pfister <git@jjrpf.com>

diff --git a/src/kboot.c b/src/kboot.c
index f517766a..ec356ba9 100644
--- a/src/kboot.c
+++ b/src/kboot.c
@@ -12072,6 +12072,17 @@ static int dt_set_sio_fwdata(const char *adt_path, const char *fdt_alias)
             bail_cleanup("FDT: couldn't append to SIO parameters\n");
     }
 
+    /* The parameters for a firmware that reports protocol 9, where they differ */
+    for (int i = 0; i < siodata->num_fwparams_v9; i++) {
+        struct sio_fwparam *param = &siodata->fwparams_v9[i];
+
+        if (fdt_appendprop_u32(dt, node, "apple,sio-firmware-params-v9", param->key))
+            bail_cleanup("FDT: couldn't append to SIO parameters\n");
+
+        if (fdt_appendprop_u32(dt, node, "apple,sio-firmware-params-v9", param->value))
+            bail_cleanup("FDT: couldn't append to SIO parameters\n");
+    }
+
 err:
     free(siodata);
     return 0;
diff --git a/src/sio.c b/src/sio.c
index 13a75ace..76c95552 100644
--- a/src/sio.c
+++ b/src/sio.c
@@ -372,34 +372,37 @@ static int add_rule(struct sio_data *siodata, int node, struct copy_rule *rule,
 }
 
 /*
- * Adds the second parameter list for a low-window SIO firmware that reports protocol 10: T6030's
- * shim records and device types, the other tables shared with the earlier list. The list is
- * optional, so a failure undoes it and leaves the earlier tables as they were.
+ * Adds a second parameter list, for the other protocol a SIO firmware with these segments may
+ * report: rules' tables for the parameters in own[], the other tables shared with the first list
+ * (they are the same in both layouts). The list is optional, so a failure undoes it and leaves the
+ * first list as it was.
  */
-static int add_v10_list(struct sio_data *siodata, int node)
+static int add_second_list(struct sio_data *siodata, int node, struct copy_rule *rules, int nrules,
+                           const int *own, int nown, struct sio_fwparam *params, int *nparams)
 {
     int num_fwdata = siodata->num_fwdata;
     u64 last_size = num_fwdata ? siodata->fwdata[num_fwdata - 1].size : 0;
 
-    for (int i = 0; i < (int)ARRAY_SIZE(copy_rules_v10); i++) {
-        struct copy_rule *rule = &copy_rules_v10[i];
+    for (int i = 0; i < nrules; i++) {
+        struct copy_rule *rule = &rules[i];
+        bool is_own = false;
 
-        if (rule->fw_param == PARAM_DMASHIM_DATA || rule->fw_param == PARAM_DEVICE_TYPE) {
-            if (add_rule(siodata, node, rule, siodata->fwparams_v10, &siodata->num_fwparams_v10))
+        for (int k = 0; k < nown; k++)
+            is_own |= rule->fw_param == own[k];
+        if (is_own) {
+            if (add_rule(siodata, node, rule, params, nparams))
                 goto undo;
             continue;
         }
-        /* The other tables are the same in both layouts. */
         for (int j = 0; j + 1 < siodata->num_fwparams; j += 2) {
             if (siodata->fwparams[j].key != (u32)rule->fw_param)
                 continue;
-            if (siodata->num_fwparams_v10 + 1 >= MAX_FWPARAMS)
+            if (*nparams + 1 >= MAX_FWPARAMS)
                 goto undo;
-            siodata->fwparams_v10[siodata->num_fwparams_v10++] = siodata->fwparams[j];
-            siodata->fwparams_v10[siodata->num_fwparams_v10++] = siodata->fwparams[j + 1];
+            params[(*nparams)++] = siodata->fwparams[j];
+            params[(*nparams)++] = siodata->fwparams[j + 1];
         }
     }
-    printf("sio: and the T6030 tables for protocol 10\n");
     return 0;
 
 undo:
@@ -409,7 +412,7 @@ undo:
     if (num_fwdata)
         siodata->fwdata[num_fwdata - 1].size = last_size;
     siodata->num_fwdata = num_fwdata;
-    siodata->num_fwparams_v10 = 0;
+    *nparams = 0;
     return -1;
 }
 
@@ -462,8 +465,34 @@ struct sio_data *sio_setup_fwdata(const char *adt_path)
      * earlier tables, and a second parameter list with T6030's shim records and device types in
      * place of the earlier ones. The OS sends the list for the protocol the firmware reports.
      */
-    if (rules == copy_rules && add_v10_list(siodata, node))
-        printf("sio: no tables for protocol 10; the earlier ones stand\n");
+    if (rules == copy_rules) {
+        static const int own[] = {PARAM_DMASHIM_DATA, PARAM_DEVICE_TYPE};
+
+        if (add_second_list(siodata, node, copy_rules_v10, ARRAY_SIZE(copy_rules_v10), own,
+                            ARRAY_SIZE(own), siodata->fwparams_v10, &siodata->num_fwparams_v10))
+            printf("sio: no tables for protocol 10; the earlier ones stand\n");
+        else
+            printf("sio: and the T6030 tables for protocol 10\n");
+    }
+
+    /*
+     * The segments' window doesn't settle the protocol either: the J414s (T6020) on system
+     * firmware 27.2 with a 13.5 OS has its SIO firmware remapped at 1 TiB, yet that firmware is
+     * the M2's, reports protocol 9 and takes the earlier tables (given the high-window ones, it
+     * crashes at its first DMA channel configuration). So a high-window SIO also gets a list with
+     * the earlier tables, at the same high address: the response array (key 0x0b), the earlier
+     * shim records and device types, the other tables shared. The OS sends it to a firmware that
+     * reports protocol 9, and the first list to any other.
+     */
+    if (rules == copy_rules_t6041) {
+        static const int own[] = {PARAM_UNK_000b, PARAM_DMASHIM_DATA, PARAM_DEVICE_TYPE};
+
+        if (add_second_list(siodata, node, copy_rules, ARRAY_SIZE(copy_rules), own, ARRAY_SIZE(own),
+                            siodata->fwparams_v9, &siodata->num_fwparams_v9))
+            printf("sio: no tables for protocol 9; the high-window ones stand\n");
+        else
+            printf("sio: and the earlier tables for protocol 9\n");
+    }
 
     mapping_fixup(siodata);
 
diff --git a/src/sio.h b/src/sio.h
index abdd0072..7b306091 100644
--- a/src/sio.h
+++ b/src/sio.h
@@ -28,6 +28,9 @@ struct sio_data {
     /* Low-window SIO: the parameters for a firmware that reports protocol 10, if any */
     struct sio_fwparam fwparams_v10[MAX_FWPARAMS];
     int num_fwparams_v10;
+    /* High-window SIO: the parameters for a firmware that reports protocol 9, if any */
+    struct sio_fwparam fwparams_v9[MAX_FWPARAMS];
+    int num_fwparams_v9;
 };
 
 struct sio_data *sio_setup_fwdata(const char *adt_path);
```

## Loader context: allocator and add_rule
```c
static void *alloc_mapped_data(struct sio_data *siodata, size_t size, u64 *iova)
{
    if (siodata->num_fwdata >= MAX_FWDATA)
        return NULL;

    struct sio_mapping *mapping = &siodata->fwdata[siodata->num_fwdata];

#ifdef MERGE_SIO_FWDATA
    if (siodata->num_fwdata &&
        ALIGN_UP((mapping - 1)->size, SZ_16K) >= (mapping - 1)->size + size) {
        mapping--;
        *iova = mapping->iova + mapping->size;
        mapping->size = ALIGN_UP(mapping->size + size, SZ_4K);
        goto done;
    }
#endif

    if (!siodata->num_fwdata++)
        mapping->iova = *iova = siodata->iova_base;
    else
        mapping->iova = *iova = ALIGN_UP((mapping - 1)->iova + (mapping - 1)->size, SZ_16K);
    mapping->size = ALIGN_UP(size, SZ_4K);
    mapping->phys = top_of_memory_alloc(size);
    memset64((void *)mapping->phys, 0, ALIGN_UP(mapping->size, SZ_16K));

done:
    return (void *)((*iova - mapping->iova) + mapping->phys);
}

static void mapping_fixup(struct sio_data *siodata)
{
    for (int i = 0; i < siodata->num_fwdata; i++) {
        struct sio_mapping *mapping = &siodata->fwdata[i];
        mapping->size = ALIGN_UP(mapping->size, SZ_16K);
    }
}

static void *add_fwdata(struct sio_data *siodata, struct sio_fwparam *params, int *nparams,
                        size_t size, u32 param_id)
{
    if (*nparams + 1 >= MAX_FWPARAMS)
        return NULL;

    u64 iova;
    void *p = alloc_mapped_data(siodata, size, &iova);

    if (!p)
        return NULL;

    struct sio_fwparam *param = &params[*nparams];
    param->key = param_id;
    param->value = iova >> 12;
    param++;
    param->key = param_id + 1;
    param->value = size;
    *nparams += 2;

    return p;
}

```

## Questions
1. Per commit: verdict (OK / OK with changes / rework) and findings ranked by severity, with evidence and a concrete fix.
2. Commit B: is choosing -v9 only on a valid list right, and is falling back to the first list (which crashes this firmware) the right fallback under the chicken-and-egg rule, versus refusing DMA?
3. Loader: anything that changes what any existing Mac gets today? Anything wrong with the shared-table copy or the undo?
4. Commit A: any remaining path where the crash guards misfire or the rpm_stopped handling is wrong (e.g. system suspend via force-suspend, sio_suspend_late's first check, sio_commit_stop)?
