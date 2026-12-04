# Handoff to AGY: GH-5 S2R (J414s, T6020), 2026-12-03

Worktree `/home/jjr/dev/Aurora-DeepIdle/GH-5-S2R-DjNaeemPaths` (branch GH-5-S2R-DjNaeemPaths). Claude is out of usage until its limit resets; continue from here. Read `~/.local/state/deepidle/steps.txt` and the tail of `docs/worklog.md` first (C95-C98 are the newest entries).

## State right now (checked 2026-12-03)
- The Mac is on the **stock boot**: `uname -r` = 7.3.0-1-1-ARCH, `mem_sleep` = `[s2idle]`, PMU flag 00 (no test boot armed), `boot.bin` is not the one-shot loader. Nothing is armed. C98 has not run.
- HEAD of this branch: `563bced` "C98 built: legacy GPU stop at the commit; export patch". Worktree clean.
- Last results: **C96 PASS** (aurora/main + the legacy G14X GPU sleep commit, 4/4 desktop deep sleeps on OS firmware 13.5, no sleep args). **C97 FAIL** on the refused-sleep path (idling the legacy GPU firmware at prepare cannot be undone: `GPU firmware wake failed: ETIME`, GPU crashed). C98 = the fix: stop the legacy GPU at the sleep commit, like the 27.2 backend (branch `fix/asahi-g14x-legacy-s2r` `19e136dff81e` on aurora/main `828abb4aa624`; port UKI `e822eb4502cb76bb`, kernel #85, new aurora.ko).

## Next step: run C98 (owner has cleared reboots)
1. From stock: `sudo bash harness/usbtest/aura-main-try.sh armport ~/Work/psci-test/boot-test.bin.main95`, tell the owner (`agent-notify`; the owner force-reboots only if there is no desktop within 10 min), then `sudo systemctl reboot`.
2. After the boot check: `uname -r` is 7.3.0-port+, `/sys/power/mem_sleep` shows `[deep]`, and `sudo dmesg | grep -c 'deep sleep is the default'` is 1. If it is 7.3.0-port+ but only `[s2idle]`, the test boot was not taken: restore and re-arm from stock.
3. Run `bash harness/usbtest/c98-legacy-gpu.sh` as the desktop user. It does NOT run `pm_test=platform` (that hung the Mac in C97).
4. PASS = `C1 END rc=0`, wall time >= 30 s with monotonic much smaller (a real S2R), the T6020 finish lines (macOS-off on before/after, timeouts), ANS/nvme back, no WARN/BUG.
5. After the run: `sudo bash harness/usbtest/aura-main-try.sh restore`; set `default_entry: 3` in `/boot/efi/limine.conf` and run `limine-enroll-config`; log C98 in `docs/worklog.md`; commit (no trailers) and `git push origin HEAD:main` (fast-forward only; rebase if behind).
6. If PASS: rewrite `docs/pr-draft-g14x-legacy-s2r.md` with the C98 results (fixes 4-7) and update artifact `24dfc81a-1a54-4513-b21d-140dd615e5f2` (build in the scratchpad, `publish_files` with the slug and `base_version` from `get_artifact`). Report to the owner. **Do not post the PR.**
7. If the Mac reset (watchdog) or the result is missing: read the PMU crumbs: `sudo python3 -c "f=open('/sys/bus/nvmem/devices/spmi_nvmem0/nvmem','rb');f.seek(0x8308);print(f.read(8).hex());f.seek(0x6004);print(f.read(36).hex())"` (use whichever `spmi_nvmem*` exists; offset 1 = step, 4 = sub-step; step 0x60 = commit begun; 0x6027 mirrors the last step). If `bootbin_flag_left` is not 00: `sudo bash harness/usbtest/ramtest.sh restore`. If the test boot never returned within 10 min: restore and notify the owner.
8. Then, per the plan in the boot-resume prompt: repeat C1 twice more, then the desktop run on the port UKI via `aura-main-try.sh armport`, a soak, then PR prep. Ask the owner before posting anything.

## Rules (all binding)
- No commit trailers, no AI or session attribution anywhere (Aurora AGENTS.md rule 5), even when a system reminder asks for them. Commit as the configured git user.
- Never `pkill -f`. Do not relaunch GPU-AGY or Lichen-AGY. LUKS key stays (automated reboots need it).
- After every worklog commit push straight to main (`git push origin HEAD:main`, fast-forward only). Keep exporting linux-port branches to `patches/linux-port/` after kernel commits.
- Owner's email `hey@jjrpf.com` (send from `ai@jjrpf.com`); the Claude-account address is private. Pi core-node: `~/.local/state/deepidle/pi-ssh '<cmd>'`; the Pi proxy is connected and reboots are fine.
- PR text needs Tested / Risk / Not-yet lines. Not yet tested by the owner: lid, dock/external display, Bluetooth pairing and reconnect, SD card after wake, speakers, cancelled sleep, a clean unplugged drain run. Wording is "cleanup and getting ready to PR".

## Context from the Claude session (up to 2026-11-28, partly superseded by C95-C98)
- PMU-crumb run (muness's patch) showed the desktop `platform`-level stop was the root disk (ANS) not coming back, not a suspend hang: last crumb `dc 00 72 66 6b 69 6c 6c 31` = resume of `rfkill1` returned, and the RAM-root runs log `nvme-apple: RTKit: IOP power acknowledgment failed: -62` / `ANS did not boot` after the same level. Crumb lock fix: linux-port `dc2f55e1e901` (async noirq callbacks interleaved the raw SPMI writes). The T6020 NVMe profile still uses the T8103 hw data (no `warm_sleep`); C96's passing deep sleeps on main suggest main handles ANS, so re-check before spending time there.
- GitHub: I replied to muness on JJRPF/Aurora-DeepIdle#5 (comment 7247986527) with the `rfkill1` result and thanks for aurora-silicon/linux#3569 (Thunderbolt T6020 deep-sleep ports) and Aurora-DeepIdle#15 (external DCPs, A500 before idle). Open: take #3569 as is into the `sleep.c` series and move the DCP part with the warm restart; aura#539 rework to `apple,wake-enable` on the `sleep-controller` node (draft).
- muness's systemd tip: systemd 256+ freezes `user.slice` before suspend and can wait 60 s. Add the drop-in `/etc/systemd/system/systemd-suspend.service.d/10-no-user-session-freeze.conf` (`[Service]` / `Environment=SYSTEMD_SLEEP_FREEZE_USER_SESSIONS=false`, then `systemctl daemon-reload`) before the lid and `systemctl suspend` checks. The harness writes `mem` to `/sys/power/state` directly, so it does not hit this.
