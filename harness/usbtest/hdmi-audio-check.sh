#!/bin/bash
# GH-5: play a quiet 2 s 1 kHz tone to the HDMI sink ONLY (by node name, never the default sink),
# record the built-in mic meanwhile, and report the 1 kHz level against a silent baseline.
# Aborts if the HDMI node is missing or is not the Apple HDMI card. Never touches the speakers.
set -u
D=${1:-/tmp/hdmi-audio-check}; mkdir -p "$D"
N=$(pw-dump | python3 -I -c 'import json,sys
for o in json.load(sys.stdin):
    p=o.get("info",{}).get("props",{}) or {}
    if p.get("media.class")=="Audio/Sink" and p.get("api.alsa.path")=="hw:HDMI,0": print(p["node.name"]); break')
[ -n "$N" ] || { echo "HDMI sink not found: abort"; exit 2; }
python3 -I - "$D/tone.wav" <<'PY'
import sys, wave, math, struct
r=48000; n=r*2
with wave.open(sys.argv[1],'wb') as w:
    w.setnchannels(2); w.setsampwidth(2); w.setframerate(r)
    w.writeframes(b''.join(struct.pack('<hh',v,v) for v in (int(0.15*32767*min(1,i/2400,(n-i)/2400)*math.sin(2*math.pi*1000*i/r)) for i in range(n))))
PY
rec() { timeout -s INT "$2" pw-record --target omarchy_asahi_mic --rate 48000 --channels 1 "$1" 2>/dev/null; }
rec "$D/quiet.wav" 2.5
rec "$D/during.wav" 3.2 & R=$!
sleep 0.4; timeout 8 pw-play --target "$N" "$D/tone.wav"; P=$?
wait $R
python3 -I - "$D/quiet.wav" "$D/during.wav" <<'PY'
import sys, wave, struct, math
def lvl(f):
    with wave.open(f) as w:
        r=w.getframerate(); x=struct.unpack('<%dh'%w.getnframes(), w.readframes(w.getnframes()))
    x=x[int(0.3*r):]
    best=0
    for s in range(0, max(1,len(x)-r//4), r//8):
        seg=x[s:s+r//4]; c=sum(v*math.cos(2*math.pi*1000*i/r) for i,v in enumerate(seg)); q=sum(v*math.sin(2*math.pi*1000*i/r) for i,v in enumerate(seg))
        best=max(best, math.hypot(c,q)/len(seg))
    return best
a,b=lvl(sys.argv[1]),lvl(sys.argv[2])
print(f"1 kHz level: silent {a:.1f}, during {b:.1f}, ratio {b/max(a,1e-9):.1f}x -> {'HEARD' if b>8*max(a,1) else 'NOT heard'}")
PY
echo "pw-play exit $P (124 = stuck)"; sudo -n dmesg | grep -E "apple-sio.*crashed|dmaengine_slave_config: -" | tail -2
