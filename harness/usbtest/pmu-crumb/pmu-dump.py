import glob
node = sorted(glob.glob('/sys/bus/nvmem/devices/spmi_nvmem*'))[0]
with open(node + '/nvmem', 'rb') as f:
    for base, n in ((0x6000, 0x28),):
        f.seek(base); b = f.read(n)
        for i in range(0, n, 16):
            print(f'{base+i:#06x}: ' + b[i:i+16].hex(' '))
