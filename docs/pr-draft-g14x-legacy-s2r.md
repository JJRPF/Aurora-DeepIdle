# PR draft (not posted): aurora-silicon/linux

Branch: `fix/asahi-g14x-legacy-s2r` (local, ~/Work/src/linux-port), one commit `19e136dff81e` on aurora/main `828abb4aa624` (merges cleanly onto `56a577e83350`, 2026-12-04). Patch: `patches/linux-port/pr-g14x-legacy-s2r/`.

Title: `drm/asahi: stop the legacy GPU firmware at the sleep commit`

---

**What:** A J414s installed today gets the macOS 13.5 stub: aurora-installer offers every model 13.5 and has no j414s in its 27.2 list. With that stub the GPU runs the legacy backend, whose `sleep_prepare()` refuses every deep sleep (`-EBUSY`). Since #4228 makes deep the J414s default, every suspend on a stock J414s install fails and the Mac stays awake. Neither #4245's veto (only Thunderbolt registers one) nor the PCIe-C fallback in `30eef1aaf6a8` catches a refusal from a device's prepare. This gives the legacy backend the steps the 27.2 backend already takes: let running work retire, have the sleep driver stop the firmware at its commit, and warm-restart it after the wake.
**Tested:** J414s M2 Pro, OS firmware 13.5 / system firmware 27.2, at `19e136dff81e` on aurora/main `828abb4aa624`, stock command line (no `apple_sleep.*`): 8/8 deep sleeps on the full desktop (`boot object resumes 0 -> 8`), 3 of them with two GPU clients drawing (both still running after each wake). One sleep refused before the commit (`pm_test=devices`) left the firmware running, with no GPU error. Afterwards: 10 CPUs, Wi-Fi, Bluetooth and audio back; `suspend_stats` success 9, fail 0. aurora/main without this commit on the same Mac refused its deep sleep at the GPU (`genpd_prepare returns -16`); the code refuses unconditionally on this backend.
**Risk:** two-way door · every Mac whose GPU runs the legacy backend (G13/G14 on firmware older than 27.2) once it reaches a deep sleep; today that is the J414s on the 13.5 stub. No change to s2idle or to the 27.2, M3, G15, G16, G17 or M5 backends.
**Not yet:** J416s/J474s and M2 Max; M1-family legacy (T8103/T600x) once their deep sleep is enabled; sleeps longer than 53 s; a refusal after the commit (the restart path is shared with a real wake, but no test reaches it); `pm_test=platform`, which hung this Mac with the earlier version of this change after the GPU had already failed.

<details><summary>Details</summary>

- `gpu.rs`, `sleep_prepare()`: needs the sleep driver's commit to stop coprocessors (`apple_sleep_commit_stops_coprocs()`), else `-EBUSY` as before. Waits up to 1 s for the firmware's pending-submission count to reach 0, else `-EBUSY`. Then registers a commit-time stop (`apple_sleep_coproc_register_first()`). The firmware keeps running until the commit, after every refusal, so a refused sleep has nothing to undo.
- The stop runs at the commit with interrupts off: `apple_rtkit_sleep_idle_polled()`, the mailbox's receive off, ASC `CPU_CONTROL` run bit cleared, as in `g14_v27_2_commit_stop`.
- `suspend_noirq`: refuses (`-EBUSY`) if work started after the prepare, holds the GPU power domain for the commit (`asahi_sleep_pd_suspend_noirq_hold`), and from then on nothing is sent to the firmware until `sleep_complete()`.
- `sleep_complete()`: unregisters the stop. A firmware that was stopped gets a warm RTKit restart, its coprocessor started again, a boot and a kick; a failed restart marks the GPU crashed. A sleep refused before the commit leaves it alone.
- `driver.rs`: the legacy branch of `sleep_prepare` passes the ASC control register; a dry run (`apple_sleep_dry_run()`) leaves the legacy GPU running. The G17 and other backends' branches are unchanged. Probe keeps the ASC mapping (`regs::AscControl`) and starts the coprocessor through it; `Resources::start_cpu()` is gone.
- No firmware-version gate: the backend probe already picks the legacy manager.
- Overlap: #4207 keeps s2idle the default on T8103/T8112 with GPU firmware below 27, and edits the same `None => EBUSY` arm of `driver.rs`, so whichever lands second needs a small rebase. With this in, its GPU rule is no longer needed for the GPU's sake; its DCP below 14 rule is separate.
</details>

<details><summary>Evidence</summary>

- Without (aurora/main `a0e5cf151159`, one deep attempt): `PM: suspend entry (deep)`, `aurora 406400000.gpu: PM: device_prepare(): genpd_prepare returns -16`, `PM: Some devices failed to suspend`.
- With (`19e136dff81e`), per sleep: `s2r: GPU firmware stops at the sleep commit`, `apple-sleep 28e080000.sleep-controller: back from sleep, boot object resumes N -> N+1`, `s2r: GPU firmware restarted warm (real true, idle ~2.7 ms, kick Ok(()))`. Walls 38/47/53/47 s idle (30/45/45/45 s alarms), 38/32/32 s under load, 32 s after the refusal (`rtcwake -d rtc1 -m mem`; on main rtc0 is macsmc-rtc, which has no wakeup).
- Refused before the commit (`pm_test=devices`): `s2r: sleep refused before the commit; GPU firmware kept running`.
- An earlier version idled the firmware at prepare and woke it after a refusal; that wake timed out (`RTKit: IOP power acknowledgment failed: -62`) and lost the GPU. This version doesn't idle before the commit.
- Other messages, not from the GPU: `PS prores: resync after sleep failed: -5` per wake; Bluetooth `hci0: Opcode 0x0c24/0x0c01/0x0c1a failed: -110` after alternate wakes and `0x0c24 failed: -112` at the next suspend entry (the `-112` also appears without this commit).
- Logs: https://jjrpf.com/S2R/worklog (C95, C97, C98).
</details>
