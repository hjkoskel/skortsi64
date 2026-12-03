#!/usr/bin/env python3
"""Print ca65 defines for the boot loader from the packed game file.

usage: tools/gameinfo.py skortsi64x.prg
-> "--asm-define GAME_LEN=<bytes after the load address>
    --asm-define GAME_START=<SYS address>"
The packed game starts with a BASIC line "SYS <address>".
"""
import re
import sys

d = open(sys.argv[1], "rb").read()
assert d[0] == 0x01 and d[1] == 0x08, "the game must load at $0801"
m = re.match(rb"\x9e\s*(\d+)", d[6:])        # after link and line number
assert m, "no SYS in the first BASIC line"
print("--asm-define GAME_LEN=%d --asm-define GAME_START=%d" % (len(d) - 2, int(m.group(1))))
