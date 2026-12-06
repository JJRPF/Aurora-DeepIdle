Title: dmaengine: apple-sio: don't let a crashed SIO hold up system sleep

**What:** Once a SIO firmware that only its driver stops has crashed, every system sleep is refused until the next boot. A crashed firmware runs nothing and moves no data, but runtime and system suspend still ask it to idle, the message can't be sent, and `sio_suspend()` fails the whole suspend:

```
apple-sio 39bc00000.sio: RTKit: Device is crashed, cannot send message
apple-sio 39bc00000.sio: firmware did not stop for runtime suspend: -22
apple-sio 39bc00000.sio: PM: dpm_run_callback(): sio_system_suspend [apple_sio] returns -22
```

On a J414s (T6020, 13.5 OS stub, 27.2 system firmware) the SIO crashes at the first HDMI audio stream (the table layout, fixed by aurora-silicon/aura#<AURA> and #<V9>), so playing anything over HDMI ends system sleep for that boot.

For a SIO the sleep's commit does not stop (neither `stop_at_commit` nor `commit_stop`, so today the generic M1/M2 SIO):
- the crash callback closes admission (`rtk_unavailable`): new configurations fail with `-EIO`, queued work is never published;
- `sio_suspend()` and `sio_suspend_late()` skip the stop; a crashed runtime suspend is recorded in `rpm_stopped`, so `sio_remove()` doesn't reach for the mailbox with the domain down;
- `sio_resume()` doesn't try to restart it.

A SIO the commit stops (T6030, T6041, T8140, T6050) is left exactly as it is: its crash is the commit's to handle, and nothing here was tried on one. Nothing restarts a crashed SIO, so it stays down until the next boot, as now, but no longer holds the system up.

**Tested:**
- J414s at <HEAD>, stock command line: SIO crashed on purpose with an HDMI stream, then <RESULTS>. Before the fix on the same Mac: `pm_test=devices` refused by `sio_system_suspend` `-22`.
- Same Mac, same boot, healthy SIO, internal panel: deep sleep and a sleep refused at `pm_test=devices` both OK (`suspend_stats` 2/0).
- Host tests in a clean tree: `--only sio` 82/82 (new cases in `sio-rpm-issue-tests`: crash with a busy channel, queued work refused, remove without the mailbox, commit-stopped SIOs unchanged; six mutations, all killed; main fails the new case); `--only sleep` 68/72, the 4 being `t8112-j473-sleep-dt-tests`, which needs `fdtget` (not installed here). `LLVM=1 W=1` clean.

**Risk:** two-way door · only a SIO that its driver stops and whose firmware has crashed: every new check needs both. Healthy SIOs and commit-stopped SIOs take the same paths as before.

**Not yet:** restarting a crashed SIO.
