#!/usr/bin/env python3
"""Test the keyboard scan of src/hw.s (scan_keys, hw_key) without VICE.

usage: tools/keytest.py

VICE cannot press keys in the CIA keyboard matrix from a script, so this
builds the game with debug labels, loads the PRG into a 64 KB memory image
(HICODE copied to $E000 like the start-up constructor does), and runs the
real scan_keys and hw_key bytes on a small interpreter for the 6502
instructions they use. $DC00/$DC01 are simulated: a pressed key pulls its
row bit low while its column is selected.

Checked: every game key, SHIFT turning CRSR right/down into left/up, key
priority, joystick 1 (rows held low) blocking the keyboard, the repeat
timing (first repeat after 12 frames, then every 2) and the one-key buffer.
The matrix positions themselves come from the standard C64 table, so this
does not prove them; pressing the keys in VICE or on a real C64 does.
"""
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def build():
    """build the game with debug info, so the label file has hw.s's local labels"""
    mk = open(os.path.join(ROOT, "Makefile")).read()
    get = lambda k: re.search(r"^%s\s*=\s*(.*?)(\s+#.*)?$" % k, mk, re.M).group(1).split()
    tmp = tempfile.mkdtemp(prefix="skkeys")
    try:
        shutil.copytree(os.path.join(ROOT, "src"), os.path.join(tmp, "src"),
                        ignore=shutil.ignore_patterns("*.o"))
        shutil.copytree(os.path.join(ROOT, "cfg"), os.path.join(tmp, "cfg"))
        subprocess.run(["cl65"] + get("CFLAGS") + ["-g", "-C", get("CFG")[0], "-Ln", "k.lbl",
                        "-o", "k.prg"] + get("SRC_C") + get("SRC_S"), cwd=tmp, check=True)
        labels = {}
        for line in open(os.path.join(tmp, "k.lbl")):
            _, a, n = line.split()
            labels[n.lstrip('.')] = int(a, 16)
        return open(os.path.join(tmp, "k.prg"), "rb").read(), labels
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


data, L = build()
mem = bytearray(65536)
base = data[0] | data[1] << 8
mem[base:base + len(data) - 2] = data[2:]
n = L['__HICODE_SIZE__']
mem[0xE000:0xE000 + n] = mem[L['__HICODE_LOAD__']:L['__HICODE_LOAD__'] + n]

pressed = set()          # (column 0-7, row 0-7)
joy1 = 0                 # rows pulled low by joystick 1
dc00 = 0xFF
def rd(a):
    if a == 0xDC01:
        v = 0xFF & ~joy1
        for c, r in pressed:
            if not dc00 & (1 << c):
                v &= ~(1 << r)
        return v & 0xFF
    return mem[a]
def wr(a, v):
    global dc00
    if a == 0xDC00: dc00 = v
    mem[a] = v

def run(pc):
    A = X = Y = 0; Z = N = C = 0; stack = []
    def nz(v):
        nonlocal Z, N
        Z = v == 0; N = v >= 0x80; return v
    for _ in range(10000):
        op = mem[pc]; b1 = mem[pc + 1]; w = b1 | mem[pc + 2] << 8
        if op == 0xA9: A = nz(b1); pc += 2
        elif op == 0xAD: A = nz(rd(w)); pc += 3
        elif op == 0xBD: A = nz(rd(w + X)); pc += 3
        elif op == 0xA2: X = nz(b1); pc += 2
        elif op == 0xAE: X = nz(rd(w)); pc += 3
        elif op == 0xA0: Y = nz(b1); pc += 2
        elif op == 0xBC: Y = nz(rd(w + X)); pc += 3
        elif op == 0x8D: wr(w, A); pc += 3
        elif op == 0x8E: wr(w, X); pc += 3
        elif op == 0x8C: wr(w, Y); pc += 3
        elif op in (0xC9, 0xCD, 0xC0):
            r = {0xC9: A, 0xCD: A, 0xC0: Y}[op]; m = b1 if op != 0xCD else rd(w)
            C = r >= m; nz((r - m) & 0xFF); pc += 3 if op == 0xCD else 2
        elif op == 0x29: A = nz(A & b1); pc += 2
        elif op == 0x3D: A = nz(A & rd(w + X)); pc += 3
        elif op in (0xD0, 0xF0, 0x10, 0x30):
            t = {0xD0: not Z, 0xF0: Z, 0x10: not N, 0x30: N}[op]
            pc += 2
            if t: pc += b1 - 256 if b1 >= 128 else b1
        elif op == 0xCA: X = nz((X - 1) & 0xFF); pc += 1
        elif op == 0x88: Y = nz((Y - 1) & 0xFF); pc += 1
        elif op == 0xAA: X = nz(A); pc += 1
        elif op == 0x98: A = nz(Y); pc += 1
        elif op == 0xCE: v = nz((rd(w) - 1) & 0xFF); wr(w, v); pc += 3
        elif op == 0x60:
            return A, X
        else:
            raise SystemExit("opcode %02x at %04x" % (op, pc))
    raise SystemExit("runaway")

K = {'ret': (0, 1), 'right': (0, 2), 'f1': (0, 4), 'down': (0, 7), 'w': (1, 1),
     'lshift': (1, 7), 'plus': (5, 0), 'minus': (5, 3), 'rshift': (6, 4),
     'space': (7, 4), 'stop': (7, 7), 'a': (1, 2), 'q': (7, 6)}
IN = dict(none=0, left=1, right=2, up=3, down=4, fire=5, weapon=6, stop=7, plus=8, minus=9)

def frame(keys):
    pressed.clear(); pressed.update(K[k] for k in keys)
    run(L['scan_keys'])
    assert dc00 == 0xFF, "columns left selected"
def key():
    A, X = run(L['_hw_key']); assert X == 0; return A

fails = 0
def check(name, got, want):
    global fails
    ok = got == want
    fails += not ok
    print("%-34s got %-12s want %-12s %s" % (name, got, want, "ok" if ok else "FAIL"))

# single keys, read once after one frame
for keys, want in [(['right'], 'right'), (['right', 'lshift'], 'left'), (['right', 'rshift'], 'left'),
                   (['down'], 'down'), (['down', 'lshift'], 'up'), (['down', 'rshift'], 'up'),
                   (['ret'], 'fire'), (['space'], 'fire'), (['f1'], 'weapon'), (['w'], 'weapon'),
                   (['plus'], 'plus'), (['minus'], 'minus'), (['stop'], 'stop'),
                   (['a'], 'none'), (['q'], 'none'), (['lshift'], 'none'),
                   (['stop', 'right'], 'stop'), (['space', 'down'], 'fire')]:
    frame([]); key(); frame([])                       # release, empty the buffer
    frame(keys)
    g = key(); check("+".join(keys), [k for k, v in IN.items() if v == g][0], want)

# joystick 1 pulling rows low: no keyboard
frame([]); key()
joy1 = 0x10; frame(['ret']); joy1 = 0
check("joystick 1 held: ignored", key(), 0)

# repeat: hold CRSR right 40 frames, read every frame
frame([]); key()
got = []
for f in range(40):
    frame(['right']); got.append(key())
hits = [f for f, k in enumerate(got) if k]
check("repeat frames", hits, [0] + list(range(12, 40, 2)))
# unread key kept, not overwritten
frame([]); key(); frame(['plus']); frame([]); frame(['minus'])
check("buffer keeps the first unread key", key(), IN['plus'])
check("buffer then empty", key(), 0)
print("failures:", fails)
sys.exit(1 if fails else 0)
