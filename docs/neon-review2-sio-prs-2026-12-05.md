### 1. Per-commit verdicts and findings

#### Kernel commit A (`7b3d7d1d5bb5` — crashed SIO): **OK with changes**
All Round 1 findings on this commit were addressed cleanly (restricting every guard to `!stop_at_commit && !commit_stop`, pairing `rpm_stopped` across `sio_suspend`/`sio_resume`, and keeping `sio_remove` off the dark mailbox). Remaining issues are test/verification gaps rather than logic bugs:

1. **Medium — Admission on already-configured channels is unverified in context and untested.**
   - *Evidence:* The pasted context truncates `sio_prep_dma_cyclic()` right at its signature, and Test 11 explicitly clears `ch->configured = false` before calling `sio_device_config()`.
   - *Risk:* An already-configured channel calling `sio_prep_dma_cyclic()` (or `sio_prep_slave_sg()` / `sio_issue_pending()` on an already-prepared descriptor) isn't exercised by Test 11.
   - *Fix:* Verify `sio_prep_dma_cyclic()` (and any other submit/issue entry point) refuses cleanly when `READ_ONCE(sio->rtk_unavailable)` is set without leaking a PM reference or tag, and add an already-configured channel check to Test 11.
2. **Low — `hw.commit_stop = true` is untested, and the commit message overstates mutation coverage.**
   - *Evidence:* Test 12 only sets `hw.stop_at_commit = true`; a mutation removing `!sio->hw->commit_stop` from `sio_crashed_driver_stopped()` or `sio_rtk_crashed()` would not be caught. In addition, the commit message says *"one mutation per guard"*, but `sio_suspend_late()` is not in `sio-rpm-issue-tests.c`.
   - *Fix:* Add a `hw.commit_stop = true` sub-case to Test 12 (checking `!sio.rtk_unavailable` and `g_stop_calls == 1`) and qualify the commit message (*"one mutation per runtime-PM and admission guard"*).
3. **Nit — Duplicated predicate.**
   - *Evidence:* `!sio->hw->stop_at_commit && !sio->hw->commit_stop` appears separately in `sio_crashed_driver_stopped()` and `sio_rtk_crashed()`.
   - *Fix:* Factor out `static bool sio_driver_stopped(const struct sio_data *sio)` and call it from both.

---

#### Kernel commit B (`553f5233a1ef` — `-v9` list choice): **OK with changes**
Design B is clean, protocol-driven (`sio->protocol == 9`), and has no chip/firmware gates. Check these items before merging:

1. **High — Verify `SIO_T6030_PARAMS_MAX` (and `SIO_T6030_WINDOWS_MAX`) headroom against the `-v9` list.**
   - *Evidence:* `sio_t6030_check_node()` copies the DT property into `u32 params[2 * SIO_T6030_PARAMS_MAX]`. Because the loader includes `0x0b`/`0x0c` in `apple,sio-firmware-params-v9` (+2 `sio_fwparam` entries / +4 `u32`s vs the high-window list), a SIO with `0x0b`, `0x0f`, `0x1a`, `0x1c`, `0x1e`, `0x20`, `0x22`, `0x24`, and `0x30d` has **18 `sio_fwparam` entries (36 `u32`s)**. If `SIO_T6030_PARAMS_MAX < 18` (e.g., 16), `sio_t6030_check_node()` will **silently reject** a valid `-v9` list and fall back to the crashing protocol-10 list. Similarly, if the `-v9` tables spill into a 5th/6th `fwdata` mapping, `SIO_T6030_WINDOWS_MAX` must be `>= MAX_FWDATA` (6).
   - *Fix:* Confirm `SIO_T6030_PARAMS_MAX >= MAX_FWPARAMS` (and `>= 18`) and `SIO_T6030_WINDOWS_MAX >= MAX_FWDATA`, and include a full-size `-v9` list (with `0x0b`/`0x0c` and all optional tables) in `sio-params-tests`.
2. **Medium — Silent fallback when `-v9` is present in DT but invalid.**
   - *Evidence:* In `sio_dt_params_name()`, if `apple,sio-firmware-params-v9` exists but fails `sio_t6030_check_node()` (wrong size, unmapped, or exceeding `SIO_T6030_PARAMS_MAX`), it silently returns `"apple,sio-firmware-params"`.
   - *Fix:* If `of_property_present(np, "apple,sio-firmware-params-v9")` is true and `sio_t6030_check_node()` fails, emit a `dev_warn()` so a loader/DT bug is visible in dmesg rather than looking like an old loader.
3. **Low — Stale comment and unverified `hw->send_dt_params` / test diff.**
   - *Evidence:* The comment above `sio_t6030_check_node()` still says `/* 0 when the node's boot tables in propname are protocol-10 tables inside its mapped windows */`. Also, `sio_send_dt_params()` short-circuits before `sio_dt_params_name()` if `sio->hw->send_dt_params` is set (confirm T6020 leaves it `NULL`), and the `sio-params-tests` diff was not included in the review packet.
   - *Fix:* Update the comment to match `sio_t6030_check_params()`.

---

#### Loader commit (`dd55286eef1b` — `aura` `-v9` list): **OK with changes**
Clean generalization of `add_v10_list()` to `add_second_list()`, no chip gate, and stage-1 size is untouched. Several subtle loader/ADT invariants need verification and wording fixes:

1. **High — Verify `copy_rules` vs `copy_rules_t6041` parity and behavior on real protocol-10 (M3/M4/T6041) ADTs.**
   - *Evidence:* `add_second_list()` walks `copy_rules`, generates `own[] = {PARAM_UNK_000b, PARAM_DMASHIM_DATA, PARAM_DEVICE_TYPE}` via `add_rule()`, and copies every other rule by matching `siodata->fwparams[j].key == rule->fw_param` (stepping `j += 2`).
   - *Two risks:*
     1. If **any** rule outside `own[]` differs in presence or layout between `copy_rules` and `copy_rules_t6041` (for example, `0x0f` panic buffer, `0x20`, `0x24`, or `0x30d`), `add_second_list()` will either silently omit it from `fwparams_v9` or copy the wrong layout. Likewise if any entry in `siodata->fwparams` is added outside `copy_rules` or is not a 2-`sio_fwparam` pair.
     2. `if (rules == copy_rules_t6041)` runs on **every** high-window Mac, including M3/M4/T6041 machines that report protocol 10. If `copy_rules`'s `add_rule()` for `PARAM_DMASHIM_DATA` (5×32 B) or `PARAM_DEVICE_TYPE` (8×8 B) does not handle a T6041 ADT's larger/different records gracefully, it could fail on every boot (noisy log + undo) or worse (truncate/overflow).
   - *Fix:* Verify the full delta between `copy_rules` and `copy_rules_t6041` is strictly `{0x0b, 0x22, 0x1c}`, and run `test_sio_v9_list` / boot-test against a real T6041/M4 ADT as well as J414s.
2. **Medium — `SZ_4K` rounding in `alloc_mapped_data()` contradicts the commit message's "7 KiB in the page already mapped" claim and can add a `fwdata` mapping on protocol-10 Macs.**
   - *Evidence:* Look at `alloc_mapped_data()`:
     ```c
     mapping->size = ALIGN_UP(mapping->size + size, SZ_4K);
     ```
     Every `add_rule()` call advances `mapping->size` by at least `SZ_4K`. Three `own[]` tables (`0x0b`, `0x22`, `0x1c`) therefore consume **at least 12 KiB** of 4K-aligned IOVA space — and **16 KiB** if `PARAM_UNK_000b` is >4 KiB (as the commit message's *"about 7 KiB of tables"* implies, since `5*32 + 8*8` is only 224 B). A 16 KiB page that already holds at least one 4 KiB table from the first list cannot hold another 16 KiB, and even at 12 KiB it spills whenever `last_size > 4 KiB`.
   - *Fix:* Check actual mapping counts before/after on real J414s and real T6041/M4 ADTs (not only a minimal fake ADT), verify they stay within `MAX_FWDATA` and the kernel's `SIO_T6030_WINDOWS_MAX`, and correct the commit message (don't claim it stays in the existing page or leaves protocol-10 Macs' mappings untouched if it can allocate an extra 16 KiB mapping).
3. **Low — Check whether `undo:` zeroes the reclaimed tail of `fwdata[num_fwdata - 1]`.**
   - *Evidence:* If `MERGE_SIO_FWDATA` merges `PARAM_UNK_000b` into `fwdata[num_fwdata - 1]` and a later `add_rule()` fails, `undo:` restores `fwdata[num_fwdata - 1].size = last_size`, and `mapping_fixup()` then rounds that mapping back up to `SZ_16K`. Lines 406–408 aren't shown in the diff; if they don't `memset` `[last_size, old_size)` back to 0, stale bytes remain inside a DART-mapped page. (Note also that any new `top_of_memory_alloc()` mapping is leaked on undo, which is fine for a bump allocator on an error path.)
   - *Fix:* If lines 406–408 don't already zero the reclaimed tail before resetting `.size = last_size`, add a `memset` there.

---

### 2. Commit B: validating `-v9` and fallback vs refusing DMA

- **Choosing `-v9` only when it validates:** Yes, that is right. It mirrors `-v10` and ensures a corrupt, wrong-sized, or unmapped `-v9` property cannot hand bogus IOVAs to the coprocessor.
- **Fallback to `"apple,sio-firmware-params"` vs refusing DMA:**
  - Under the **chicken-and-egg rule** (*"loader first, kernel falls back to today's behaviour without it"*), falling back to `"apple,sio-firmware-params"` is **strictly compliant** and carries **zero regression risk** for existing low-window protocol-9 Macs (which might have older loaders or different table counts/window layouts than `sio_v9_tables` / `sio_t6030_windows`).
  - The downside is that on J414s with an *old* loader and *new* kernel, it knowingly sends protocol-10 tables to a protocol-9 firmware and crashes it (relying on Commit A to keep sleep working).
  - If you ever want to prevent that crash cleanly while still obeying the rule for all working Macs: do **not** refuse whenever `apple,sio-firmware-params` fails `sio_v9_tables`; instead, refuse (`sio->tables_mismatch = true`, return `NULL`, and format `sio->protocol` in `sio_send_dt_params()`'s `dev_err`) **only** when `apple,sio-firmware-params` positively validates as `sio_t6030_tables` (the known-incompatible protocol-10 layout). Keeping the current fallback is also acceptable if you prefer minimal, strictly-identical old-loader behaviour; in that case, at least log a warning if `-v9` is present but invalid.

---

### 3. Loader: impact on existing Macs, shared-table copy, and undo

- **Does anything change for existing Macs?**
  - **Low-window Macs (`rules == copy_rules`):** Completely unchanged.
  - **High-window protocol-10 Macs (`rules == copy_rules_t6041`, e.g., M3/M4/T6041):** **Yes, three things change:**
    1. `apple,sio-firmware-params-v9` is now emitted in the FDT (ignored by kernels when `protocol == 10`).
    2. `add_rule()` now runs `copy_rules`'s `0x0b`/`0x22`/`0x1c` rules against their ADT (must be verified safe on real T6041/M4 ADTs).
    3. The three 4K-aligned allocations write into the tail of the last `fwdata` page and — whenever `last_size` + the 3 rounded allocations exceed 16 KiB — **add a new 16 KiB mapping to `siodata->fwdata[]`** (changing `apple,sio-firmware-data` / DART windows). The first parameter list (`apple,sio-firmware-params`) itself is unchanged.
- **Shared-table copy:** Correct *provided* (a) every entry in `siodata->fwparams` is a 2-`sio_fwparam` pair, and (b) `copy_rules` and `copy_rules_t6041` have identical rules outside `{PARAM_UNK_000b, PARAM_DMASHIM_DATA, PARAM_DEVICE_TYPE}`. Any rule in only one of those arrays is silently dropped from `fwparams_v9`.
- **Undo:** Correctly resets `num_fwdata`, `fwdata[num_fwdata - 1].size`, and `*nparams = 0`. Two minor caveats: verify lines 406–408 zero any merged tail in `fwdata[num_fwdata - 1].phys` before restoring `last_size`, and note `top_of_memory_alloc()` memory from any spilled mapping isn't freed on error (same as `add_v10_list`).

---

### 4. Commit A: remaining paths where crash guards or `rpm_stopped` could misfire

- **System suspend via `pm_runtime_force_suspend` / `pm_runtime_force_resume`:**
  - *Active at crash (`rpm_stopped == false`):* `pm_runtime_force_suspend` calls `sio_suspend()`, which skips the busy-channel check (good: a stuck in-flight channel on dead firmware won't block sleep), sets `rpm_stopped = true`, and returns 0. On resume, if `pm_runtime_force_resume` calls `sio_resume()`, `sio_resume()` clears `rpm_stopped = false` and returns 0 without restarting RTKit; if `pm_runtime_force_resume` leaves the device `RPM_SUSPENDED` (e.g. `usage_count == 0`), `rpm_stopped` stays `true`, matching the powered-off domain.
  - *Already runtime-suspended at system suspend (`rpm_stopped == true`):* `pm_runtime_force_suspend` and `pm_runtime_force_resume` are no-ops; `rpm_stopped` stays `true`.
  - *`sio_remove()` ordering:* `if (READ_ONCE(sio->removing)) return -EBUSY;` sits *before* `sio_crashed_driver_stopped()`, so `sio_suspend()` cannot set `rpm_stopped = true` while `sio_remove()` is running. When `rpm_stopped == true`, `sio_remove()` skips shutdown/mailbox-off; when `rpm_stopped == false`, the domain is powered on, so `apple_rtkit_shutdown()` fails cleanly with `-EINVAL` (retaining buffers) and `apple_rtkit_mailbox_off()` touches a powered mailbox.
- **`sio_suspend_late()`'s first check:**
  - For driver-stopped SIOs, `!pm_suspend_via_firmware()` returns 0 with no side effects, and on firmware sleep `if (sio_crashed_driver_stopped(sio)) return 0;` runs immediately before the busy-channel loop and leaves `sio->asleep` false (so `sio_resume_early()` will not try to restart it). Provided any earlier check in `sio_suspend_late()` is only an early-return guard (e.g. `rpm_stopped` / `tables_mismatch`), nothing misfires.
- **`sio_commit_stop()`:**
  - Safe: both `sio_rtk_crashed()` and `sio_crashed_driver_stopped()` gate on `!sio->hw->stop_at_commit && !sio->hw->commit_stop`, so commit-stopped SIOs are untouched. (Just make sure no SIO uses `sio_commit_stop` without setting one of those two `hw` flags, and add a `hw.commit_stop = true` test in Test 12 to lock it in.)

*Before merging, capture real-hardware evidence at the PR head for all three combinations (J414s with new loader + new kernel, J414s with old loader + new kernel, and a high-window protocol-10 Mac with the new loader).*
