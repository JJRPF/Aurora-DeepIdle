# Handoff: Claude -> Neon (GH-5, T6020 S2R), 2026-11-30

You are taking over the T6020 (M2 Pro, J414s) deep sleep work for GH-5 (JJRPF/Aurora-DeepIdle #5) from Claude. Past entries: https://jjrpf.com/S2R/worklog/llms.txt (full worklog, agent version); read the relevant entries there when you need history. The newest entries are at the end of `docs/worklog.md` in this repo.

## Where things are
- Research repo worktree: `~/dev/Aurora-DeepIdle/GH-5-S2R-DjNaeemPaths` (push straight to main: `git pull -q --rebase origin main && git push -q origin HEAD:main`).
- Kernel tree: `~/Work/src/linux-port`, branch `c36` checked out (tip `33dfee0ed9ca`). `gh5/port-step2` (tip `0dd1724559e8`) is the clean port, also checked out in `~/Work/src/linux-port-step2`. Every branch is exported as a `git am` series in `patches/linux-port/` (README lists bases and tips).
- **Route: the Linux sleep driver** (`apple_sleep.deep=1`, the kernel's own T6020 commit). Upstream asked for it. The PSCI/Aura 130 route (B27/B28 wake) is a reference only; never propose it for the PR.
- **Status: paused by the owner.** Nothing armed (PMU flag 00). C36 was never run. The boot-resume prompt `~/.local/state/deepidle/prompt-claude.txt` says PAUSED; update it when you resume.

## The new lead (from DJ's M3 Pro / T6030 write-up)
DJ (GitHub DjDeveloperr; not Naeem Malik) hit our exact stall: engine starts, WD2 resets ~60 s after the commit. He fixed it only by bringing **every** PMGR power word at the commit to macOS parity in both directions in one image (51 words), verifying 0 mismatches at the commit, then bisecting. Our gap (worklog entry "what DJ's T6030 write-up changes for us"):
- C20 enforced one direction only (every macOS-off word is off). Words **off here but 0xff on macOS** were never raised: GPIO, PMGR_SOC_OCLA, AFNC1_IOA, AFNC1_LS, AFNC1_LW1 (C13; possibly more).
- `t6020_compare_macos()` (`drivers/soc/apple/sleep-t6020.h` ~577) writes the mismatch count to PMU scratch 0x600f, which is the kernel's shutdown-flag nvmem cell: collision, so the count was garbage. It also records only 6 mismatches.
- The macOS table is already in the kernel: `t6020_macos_ps[]` (374 words, `sleep-t6020-tables.h` ~608) and `t6020_macos_off[]`. Also `docs/hv-macos-state-at-commit-20261112.txt`.

## Next steps, in order
1. **C41 parity dump:** at the commit (in `t6020_pre_commit`, before the timer) record every one of the 374 words whose low byte differs from macOS, both directions, to a non-colliding PMU scratch range (check the worklog's scratch map; 0x6004, 0x6010, 0x600f, 0x601d..0x6027, 0x603e..0x6040+ are taken) or to memory persisted for the post-wake read. Clear the range before each run.
2. **C42 full parity:** raise every word macOS has on that we leave off (parents first; keep `ps_gpio` on before any GPIO write), together with the existing lowering, in one image. Confirm 0 mismatches at the commit.
3. **Long-alarm control** (alarm >= commit + 240 s) to separate a real stage-1 pass (no WD2, PMU stage advances) from a stall.
4. Then the older queue if still needed: C36 (core-point dump vs B28 `psd.txt`), B30/B31 (isolate B29's culprit: B15 macsmc / B16 pmp.rs / B23 NCO), C37 (replay_mem off), C38 (dump after commit_begin), C39 (Aura's SEP step, no PCIe RC / lower_macos_off), C40 (commit-tail parity). Neon's own review: `docs/neon-review-driver-route-2026-11-30.md`.
5. Wake side, later (DJ's blockers 4-7): write resume state uncached (`ioremap_np`; `DC CVADP` does not get past the SLC), drain the SLC before the commit and re-enable first in `.wake`, undo our PS lowering early in `.wake` before noirq resume, restore gated clocks before PHY domains.

## How to run a test
- Build: `make LLVM=1 -j10 Image modules`; `sudo -n make LLVM=1 modules_install INSTALL_MOD_STRIP=1`; `sudo -n env MODS="7.3.0-port+ 7.3.0-s2r73+" bash harness/usbtest/build-root.sh pack`; `sudo -n bash harness/usbtest/build-uki.sh <Image> <kver> <out.efi> "apple_sleep.deep=1 pm_crumb=1 no_console_suspend log_buf_len=8M ps_dump=1"`; `sudo -n cp <out.efi> /home/jjr/Work/deepidle-usbtest/deeptest.efi`.
- Arm and reboot: `sudo -n bash harness/usbtest/ramtest.sh harness/usbtest/boot-test.bin.port5 harness/usbtest/jobs/<job>` (refuses below 50% battery). Copy an existing job dir (`c36-core`, `c37-parity`) for new runs.
- Before arming: write `==== <run> armed ====` to the Pi log: `~/.local/state/deepidle/pi-ssh 'echo "==== C41 armed ====" >> ~/deepidle/s2rlog/log.txt'`.
- After boot: newest `/var/lib/deepidle/usbtest/results` summary; if `bootbin_flag_left` != 00 run `sudo bash harness/usbtest/ramtest.sh restore`. Postwake data under `/boot/deeptest/postwake/`. Pi logs: `~/deepidle/s2rlog/log.txt` (pushes) and `kmsg.txt` (netconsole; loses lines while Wi-Fi is down).
- PMU scratch meanings: 0x6004 = 0x50 wake record, 0x16 Aura commit then WD2 reset, 0x51 panic; 0x601e = c2 on good wakes.

## Rules
- Commit and push the research repo after every step; after every kernel commit re-export `patches/linux-port/` and push. **No AI/session trailers** in any commit.
- Log each run in `docs/worklog.md` (result, numbers, what it rules out) and keep line 2 of the boot-resume prompt file current.
- Never `pkill -f`. Reboots for tests are fine. Before each reboot, tell the owner what to look for and when to force a reboot.
- Routine notes: `tools/s2r-log-notify`; owner-must-act only: `agent-notify send`. Never print the ntfy topic.
- Don't post on GitHub/upstream (#5, #3336, aurora-silicon PRs) without the owner's OK. Upstream PRs: the owner's name, `Tested:`/`Risk:` lines, `Assisted-by`, no AI trailers.
- When blocked on one step, do another instead of stopping.
