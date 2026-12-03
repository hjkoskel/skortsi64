#!/usr/bin/env python3
"""Convert the menu music (musicsource/data.asm, ACME) into src/music_data.s.

The source has three streams of (note, frames) byte pairs, ending in $FF:
note 0 = rest, 1 = snare drum, 24.. = a tone (freq_lo/freq_hi index
note - 24). Here every event is one byte per stream:

    high nibble  note index into the stream's note table (0..14), or 15:
                 escape, the tone's frequency follows (low, high byte);
                 frequency 0 ends the stream (it loops)
    low nibble   index into the stream's duration table (frames)

The note tables hold the SID frequency: high byte 0 = rest, 1 = snare
(tones are all >= $0200). 48 + 48 + 48 bytes of tables, one byte per
event instead of two.

usage: tools/gen_music.py [musicsource/data.asm] [src/music_data.s]
"""
import re
import sys
from collections import Counter

src = sys.argv[1] if len(sys.argv) > 1 else "musicsource/data.asm"
out = sys.argv[2] if len(sys.argv) > 2 else "src/music_data.s"

streams = {}
tables = {}
cur = None
for line in open(src):
    line = line.split(";")[0].strip()
    if not line:
        continue
    m = re.match(r"^(\w+)\s*(!byte\s+(.*))?$", line)
    if line.startswith("!byte"):
        assert cur is not None
        streams[cur] += [int(x) for x in line[5:].split(",")]
    elif m and m.group(2):
        cur = None
        tables[m.group(1)] = m.group(3)
    elif m:
        cur = m.group(1)
        streams[cur] = []
freq_lo = [int(x) for x in tables["freq_lo"].split(",")]
freq_hi = [int(x) for x in tables["freq_hi"].split(",")]

names = ["stream0", "stream1", "stream2"]
lines = ["; music_data.s - made by tools/gen_music.py from %s, do not edit" % src,
         "; (format: see the tool)", "",
         '        .export mus_nlo, mus_nhi, mus_dur, mus_start_lo, mus_start_hi', "",
         '        .segment "MUSICDATA"', ""]
nlo, nhi, dur, body = [], [], [], []
total = 0
for v, name in enumerate(names):
    d = streams[name]
    assert d[-1] == 255
    ev = list(zip(d[0:-1:2], d[1:-1:2]))
    assert len(d) == 2 * len(ev) + 1

    def freq(n):
        if n == 0:
            return 0x0000
        if n == 1:
            return 0x0100
        assert n >= 24 and n - 24 < len(freq_lo), n
        f = freq_lo[n - 24] | freq_hi[n - 24] << 8
        assert f >= 0x200, n
        return f

    durs = [x for x, _ in Counter(x for _, x in ev).most_common()]
    assert len(durs) <= 16, (name, len(durs))
    notes = [x for x, _ in Counter(n for n, _ in ev).most_common()]
    intab = notes[:15]
    for n in (0, 1):                    # rest and snare must not escape
        assert n in intab or n not in notes, name
    durs += [0] * (16 - len(durs))
    tab = [freq(n) for n in intab] + [0] * (15 - len(intab)) + [0]
    nlo += [f & 255 for f in tab]
    nhi += [f >> 8 for f in tab]
    dur += durs
    b = []
    for n, x in ev:
        di = durs.index(x)
        if n in intab:
            b.append(intab.index(n) << 4 | di)
        else:
            f = freq(n)
            b += [0xF0 | di, f & 255, f >> 8]
    b += [0xF0, 0, 0]
    # check: decode
    i, dec = 0, []
    while True:
        ni, di = b[i] >> 4, b[i] & 15
        if ni == 15:
            f = b[i + 1] | b[i + 2] << 8
            i += 3
            if f == 0:
                break
        else:
            f = tab[ni]
            i += 1
        dec.append((f, durs[di]))
    assert dec == [(freq(n), x) for n, x in ev]
    total += len(b)
    body.append("mus_s%d:" % v)
    for k in range(0, len(b), 16):
        body.append("        .byte " + ",".join("$%02X" % x for x in b[k:k + 16]))


def table(label, vals):
    lines.append("%s:" % label)
    for k in range(0, len(vals), 16):
        lines.append("        .byte " + ",".join("$%02X" % x for x in vals[k:k + 16]))


table("mus_nlo", nlo)
table("mus_nhi", nhi)
table("mus_dur", dur)
lines.append("mus_start_lo: .byte <mus_s0, <mus_s1, <mus_s2")
lines.append("mus_start_hi: .byte >mus_s0, >mus_s1, >mus_s2")
lines += body
open(out, "w").write("\n".join(lines) + "\n")
print("%s: %d bytes of events, %d of tables" % (out, total, 3 * 48 + 6))
