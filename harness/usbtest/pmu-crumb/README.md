# Naming a stuck suspend callback on T602x

Debug patch for the PM core. A suspend that stalls leaves the stuck device's name in the PMU scratch, along with the stuck callback's stack if it hangs. The PMU scratch survives a reset or a forced power-off. Applies to aurora-silicon/linux `main` (37a9d68).

- **Every device PM callback** writes its phase and the first 7 characters of the device name to `0x6004..0x600c` before it runs, and marks it done when it returns.
- **A callback past 15 s** gets its task's stack recorded (code `0x52`) by a timer pinned to a different CPU. A CPU stuck with its interrupts blocked never runs its own timers.
- **`dpm_s2r_mark(step, "tag")`** puts a step and a 7-character tag there from inside a driver. This lets you narrow a stall within one callback.

Off by default. It only does anything on a machine whose `/soc/spmi@29e114000` is `apple,t6020-spmi` (T6020/T6021/T6022).

## Use

1. Apply `0001-PM-debug-name-a-stuck-suspend-callback-in-the-T602x-.patch` and add `pm_crumb=1` to the command line.
2. After boot, before the sleep, as root:

   ```
   echo 1 > /sys/module/kernel/parameters/pm_crumb_selftest
   ```

   This maps the registers and proves the watch. The kernel log should say `pm_crumb: self-test: the watch fired on another CPU and recorded the stack`.
3. Sleep. After the hang and whatever reset follows, read the scratch on the next boot as root, before the self-test (the self-test and the next sleep overwrite it):

   ```
   python3 pmu-dump.py
   ```

   It prints `0x6000..0x6027`. Join the 40 bytes into one hex string.
4. Decode them:

   ```
   python3 pmu-stack.py <80 hex digits> <build-dir>
   ```

   `<build-dir>` holds that build's `System.map` and `vmlinux`, plus the `.ko` files named in `MODS` if a frame is in a module. Decoding uses `llvm-addr2line`.

Without a stack record, the decoder prints the last device: `device suspend noirq callback ENTERED, not returned: '28c0000'`. With one, it prints the task's state and CPU, and up to 8 frames (scheduler frames skipped).

## Notes

- The writes are raw SPMI transactions to the PMU (USID `0xb`), made without going through the SPMI driver.
- The patch writes only `0x6004..0x6027`. `0x6001..0x6003` and `0x600f` are the PMU's own boot and shutdown fields, so it leaves them alone.
- Within a boot, the first stack record holds the scratch: later crumbs are dropped.
