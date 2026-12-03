#!/usr/bin/env python3
"""CPU and memory benchmark for skortsi64.

usage: tools/bench.py [--save FILE.json] [--compare FILE.json] [--src DIR]

Builds a benchmark variant of the game in a temporary directory
(tools/bench/bench.c replaces main.c and the menus in ui.c/ui.s,
hw_wait_frame() returns at once),
runs it in VICE (tools/vice_drive.py) and prints the cycle count of each
workload. It also builds the normal game with make and prints the free
memory in each code area. --save stores the results, --compare prints the
change against stored results and whether each workload ended the same
way (checksum of the terrain and the players). --src builds the benchmark
from another copy of src/ (for example an older version).
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
NAMES = ["terrain + tanks", "AI, 8 turns", "missile", "nuke", "sand bomb",
         "roller", "heavy digger", "funky bomb", "napalm", "mirv", "laser",
         "wall: wrap", "wall: rubber", "wall: padded", "wall: spring",
         "wall: concrete", "wall: rubber funky", "hot napalm", "death head",
         "plasma", "shop + items", "fuel drive", "parachutes + shield",
         "tank sprites"]
PAL_CYCLES_PER_FRAME = 19656


def make_vars():
    mk = open(os.path.join(ROOT, "Makefile")).read()
    get = lambda k: re.search(r"^%s\s*=\s*(.*?)(\s+#.*)?$" % k, mk, re.M).group(1).split()
    return get("CFLAGS"), get("SRC_C"), get("SRC_S"), get("CFG")[0]


def memory():
    """free bytes per memory area of the real game (from the map file)"""
    subprocess.run(["make", "-s"], cwd=ROOT, check=True)
    segs = {}
    for line in open(os.path.join(ROOT, "skortsi64.map")):
        m = re.match(r"^(\w+)\s+([0-9A-F]{6})\s+([0-9A-F]{6})\s+([0-9A-F]{6})", line)
        if m:
            segs[m.group(1)] = (int(m.group(2), 16), int(m.group(3), 16), int(m.group(4), 16))
    code = sum(segs[s][2] for s in ("CODE", "CODE2", "CODE9", "HICODE") if s in segs)
    return {
        "code bytes (all areas)": code,
        "rodata bytes": segs["RODATA"][2],
        "bss bytes": segs["BSS"][2],
        "zeropage bytes": segs["ZEROPAGE"][2],
        "free below $8000": 0x8000 - (segs["ONCE"][1] + 1),
        "free in CODE2 ($8000)": 0x8400 - (segs["CODE2"][1] + 1),
        "free in CODE9 ($9000)": 0xA000 - (segs["BSS9" if "BSS9" in segs else "CODE9"][1] + 1)
                                 if "CODE9" in segs else 0,
        "free in HICODE": segs["HICODE"][0] + (0x1FFA if segs["HICODE"][0] == 0xE000 else 0xC00)
                          - (segs["HICODE"][1] + 1),
        "C stack area": (0xD000 if segs["BSS"][0] == 0xC000 else 0) - (segs["BSS"][1] + 1)
                        if segs["BSS"][0] == 0xC000 else 0x400,
    }


def cycles(src_dir):
    cflags, src_c, src_s, cfg = make_vars()
    tmp = tempfile.mkdtemp(prefix="skbench")
    try:
        shutil.copytree(src_dir, os.path.join(tmp, "src"))
        # every source in the tree (an older tree may have other files)
        src_c = sorted("src/" + f for f in os.listdir(os.path.join(tmp, "src"))
                       if f.endswith(".c") and f not in ("main.c", "ui.c", "bench.c"))
        src_s = sorted("src/" + f for f in os.listdir(os.path.join(tmp, "src")) if f.endswith(".s")
                       and f != "ui.s")
        shutil.copytree(os.path.join(ROOT, "cfg"), os.path.join(tmp, "cfg"))
        shutil.copy(os.path.join(ROOT, "tools", "bench", "bench.c"), os.path.join(tmp, "src"))
        p = os.path.join(tmp, "src", "hw.s")
        s = open(p).read()
        assert "_hw_wait_frame:\n" in s
        open(p, "w").write(s.replace("_hw_wait_frame:\n", "_hw_wait_frame:\n        rts\n", 1))
        prg = os.path.join(tmp, "bench.prg")
        subprocess.run(["cl65"] + cflags + ["-C", cfg, "-o", prg] + src_c + src_s + ["src/bench.c"],
                       cwd=tmp, check=True)
        n = len(NAMES)
        for wait in (25, 60, 120):
            script = os.path.join(tmp, "v.txt")
            open(script, "w").write("wait %d\nmem 033f 03e1\nquit\n" % wait)
            out = subprocess.run([sys.executable, "-I", os.path.join(ROOT, "tools", "vice_drive.py"),
                                  prg, script], capture_output=True, text=True, timeout=wait + 60).stdout
            mem = {}
            for m in re.finditer(r">C:([0-9a-f]{4})((?:\s+[0-9a-f]{2})+)", out):
                a = int(m.group(1), 16)
                for k, b in enumerate(m.group(2).split()):
                    mem[a + k] = int(b, 16)
            if mem.get(0x033F) == 0x5A:
                cyc = {NAMES[i]: sum(mem[0x0340 + 4 * i + k] << (8 * k) for k in range(4))
                       for i in range(n)}
                sums = {NAMES[i]: mem[0x03A0 + 2 * i] | mem[0x03A1 + 2 * i] << 8 for i in range(n)}
                stack = mem[0x03E0] | mem[0x03E1] << 8
                return cyc, sums, stack
        raise SystemExit("benchmark did not finish")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def main():
    args = sys.argv[1:]
    src_dir = args[args.index("--src") + 1] if "--src" in args else os.path.join(ROOT, "src")
    cyc, sums, stack = cycles(src_dir)
    res = {"cycles": cyc, "sums": sums, "memory": memory() if "--src" not in args else {}}
    res["memory"]["C stack used (max)"] = stack
    base = None
    if "--compare" in args:
        base = json.load(open(args[args.index("--compare") + 1]))
    total = sum(res["cycles"].values())
    print("%-24s %12s %9s %8s %s" % ("workload", "cycles", "frames", "change" if base else "",
                                      "outcome" if base else ""))
    for k, v in list(res["cycles"].items()) + [("TOTAL", total)]:
        ch = same = ""
        if base:
            b = base["cycles"].get(k) if k != "TOTAL" else sum(base["cycles"].values())
            ch = "%+6.1f%%" % (100.0 * (v - b) / b) if b else ""
            if k in res["sums"] and "sums" in base:
                same = "same" if base["sums"][k] == res["sums"][k] else "DIFFERENT"
        print("%-24s %12d %9.1f %8s %s" % (k, v, v / PAL_CYCLES_PER_FRAME, ch, same))
    print()
    for k, v in res["memory"].items():
        ch = "%+d" % (v - base["memory"][k]) if base and k in base["memory"] else ""
        print("%-24s %8d %s" % (k, v, ch))
    if "--save" in args:
        json.dump(res, open(args[args.index("--save") + 1], "w"), indent=1)


if __name__ == "__main__":
    main()
