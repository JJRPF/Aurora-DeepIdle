#!/usr/bin/python3
"""Decode a PMU scratch stack record (pm_crumb_stack) against a saved build.

usage: pmu-stack.py <hex of 0x6000..0x6027> <build-dir>

<hex>: the 40 bytes pmu-dump.py prints, as one hex string (80 digits).
<build-dir>: the booted build's System.map and vmlinux, plus the .ko files of the modules named in MODS.
"""
import os
import subprocess
import sys

CODES = {0x55: 'the recorder self-test (a 1 s watch over a 1.5 s sleep)', 0x52: 'a device PM callback (any phase) past 15 s'}
MODS = ['thunderbolt', 'thunderbolt_apple', 'appledrm', 'phy_apple_atc', 'apple_dart', 'pcie_apple', 'macsmc']
KO = {'thunderbolt': 'thunderbolt.ko', 'thunderbolt_apple': 'thunderbolt_apple.ko', 'appledrm': 'appledrm.ko',
      'phy_apple_atc': 'phy-apple-atc.ko', 'apple_dart': 'apple-dart.ko', 'pcie_apple': 'pcie-apple.ko', 'macsmc': 'macsmc.ko'}
SLOTS = [0x6006, 0x6009, 0x600c, 0x6011, 0x6014, 0x6017, 0x601a, 0x6020]

raw = bytes.fromhex(sys.argv[1])
d = sys.argv[2]
assert len(raw) == 40, 'need the 40 bytes 0x6000..0x6027'
b = lambda reg: raw[reg - 0x6000]
code, n = b(0x6004), b(0x6005)
print(f'code {code:#x}: {CODES[code]}; {n} frame(s)' if code in CODES else f'code {code:#x}: not a stack record')
if code not in (0x52, 0x55):
    if code & 0xf0 == 0xc0:
        print(f"marker step {code & 0xf}: {raw[6:13].split(b'\0')[0].decode(errors='replace')!r}")
    elif code & 0xf0 == 0xd0:
        phase = ['', 'late', 'noirq', '?'][code & 3]
        print(f"device {'resume' if code & 4 else 'suspend'} {phase} callback {'returned' if code & 8 else 'ENTERED, not returned'}: "
              f"{raw[6:13].split(b'\0')[0].decode(errors='replace')!r}")
    sys.exit()
st, cpu, oncpu = b(0x6025), b(0x6026), b(0x6027)
print(f"task state {chr(st)!r}, CPU {cpu}, {'RUNNING on it (frames are where it last slept)' if oncpu else 'not running (blocked: frames are where it waits)'}")


def addr2line(elf, addr):
    out = subprocess.run(['llvm-addr2line', '-f', '-i', '-C', '-e', elf, hex(addr)], capture_output=True, text=True).stdout
    lines = out.strip().splitlines()
    return ' <- '.join(f'{lines[i]} {os.path.basename(lines[i + 1])}' for i in range(0, len(lines) - 1, 2))


syms = {}
for line in open(os.path.join(d, 'System.map')):
    a, t, name = line.split()[:3]
    syms[name] = int(a, 16)
text = syms['_text']
for i in range(min(n, len(SLOTS))):
    s = SLOTS[i]
    x = raw[s - 0x6000] | raw[s - 0x6000 + 1] << 8 | raw[s - 0x6000 + 2] << 16
    if x == 0xffffff:
        print(f'  #{i} not in the kernel or a module')
    elif not x & (1 << 23):
        print(f'  #{i} kernel {addr2line(os.path.join(d, "vmlinux"), text + (x << 2))}')
    else:
        mi, off = (x >> 20) & 7, (x & 0xfffff) << 2
        mod = MODS[mi] if mi < len(MODS) else 'another module'
        ko = KO.get(mod)
        # the module's text region starts with its .text section
        where = addr2line(os.path.join(d, ko), off) if ko and os.path.exists(os.path.join(d, ko)) else ''
        print(f'  #{i} {mod}+{off:#x} {where}')
