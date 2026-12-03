# PR draft (not posted): aurora-silicon/linux

Branch: `fix/asahi-g14x-legacy-s2r` (local, ~/Work/src/linux-port), one commit `cda0ee6677e3` on aurora/main `a0e5cf151159`. Patch: `patches/linux-port/pr-g14x-legacy-s2r/`.

Title: `drm/asahi: idle the legacy GPU firmware for a firmware sleep`

---

**What:** On the legacy GPU backend (M2 Pro/Max G14X on the 13.5 firmware), `sleep_prepare()` has no handler and returns `-EBUSY` for every deep sleep, so with #4228 making deep the J414s default, a J414s on a 13.5 OS stub cannot suspend at all. This idles the legacy firmware through RTKit before the sleep and warm-restarts it after the wake. Related: #4207 (same refusal on T8103/T8112), #4245, #3336.
**Tested:** J414s M2 Pro, OS firmware 13.5 / system firmware 27.2, at cda0ee6677e3 on aurora/main a0e5cf151159, stock command line (no `apple_sleep.*`): 4/4 deep sleeps on the full desktop after audio playback (`boot object resumes 0 -> 4`), GPU firmware restarted warm each time, desktop, Wi-Fi, Bluetooth, NVMe and audio back. aurora/main alone on the same Mac: every deep sleep refused (`aurora 406400000.gpu: genpd_prepare returns -16`).
**Risk:** two-way door · M2 Pro/Max (and other G13/G14 legacy-backend Macs that reach deep sleep) on legacy GPU firmware; no change for 27.2 GPU firmware, M3 or G17.
**Not yet:** J416s/J474s and M2 Max; a long sleep (only 30-53 s sleeps here); M1 legacy (T8103/T600x) when their deep sleep is enabled.

<details><summary>Details</summary>

- `gpu.rs`: `GpuManager` gets `sleep_prepare()` (RTKit `idle()`, skipped if the firmware already crashed) and `sleep_complete(start_cpu)`: after a real firmware sleep (`pm_resume_via_firmware()`) RTKit `warm_restart()`, the ASC CPU started again, `boot()`, then `kick_firmware()`; after a sleep refused once the firmware was idled, RTKit `wake()`. A failed restart marks the firmware crashed. The trait defaults keep `-EBUSY` for any manager without them.
- `driver.rs`: `sleep_prepare` asks the legacy manager after the G17 one; when the sleep driver will only dry run (`apple_sleep_dry_run()`) the GPU keeps running. `sleep_complete` restarts it. Probe keeps the ASC control mapping (`regs::AscControl`) for the restart and starts the coprocessor through it.
- No firmware-version gate: the backend probe already picks the legacy manager; this fills in its sleep hooks.
</details>

<details><summary>Evidence</summary>

- Without (aurora/main a0e5cf151159): `PM: suspend entry (deep)`, `aurora 406400000.gpu: PM: device_prepare(): genpd_prepare returns -16`, `PM: Some devices failed to suspend`.
- With (cda0ee6677e3), per sleep: `s2r: GPU firmware idled for sleep`, `apple-sleep 28e080000.sleep-controller: back from sleep, boot object resumes N -> N+1`, `s2r: GPU firmware restarted warm (kick Ok(()))`. Walls 32/47/47/53 s for 30/45/45/45 s alarms (`rtcwake -d rtc1 -m mem`; on main rtc0 is macsmc-rtc, which has no wakeup).
- Remaining messages, same with and without: `PS prores: resync after sleep failed: -5`; Bluetooth `hci0: Opcode 0x0c24/0x0c01/0x0c1a failed: -110` once after the first wake.
- Logs: https://jjrpf.com/S2R/worklog (C95, C96).
</details>
