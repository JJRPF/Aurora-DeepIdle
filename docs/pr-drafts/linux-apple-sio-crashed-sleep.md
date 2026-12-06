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
