## Verdicts

- **Draft 1 (aura loader — Design A): Rework (switch to Design B).** Design A violates the hard "no model gating" rule when a clean, protocol-driven alternative exists (Design B, mirroring `e6d3b082`), speculatively changes tables for an untested configuration (T6020 on 27.2 OS stub), and relies on a false analogy with `T6030`.
- **Draft 2 (kernel `apple-sio`): OK with changes.** The core `sio_rtk_crashed()` + `sio_suspend()` + `sio_resume()` guards are sound for healthy SIOs and non-commit SoCs, but the untested `apple_sleep_coproc_set_quiesced()` path in `sio_suspend_late()` violates the sleep-commit / `apple_sleep_coproc_crashed()` contract on `commit_no_cpu_down` SoCs, and there are concrete test and state-invariant gaps to close.

---

## Findings (Ranked by Severity)

### Critical

#### 1. [Draft 2] Calling `apple_sleep_coproc_set_quiesced()` on a crashed commit-stopped SIO is unsound and untested
- **Evidence:**
  - `apple_sleep_coproc_set_quiesced()` sets `c->ready = true; c->stopped = true; c->stop_ret = 0; c->wake_err = 0;` — telling `apple_sleep` the coproc is cleanly stopped.
  - `apple_sleep_coproc_crashed()` immediately returns when `apple_sleep_coproc_find(dev)` is non-NULL (`if (!apple_sleep || apple_sleep_coproc_find(dev)) return;`), meaning **commit-registered coprocs do NOT trip `sleep_slp_ddr_crashed = true`** (do not force the deep sleep path).
  - On `commit_no_cpu_down` SoCs (T6030/T6041 class), runtime suspend is disabled (`!sio_can_runtime_suspend()`, see test 10), so when SIO crashes, its ASC CPU is still powered and unhalted (neither `apple_rtkit_sleep_stop()`, `sio_halt_cpu()`, nor `apple_rtkit_hold_rx()` has run).
  - Draft 2's `sio_suspend_late()` skips `device_set_wakeup_path(dev)` (allowing genpd to power off a `commit_no_cpu_down` domain outside the commit) while simultaneously telling `apple_sleep` the coproc is cleanly stopped (`set_quiesced`), without forcing deep sleep.
  - This path is tested on **neither** hardware (PR admits it was checked "only by reading `apple_sleep_coproc_set_quiesced()`") **nor** `sio-rpm-issue-tests` (`sio_suspend_late` is not in `FUNCTIONS`), violating the Evidence rule and risking turning a safe `-22` sleep refusal into a hard SoC hang on T6030/T6041.
- **Concrete fix:**
  - Audit `apple_sleep`'s commit, wake, and SLP_DDR code to verify what a crashed commit-registered coproc actually requires (almost certainly forcing the deep path — e.g. updating `apple_sleep_coproc_crashed()` so crashed commit-registered coprocs still set `sleep_slp_ddr_crashed` — and checking whether `commit_no_cpu_down` needs `device_set_wakeup_path(dev)` or `sio_halt_cpu()`).
  - If you cannot verify that on T6030/T6041 hardware before landing this PR, **do not** mark a crashed `commit_registered`/`commit_stop` SIO as quiesced here — keep those untested SoCs refusing sleep cleanly (or leave them out of the early return) until verified, and add `sio_suspend_late` coverage to `sio-rpm-issue-tests`.

#### 2. [Draft 1] Design A violates the "no model gating" rule and speculatively risks T6020 on the 27.2 OS stub
- **Evidence:**
  - Project rule: *"no chip/SoC/board/firmware-version gates unless truly unavoidable; decide from what the machine reports... If a gate is unavoidable, the commit message says why and uses the narrowest property."*
  - Design A adds an 8-chip `sio_m1_m2()` `switch (chip_id)`, reintroducing the exact chip-list maintenance treadmill `9fd0d63e` just removed (and missing M3-family chips if any ever hit the same pattern).
  - **False justification:** Draft 1 claims a chip gate is unavoidable and cites `T6030` as precedent. That analogy fails: `T6030` reports **protocol 10** (the same protocol as `T6041`, so the OS cannot distinguish them by protocol), whereas J414s on 13.5 reports **protocol 9** (distinct from `T6041`'s protocol 10 — the exact situation `e6d3b082` solved without a gate by emitting two lists and letting the OS choose by reported protocol).
  - **Untested regression risk on T6020 + 27.2 OS stub:** On `main` today, T6020 running the 27.2 OS stub (high window, protocol 10) receives `copy_rules_t6041` (no `PARAM_UNK_000b`, `.irq_present = true`). Design A silently switches it (and any other high-remap M1/M2 on 27.2) to `copy_rules_v10` (loader-supplied `0x1b80` `PARAM_UNK_000b`, `.irq_present = false`) without ever testing it. If T6020's 27.2 high-window firmware expects key `0x0b` from the OS driver as an entry count (like `copy_rules_t6041`), Design A breaks it.
- **Concrete fix:** Drop Design A and implement **Design B** (two PRs in chicken-and-egg order: aura first, Linux second), subject to the Design B traps in Finding #3 below.

---

### High

#### 3. [Loader — Design B] Three non-obvious traps to avoid when implementing Design B
Design B is the right architecture under the rules (no chip gate; protocol-10 high-window Macs — M4/M5 and T6020/27.2 — keep their exact existing `apple,sio-firmware-params` bytes and IOVAs), **but** a naive copy of `add_v10_list()` will break it:
1. **Missing `PARAM_UNK_000b` in `add_v9_list()`:** Unlike `copy_rules` vs `copy_rules_v10`, `copy_rules_t6041` **omits** `PARAM_UNK_000b` (`0x1b80` bytes), whereas `copy_rules` (protocol 9) **requires** it. `add_v9_list()` must build `PARAM_UNK_000b`, `PARAM_DMASHIM_DATA`, and `PARAM_DEVICE_TYPE` (sharing `PARAM_TUNABLES`, `PARAM_PANIC_BUFFER`, `PARAM_UNK_030d`, and `PARAM_MAP_RANGE` from `siodata->fwparams`), and the kernel's `-v9` validator must verify key `0x0b` (`0x1b80`) in addition to shims (`5 * 32 = 0xa0`) and device types (`8 * 8 = 0x40`).
2. **Future protocol 11+ bug in `sio_dt_params_name()`:** On `main`, `sio_dt_params_name()` checks `if (sio->protocol != 10)`. In Design B, the kernel **must** select `apple,sio-firmware-params-v9` only for `sio->protocol == 9` (or `<= 9`), **not** `!= 10` — otherwise a future protocol-11 high-window SoC would be handed protocol-9 tables.
3. **Verifying M4-class Macs aren't broken by Design B:**
   - Because `copy_rules_t6041` runs first, every existing table's IOVA and contents are byte-identical on M4/M5, and M4/M5 (protocol 10) ignores `-v9`.
   - `add_v9_list()` appends ~7.2 KiB (`0x1b80 + 0xa0 + 0x40`, ~1 extra 16 KiB page) to the end of `fwdata`. You still need to verify: (a) `MAX_FWDATA` / `MAX_FWPARAMS` headroom and non-fatal `undo` rollback on failure, (b) no fixed IOVA ceiling in the SIO DART/kernel right past `segments_end`, (c) Stage 1 size (`_file_vital_end`, as `e6d3b082` checked), and (d) exporting `apple,sio-firmware-params-v9` in the DT fixup path.
   - Follow the chicken-and-egg rule: land the aura PR first, then the Linux PR with fallback to `"apple,sio-firmware-params"` when `-v9` is absent or invalid.

#### 4. [Draft 2] Potential crash-vs-PM state inconsistencies (`rpm_stopped == false` while `RPM_SUSPENDED`, and already-configured / in-flight channels)
- **Evidence:**
  1. **Healthy SIO check:** For a healthy SIO, none of the four hunks execute (`apple_rtkit_is_crashed()` is `false`, `sio_rtk_crashed()` never runs) — **no regression risk for healthy SIOs** (assuming `sio->rtk` is always non-NULL whenever PM callbacks can run, which matches existing `sio_suspend_late()`).
  2. **`rpm_stopped` vs `RPM_SUSPENDED` mismatch:** When a crashed SIO runtime-suspends, `sio_suspend()` returns `0` without setting `sio->rpm_stopped = true`, so genpd powers down the SIO domain while `sio->rpm_stopped` remains `false`. Any caller that uses `sio->rpm_stopped` to decide whether MMIO/firmware is powered (notably `sio_remove()`, which calls `apple_rtkit_shutdown()` / `apple_rtkit_mailbox_off()` per `sio-rpm-issue-tests.py`) must be checked to ensure it won't touch a powered-off register block (external abort) or hang.
  3. **Already-configured channels & in-flight transfers:**
     - `sio_rtk_crashed()` only sets `sio->rtk_unavailable = true`. It does not fail/wake in-flight tag completions or active DMA transfers. If a crash happens mid-stream (rather than at `CONFIGURE`), check whether `sio_terminate_all()` or pending DMA/RTKit waits can wedge a task in uninterruptible sleep (`D` state), which would still block the suspend freezer.
     - Test 11 explicitly clears `ch->configured = false` before asserting `sio_device_config() == -EIO`, which leaves untested whether submitting work (`sio_issue_pending()` / `tx_submit`) on an **already-configured** channel is actually rejected after a crash.
- **Concrete fix:**
  - Verify `sio_remove()`, `sio_issue_pending()`, and `sio_terminate_all()` under the post-crash state (`rtk_unavailable == true`, `apple_rtkit_is_crashed() == true`, `rpm_stopped == false`, `RPM_SUSPENDED`) and fix any path that accesses powered-off MMIO or admits/hangs on already-configured channels.

---

### Medium

#### 5. [Draft 2] `sio-rpm-issue-tests` leaves three important behaviors uncovered
- **Evidence:**
  1. `sio_suspend_late` is not in `FUNCTIONS` in `tools/asahi/sio-rpm-issue-tests.py` — **zero** test coverage and **zero** mutations for the entire `sio_suspend_late()` hunk.
  2. Test 11 crashes while the channel is **not busy** (`sio_chan_busy() == false`). Moving `if (apple_rtkit_is_crashed(sio->rtk)) return 0;` *below* the `sio_chan_busy()` loop in `sio_suspend()` would still pass Test 11, even though a mid-transfer crash leaves `sio_chan_busy()` stuck true.
  3. Test 11 manually sets `ch->configured = false` before calling `sio_device_config()`, skipping the already-configured submission path (`sio_issue_pending()`).
- **Concrete fix:**
  - Add a test case (or extend test 11) where a channel is **busy** when the crash happens and assert `sio_suspend()` still succeeds.
  - Test submitting work on an already-configured channel after a crash (don't only test `ch->configured = false` + `sio_device_config`).
  - Add `sio_suspend_late` to `FUNCTIONS` with scenarios + mutations covering whatever late-suspend behavior you keep.

#### 6. [Draft 2] Minor ordering/race edge cases in `sio_suspend_late()`
- **Evidence:**
  - In `sio_suspend_late()`, `if (apple_rtkit_is_crashed(sio->rtk))` is placed **after** `if (!pm_suspend_via_firmware())`. During s2idle on a `stop_at_commit` SoC, a crashed SIO hits `!pm_suspend_via_firmware()` first and needlessly calls `device_set_wakeup_path(dev)` (keeping its power domain awake during s2idle).
  - TOCTOU: if firmware crashes *during* `apple_rtkit_sleep_stop()`, `sio_suspend_late()` calls `apple_rtkit_sleep_return()` on an already-crashed RTKit and fails that suspend attempt (next attempt succeeds). Acceptable if rare, but checking `apple_rtkit_is_crashed()` before `apple_rtkit_sleep_return()` avoids a bogus recovery attempt.
- **Concrete fix:** Move the `apple_rtkit_is_crashed()` handling above `if (!pm_suspend_via_firmware())` (if s2idle doesn't need `set_quiesced`, guard `set_quiesced` with `pm_suspend_via_firmware()`), and skip `apple_rtkit_sleep_return()` if RTKit just crashed.

#### 7. [Draft 1 & Draft 2] PR text overclaims, typos, missing caveats, and rule violations
- **Draft 1 PR text / commit message:**
  - **Evidence rule violation if not updated:** Testing on `193dcca3 + this commit` instead of the actual PR head will be rejected unless `193dcca3` *is* the PR base; re-test at PR head and fill in `<RESULTS>` and `#<LINUX>`.
  - **Overclaims:**
    - *"the layout follows the firmware, which follows the chip"* — directly contradicted by `e6d3b082`, which showed M2 (T8112) takes two different layouts depending on firmware protocol (9 vs 10).
    - *"T6030 is already chosen by chip for the same reason"* — false (T6030 is protocol 10 vs protocol 10; J414s/13.5 is protocol 9 vs protocol 10).
    - *"Risk: ... Low-window M1/M2, T6030 and the high-window M4/M5 chips get the same tables as before"* — omits the untested **high-window M1/M2 on 27.x OS stub (protocol 10)**, whose tables Design A actively changes.
    - *"FAR = x08 0xffffffff00004000 + x10 0x25014, an address computed from the misread shim table"* — unless verified via firmware disassembly, soften to "consistent with misreading the 36-byte shim records as 32-byte records" (same for "in the shim registers" in the commit message).
  - **Missing check:** Report Stage 1 `_file_vital_end` and `sio.o` size delta (matching `e6d3b082`).
- **Draft 2 PR text / commit message:**
  - **Typo in `Tested:`:** *"refused (`pm_test=devices`) and deep sleep both passed"* — stray word `"refused"`. Lead with the PR-head run once `<HEAD>`, `<RESULTS>`, `<N>/<N>`, `<main>`, and `#<AURA>` are filled in.
  - **Overclaim on commit-stopped Macs:** Describing `set_quiesced` as *"as an already stopped one is"* equates an unhalted crashed ASC with a cleanly stopped one, and calling Risk a low-risk two-way door understates the risk of a hard sleep hang on untested T6030/T6041 Macs.
  - **Unclear claim:** *"`pw-play` exited instead of hanging"* — clarify whether that's on a subsequent `pw-play` invocation (failing fast with `-EIO` due to `rtk_unavailable`) or the crashing invocation itself.
  - **Slightly inaccurate code comment:** In `sio_rtk_crashed()`, `/* Nothing restarts it: admit no more work, and let sleep skip it. */` above `WRITE_ONCE(sio->rtk_unavailable, true);` is misleading — `rtk_unavailable` closes admission (and actually causes `sio_resume()` to enter recovery unless guarded); `apple_rtkit_is_crashed()` is what makes sleep skip it.

---

### Low

#### 8. [Draft 1] `sio_m1_m2()` orphans `sio_iova_base()`'s doc comment
- **Evidence:** In Draft 1's diff (`src/sio.c`), `sio_m1_m2()` and its comment are inserted directly between `sio_iova_base()`'s existing block comment (`Where the tables go in the SIO's address space...`) and `static int sio_iova_base(...)`, detaching the doc comment from its function.
- **Concrete fix:** Moot if switching to Design B; otherwise move `sio_m1_m2()` above `sio_iova_base()`'s comment block.

#### 9. [Draft 2] Global `-Wno-unused-parameter` in `sio-rpm-issue-tests.py`
- **Evidence:** Added globally to the test build flags solely because `sio_rtk_crashed()` ignores `crashlog` and `crashlog_size`.
- **Concrete fix:** Acceptable (kernel builds don't enable `-Wunused-parameter`), though worth double-checking it doesn't mask a real typo in the test harness stubs.

---

## Summary Recommendation

1. **Loader:** Replace Design A with **Design B** (`apple,sio-firmware-params-v9` emitted on high-window SIOs, including `PARAM_UNK_000b`), land the aura PR first with Stage 1 size check and J414s PR-head verification, then land the Linux PR matching `sio->protocol == 9` (not `!= 10`) with validation of `0x0b` + shims + device types and fallback to `apple,sio-firmware-params`.
2. **Kernel (Draft 2):** Resolve the `sio_suspend_late()` `set_quiesced` / `apple_sleep_coproc_crashed()` / `commit_no_cpu_down` issue (don't ship an unverified `set_quiesced` on crashed commit-stopped Macs), audit `sio_remove()` / `sio_issue_pending()` / `sio_terminate_all()` post-crash, add busy-channel + already-configured + `sio_suspend_late` test coverage, fix the comment/PR text typos, and run hardware verification at PR head.
