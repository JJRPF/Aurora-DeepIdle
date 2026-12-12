# Downstreaming J414s deep sleep to Omarchy (plan, 2026-12-04)

Nothing here has been posted. Every PR or issue below waits for the owner's OK.

## How code reaches Omarchy (checked 2026-12-04)

Nothing flows down automatically. Omarchy builds its packages from its own forks, by hand:

| Package | Source repo | What it is |
|---|---|---|
| `linux-aurora` 7.3.0.aurora7 | omacom/linux-aurora `carry/aurora-7.3.0-7` | aurora-silicon/linux main frozen at `4a42f3105002` (Nov 28), plus 176 cherry-picked commits |
| `aura` 1.0.0b18.r20261203-2 | omacom/m1n1 `carry/edgeB5-7.3` @ `bddf454` | aurora-silicon/aura tag `v1.0.0b18`, plus six carried aura PRs, recorded in `carry.toml` on `integration/aurora-7.3` |
| `uboot-aurora` aurora12 | omacom/omarchy-pkgs pkgbuild | |

- **Kernel.** Every `carry/aurora-7.3.0-N` branch (-3 through -7) keeps the same Nov 28 base. New work arrives only as commits cherry-picked onto it.
  - Example: `0086a6a5bb02` (Dmitrii Semenenko, co-signed by Marcelo Alcantara, Dec 4) is a "T8103-only backport of aurora-silicon/linux#4207 … onto carry/aurora-7.3.0-6". It was driven by omacom/linux-aurora#567.
  - omacom PRs target `integration/aurora`, whose last merge was Nov 29.
- **Aura.** Maintainers sync to an aurora-silicon/aura release tag and carry chosen aura PRs on top.
  - The PR to copy is omacom/m1n1#52 (maralcbr): "sync to v1.0.0b18 and carry aurora-silicon/aura#671". It updates `carry.toml` (`[upstream].intake`, plus retired and recorded carries).
- **Neo (T8140) sleep precedent.** It went upstream first, into aurora-silicon/linux main: #1658, #1715, #1717, #1839, #2469, #2656, all merged Nov 12–21.
  - Omarchy got it for free when it cut the Nov 28 base. There were no separate downstream PRs.

## Where Omarchy stands for J414s today

- **Kernel (carry-7): deep sleep isn't the default on J414s.** It has none of #4228 (the J414s `apple,sleep-tested` DT), #4245, #3763 or #4219, and #4313 is still open upstream.
  - Users get s2idle, so nothing is broken by default.
  - Choosing deep sleep anyway (`mem_sleep_default=deep`) fails at the legacy GPU (`-EBUSY`) on the 13.5 stub.
- **Aura: b18 lacks aura#639**, the T6020 S2R wake path (merged upstream as `fd171828` on Dec 2).
  - `git apply --check` of `ae08762a` on `bddf454` applies cleanly in the forward direction, and the reverse check fails.
  - Even the upstream `v1.0.0b19` tag doesn't contain it.
  - Proof on this Mac: C103 (Omarchy b18 + main DTBs + kernel #87) reset on the first deep sleep. C104 (aura main) passed 8/8.
- **Effect:** the day Omarchy picks up #4228 (or rebases past Dec 3), J414s deep sleep becomes the default. Without #4313 every suspend then fails. With #4313 but without #639 the Mac resets on wake. Both have to land together.

## Plan (manual downstream, in order)

1. **Aura #639 into omacom/m1n1. This is needed now and blocks everything else.**
   - Follow the format of PR #52: add aurora-silicon/aura#639 (`fd171828`, head `ae08762a`) to `carry.toml` on `integration/aurora-7.3`.
   - Cherry-pick it onto the next `carry/edgeB*-7.3` branch.
   - Test on this Mac: build `bddf454` + #639 and boot it the way C103/C104 were booted. Expect C104's result: 8/8 sleeps plus the refused sleep, GPU restarts, 0 errors.
   - Then a PR to omacom/m1n1 against `integration/aurora-7.3`. Maintainers bump `_commit` in omarchy-pkgs themselves; check a recent aura bump to confirm.
2. **Kernel, once #4313 merges upstream.**
   - One backport PR to omacom/linux-aurora, against the current `carry/aurora-7.3.0-N` and modelled on `0086a6a5bb02`'s message ("backport of aurora-silicon/linux#NNNN (sha) onto carry/…").
   - Contents: #4313; #4228 (J414s sleep-tested DT), so deep sleep becomes the default only together with the GPU fix; and the bcm4377 post-sleep work Bluetooth needs on deep wakes (#3763, #4219, plus the rebind-race fix once it's upstream).
   - Conflict to resolve: `0086a6a5bb02` already changes `driver.rs` `sleep_prepare` (a warning on legacy refusal) and `sleep.c` `apple_sleep_undescribed()`, which keeps s2idle on legacy GPU firmware for T8103. With #4313 the T6020 legacy GPU can sleep, so that rule must not cover T6020. It's T8103-only today, so keep it that way.
   - Test: carry-7 + backports + aura with #639 on this Mac, using c98-legacy-gpu.sh and one long sleep.
3. **An issue first? (owner decides).** omacom/linux-aurora#567 shows they track platform sleep regressions as issues. An issue would warn maintainers that picking #4228 needs #4313 and aura#639. It's short and costs nothing.

## Not needed downstream

- **The update-m1n1 / limine work on this Mac.** It's local and only keeps this machine's custom default.

## Update 2026-12-11: our carry PRs are not needed

maralcbr opened two draft syncs, both held until "Train 1" hardware qualification:
- omacom/linux-aurora#660: intake moves to aurora-silicon/linux main `c0f2c875bcdd`, which contains #4228, #4313, #4411 and #4414.
- omacom/m1n1#54: intake moves to aurora-silicon/aura main `4c41805ab782` (1.0.0b20.r140), which contains aura#639, #659 and #663.

The local drafts (omacom-m1n1 `carry-t6020-s2r-wake` `35b9d296`, and the linux-aurora backport) are dropped. What would still help: run the two sync heads together on the J414s and post the result, and note that they have to ship together (#4228 makes deep sleep the default on the J414s, and without the aura sync the Mac resets on wake, as in C103).
