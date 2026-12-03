# linux-port patch series (GH-5, T6020 deep sleep)

Exported from `~/Work/src/linux-port` on 2026-11-30. Apply with `git am` on the base commit. The final PRs to aurora-silicon/linux are built from these.

| series | tip | base | patches |
|---|---|---|---|
| `port-step2` | `0dd1724559e8` | `66fbacc273c6` (aurora-silicon/linux main) | 46 |
| `bisect-psci` | `7ecdf7a180ae` | `e3aa4679c56e` (merge-base with port-step2) | 24 |
| `bisect-min` | `330b38ff8345` | `7ecdf7a180ae` (bisect-psci) | 3 |
| `c36` | `33dfee0ed9ca` | `0dd1724559e8` (port-step2) | 3 |

- **port-step2**: the sleep-driver route (apple_sleep.deep=1), the merge target. Its last two patches are the fixes found in B25-B28: the PMP stopped in suspend_late when no commit stage runs, and T6020 NVMe idling ANS again (no sleep_cold).
- **bisect-psci**: the PSCI test bench (Aura 130 enters through the EFI PSCI conduit). B27/B28 woke on it. Reference only, not for merging.
- **bisect-min**: bisect-psci minus the B15/B16/B23 whole-file swaps; B29 hung.
- **c36**: port-step2 + psdump (debug, ps_dump=1) + the 13.5 DCP cold stop (B18) + the C37 debug switches (apple_sleep.t6020_replay, t6020_asc_late). Debug parts are not for the PR.
- **t6020-nco**: base aurora/main `2c667a4be5a6`, tip `ed5fc89e75af`, 16 patches = t6020-main (`64564ace30be`, 14: the T6020 sleep port, AXI2AF tunables, DCP 13.5 fast cold stop) + @DjDeveloperr's #4200 (clk-apple-nco sleep handling, 2). Passes RAM-root S2R after audio open/release (C93); t6020-main alone does not (C92).
- **t6020-main-gpu13**: base aurora/main `a0e5cf151159`, tip `5dc36e2e7985`, 2 patches: the legacy (OS firmware 13.5) G14X GPU idle before a firmware sleep and warm restart after it. Main alone refuses every deep sleep on a 13.5 stub (C95). C96 tests it.
- linux-aurora-73 (the old route kernel, gh5/s2r-7.3-gating 5962ac05f715) carries only the psdump hooks as uncommitted debug: `old-route-psdump.diff`.
