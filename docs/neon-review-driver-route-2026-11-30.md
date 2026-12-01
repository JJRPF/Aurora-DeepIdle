### VERDICT
**Agree with changes.**

The core strategy (diffing hardware state at the commit point against B28, then aligning `sleep-t6020.h`/`sleep.c` with Aura 130's proven entry) is sound, but **three issues in the current plan will waste boots**:
1. **Unisolated B29 regression**: `gh5/port-step2` still hangs on the *working* PSCI route without the three old-route file swaps (`macsmc.c`, `pmp.rs`, `clk-apple-nco`). Debugging `apple_sleep.deep=1` on top of that conflates a platform/driver regression with a sleep-driver commit bug.
2. **Existing module parameters untested**: `sleep-t6020.h` already exposes `t6020_replay` and `t6020_wake_mask` (`sleep-t6020.h:108-115`) for two major divergences from Aura 130's working config (`psci_ctl[5]=0xf1`), which can be tested in one boot without code changes.
3. **psdump placement & persistence**: The dump point needs to sit between `commit_begin()` and `spin_table_stop_parked()` with guarded reads and reset-persistent storage.

---

### A. Plan review & psdump placement

**What is wrong, missing, or wasteful:**
- **Missing prerequisite (B29):** Resolve (or temporarily include) the B29 culprit among `macsmc.c`, `pmp.rs`, and `clk-apple-nco` before chasing `apple_sleep.deep=1` failures.
- **Wasteful if done out of order:** `t6020_replay=0` and `t6020_wake_mask=0` are already module parameters (`sleep-t6020.h:108-112`) and directly eliminate two known differences from Aura 130. Testing them takes one boot with no rebuild.
- **Misread of C35 vs C9:** `sleep-t6020.h:427,562` arms WD2 for 90 s (`T6020_WDT_COMMIT_SECS`), and `writel(1, s->commit)` reloads the engine's 60 s WD2. In C9/C10 (and patatman's J414s), WD2 fired at ~60 s (entry stalled). In C35, **neither** the 60 s nor the 90 s WD2 fired for 6.5 h — meaning either the S2R engine actually completed entry (stopping WD2) and then failed to wake/resume, or something after `0xb8` (such as `t6020_replay_mem()`) disabled/wedged WD2. Keep these two failure modes distinct.

**Where to place psdump and what it can safely read:**
- **Exact point:** In `apple_sleep_commit()` (`drivers/soc/apple/sleep.c:5883-5916`), place the dump **after `s->soc->ops->commit_begin(s)` (`sleep.c:5888-5889`) and before `spin_table_stop_parked()` (`sleep.c:5907`)** (i.e., around `sleep.c:5890`).
  - This matches the PSCI route's state entering Aura (`syscore_suspend` done, IRQs off, boot CPU running, before any T6020 commit register writes or secondary-core teardown).
  - *Caveat:* If deferred coprocessor stops (`last_stop`) happen inside `commit_begin()`, dumping after line 5889 captures their effect. If `last_stop` happens inside `commit_regs()` instead, dumping before line 5913 will show those coprocessors still running — verify where `last_stop` is called before interpreting the diff.
- **What is safe to read there:**
  - **Always safe:** All `apple,pmgr-pwrstate` (PSD) registers, since PMGR blocks are always-on and `commit_regs()` has not run yet.
  - **Safe only when guarded:** ASC mailbox control (`+0x8114`), ASC `CPU_CONTROL` (`+0x44`), and DART registers (MSD). Guard every read with `t6020_ps_is_on()` on the block's PMGR PS word (as `sleep-t6020.h:75-76,409` does); reading a gated block hangs the bus. Never read SEP's mailbox (`0x396408114`) once SEP is gated (`psci.c:480-483`).
  - **Unsafe / trap:** No `printk`/console output, no sleeping/allocations, and **if the run ends in a WD2 reset, any dump stored only in normal RAM will be lost** unless `psdump` writes to a reset-persistent region and flushes it with `dcache_clean_poc()`.
- **Could not verify:** `kernel/power/psdump.c`, `commit_begin()`, and `last_stop` are not in the provided excerpts, so I could not verify whether `psdump` already guards gated blocks or persists across a WD2 reset.

---

### B. Other drivers affected by `apple_sleep_commit_stops_coprocs()` / at-commit deferral

**Could not verify:** None of the other driver source files or tree-wide callers of `apple_sleep_commit_stops_coprocs()` were provided, so I cannot produce a verified `file:line` list across `drivers/`.

From the provided excerpts, the only visible deferral hook is:
- `apple_sleep_enclave.stop` (`sleep-t6020.h:430, 637`) — SEP commit-time handling.
- The four coprocessors in `t6020_asc[]` (`sleep-t6020.h:82-87`: `gfx-asc`, `ans`, `sio`, `pmp`) are the primary candidates to audit, especially `sio` and `pmp` (C35's counter `0x600c = 0x7c` gives `asc_halted = 0xc`, meaning `sio` and `pmp` were still powered on at `t6020_halt_ascs()`).

Before Boot 4, run an offline grep for `apple_sleep_commit_stops_coprocs`, `apple_sleep_enclave`, and `last_stop` across `drivers/` in `gh5/port-step2`.

---

### C. Concrete differences between the sleep driver and Aura 130 (ranked by likelihood)

1. **`t6020_replay_mem()` runs by default in the driver, but is OFF in Aura 130** *(highest likelihood for both C9 and C35)*
   - Driver: `t6020_replay = true` (`sleep-t6020.h:111`) -> `t6020_pre_commit()` calls `t6020_replay_mem()` (`sleep-t6020.h:375-387, 651-653`) right after `sleep_note(s, 0xb8)` and immediately before `writel(1, s->commit)`.
   - Aura 130: `psci_ctl[5] = 0xf1` has bit 2 clear, so `psci_replay_mem()` (`psci.c:1478-1479`) is **skipped**.
   - Writing macOS's memory-controller drain / late device sequence against Linux's state right before the timer can either stall the S2R sequencer (C9 WD2 reset) or wedge/corrupt DRAM or the watchdog path right after `0xb8` (C35).

2. **Different SEP quiesce register sequence** *(high likelihood for C9)*
   - Aura 130 (`psci.c:475-504`): Clears bit 0 of `QS_SEP_OUTBOX_CTRL` (`0x396408114`), polls `QS_PS_SEP` (`0x290280c00`) until `(w >> 24) == 0x10`, then writes **`0x1000030f`** (target `0xf`, `BIT(10)` clear, bits 8–9 set).
   - Driver (`sleep-t6020.h:430-436`): Does not touch `QS_SEP_OUTBOX_CTRL` here, writes **`(v & ~0x0f000700U) | BIT(10)`** (sets `BIT(10)`, clears bits 8–9 and 24–27), and polls `!FIELD_GET(PS_ACTUAL, v)`.
   - Leaving `T6020_EAST_SEP` in a different state than Aura's `0x1000030f` is a direct candidate for stalling the S2R entry sequencer. *(Could not verify what `apple_sleep_enclave` does prior to `commit_regs()`.)*

3. **Extra teardown steps in the driver that Aura 130 has OFF: PCIe RC/PHY teardown and `t6020_lower_macos_off()`** *(high likelihood for C9)*
   - Driver: Runs PCIe RC/PHY teardown (`sleep-t6020.h:459-472`; C35 counter `0x7c` confirms `t->pcie_rc == 1`) and lowers every word in `t6020_macos_off` (`sleep-t6020.h:481-483`). Also unconditionally writes `T6020_FABRIC_VAL` to `T6020_EAST_FABRIC1` (`sleep-t6020.h:492`) afterwards.
   - Aura 130 (`psci_ctl[1]=0xc16dcb3f`, `psci_ctl[5]=0xf1`): `PSCI_S2R_PCIE` (`psci.c:1449-1450`), `PSCI_S2R_HELD` (`psci.c:1443-1444`), and `psci_force_ps()` (`psci.c:1480-1481`) are all **OFF**, and Aura has no PCIe RC/PHY teardown at all.

4. **Unfixed B29 regression (`macsmc.c`, `pmp.rs`, `clk-apple-nco`)** *(medium-high likelihood for C9/C35)*
   - Since B29 hung on the proven PSCI route without those three file swaps, any S2R-blocking bug in those files will also break the sleep-driver route. *(Could not verify the diffs of those three files.)*

5. **Post-quiesce commit tail: AIC-mask order, timer writes, CPU stop/release order, `EDPRCR`/`DVFSLATE`, and cache flush** *(medium-high likelihood for C9)*
   - **AIC vs timer:** Aura masks AIC *before* writing `MPMGR_AON_S2R_TIMER` (`psci.c:1486-1487`, then `1548-1555` with 2–3 back-to-back writes). The driver writes `s->commit` (`sleep.c:5941`), *then* calls `aic_mask_all()` (`sleep.c:5944`), *then* calls `t6020_post_timer()` (`sleep.c:5947` -> `udelay(520)` + second write at `sleep-t6020.h:660-662`).
   - **Secondary CPU stop/release:** The driver calls `spin_table_stop_parked()` at `sleep.c:5907` *before* `commit_regs()` (before clusters/clocks/AMCC are lowered). Aura runs all `psci_quiesce_*()` steps *first*, then stops/releases parked cores (`psci.c:1489-1497, 1562-1563`).
   - **`EDPRCR`, `DVFSLATE`, and full cache flush:** Aura's `quiet` path has `PSCI_S2R_EDPRCR` (`psci.c:1499-1507`), `PSCI_S2R_DVFSLATE` (`psci.c:1508-1521`), and `dcsw_op_all(DCSW_OP_DCCISW)` right before `cpu_sleep_counted()` (`psci.c:1564-1566`). `t6020_sleep_commit_regs()` has no `EDPRCR` or `DVFSLATE` step, and `sleep.c:5934` only cleans `s->mbox`. *(Could not verify the exact bit definitions of `psci_ctl[1]=0xc16dcb3f`, nor the internals of `sleep_boot_wfi()` and `t8103_pre_commit()`.)*

6. **`t6020_halt_ascs()` ordering (early vs late)** *(medium likelihood — with a trap)*
   - Driver defaults to `t6020_asc_late = false`, halting ASCs right after SEP (`sleep-t6020.h:438-439`). Aura halts them last, after AMCC (`psci.c:1476-1477`).
   - **Trap:** Simply setting `t6020_asc_late=1` moves `t6020_halt_ascs()` to `sleep-t6020.h:552-553`, *after* `t6020_pmp` is powered off (`sleep-t6020.h:477-478`) and SIO is lowered (`450-453`), causing `t6020_ps_is_on()` (`sleep-t6020.h:409`) to **skip** PMP (and SIO). Only safe if PMP is already stopped beforehand.

7. **Wake mask & status overwrite** *(medium likelihood for C35's "never wakes" if entry actually succeeded)*
   - Driver (`sleep-t6020.h:108, 496-511`) overwrites `T6020_WAKE_MASK` and clears `T6020_WAKE_STATUS` by default; Aura 130 leaves iBoot's mask and latched status alone (`sleep-t6020.h:499`).

---

### D. Suggested next steps (concrete, one boot each)

1. **Offline (0 boots): Audit deferral hooks & decode `psci_ctl[1]=0xc16dcb3f`**
   - Grep `gh5/port-step2` `drivers/` for `apple_sleep_commit_stops_coprocs`, `apple_sleep_enclave`, and `last_stop` (answers B definitively and confirms where `last_stop` runs relative to `commit_begin()`).
   - Check `aura/src/psci.h` for every bit set in `0xc16dcb3f` (specifically `EDPRCR`, `DVFSLATE`, `LATEREL`, `STOPREQ`, `TWOWR`) and inspect `sleep_boot_wfi()` / `t8103_pre_commit()`.

2. **Boots 1–2 (PSCI route): Isolate and fix B29 first**
   - On `gh5/port-step2` (PSCI route), narrow which of the three swaps (`macsmc.c`, `pmp.rs`, `clk-apple-nco`) prevents the B29 hang and fix/carry it on `gh5/port-step2`. Do not test `apple_sleep.deep=1` until `gh5/port-step2` passes S2R cleanly on the PSCI route.

3. **Boot 3 (Sleep-driver route, no code change): Disable replay & wake-mask writes**
   - Boot the B29-clean kernel with `apple_sleep.deep=1 apple_sleep.t6020_replay=0 apple_sleep.t6020_wake_mask=0`.
   - Do **not** set `t6020_asc_late=1` yet (see trap in C.6).

4. **Boot 4 (Sleep-driver route): Capture psdump/MSD at `sleep.c:5890` and diff vs B28**
   - If Boot 3 still fails, hook `psdump` right after `commit_begin(s)` and before `spin_table_stop_parked()` (`sleep.c:5889-5895`), guarding ASC/DART reads with `t6020_ps_is_on()` and ensuring the buffer survives a WD2 reset. Diff against B28's `psd.txt` / `msd-old.txt` and fix any stray active domain/coprocessor.

5. **Boot 5 (Sleep-driver route): Match Aura 130's exact quiesce set**
   - If Boot 4's pre-commit state matches B28, temporarily disable PCIe RC/PHY teardown (`sleep-t6020.h:459-472`) and `t6020_lower_macos_off()` (`sleep-t6020.h:481-483`), and replace `sleep-t6020.h:430-436` with Aura's exact SEP sequence (`psci.c:485-494`: clear `0x396408114` bit 0, poll `(w >> 24) == 0x10`, write `0x1000030f` to `0x290280c00`), keeping `t6020_replay=0 t6020_wake_mask=0`.

6. **Boot 6 (Sleep-driver route): Match Aura 130's quiet commit tail**
   - If Boot 5 still WD2-resets, align `sleep.c:5900-5966` with Aura's `quiet` path (`psci.c:1484-1567`): mask AIC *before* writing `s->commit`, write `s->commit` back-to-back, add any missing `EDPRCR`/`DVFSLATE`/`DCCISW` steps found in Step 1, and move secondary-core stop/release to after `commit_regs()`.
