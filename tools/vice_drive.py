#!/usr/bin/env python3
"""Drive VICE x64sc through its remote monitor (automated testing of skortsi64).

usage: vice_drive.py prg script.txt   (WARP=0 for real-time speed)
script commands:
  wait SECONDS          let the emulator run (wall clock, warp mode)
  key HEX [HEX...]      press keys, given as PETSCII codes (CRSR, RETURN, SPACE, RUN/STOP,
                        F1, W, I, S, +, -). The game reads the keyboard matrix itself (KERNAL
                        out), so each key is put into hw.s's key_buf as a game code;
                        its address comes from the VICE label file next to the PRG
                        (make writes skortsi64.lbl) or from $LABELS
  shot FILE             screenshot (PNG)
  mem ADDR LEN          print memory
  mon COMMAND           any monitor command, output printed
  quit
"""
import os
import re
import socket
import subprocess
import sys
import time

prg, script = sys.argv[1], sys.argv[2]
# PETSCII -> game input code (IN_* in src/hw.h)
PETSCII_IN = {0x9D: 1, 0x1D: 2, 0x91: 3, 0x11: 4, 0x0D: 5, 0x20: 5, 0x85: 6, 0x57: 6, 0xD7: 6,
              0x03: 7, 0x2B: 8, 0x2D: 9, 0x49: 10, 0xC9: 10, 0x53: 11, 0xD3: 11}


def key_buf_address():
    path = os.environ.get("LABELS", os.path.splitext(prg)[0] + ".lbl")
    m = re.search(r"^al ([0-9A-F]{6}) \.key_buf$", open(path).read(), re.M)
    if not m:
        raise SystemExit("key_buf not in " + path)
    return int(m.group(1), 16)


WARP = os.environ.get("WARP", "1") == "1"
PORT = 6512
proc = subprocess.Popen(
    ["x64sc", "-default", "+sound", "-warp" if WARP else "+warp",
     "-autostartprgmode", "1",
     "-remotemonitor", "-remotemonitoraddress", "127.0.0.1:%d" % PORT,
     "-autostart", prg],
    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def connect():
    for _ in range(100):
        try:
            return socket.create_connection(("127.0.0.1", PORT), timeout=5)
        except OSError:
            time.sleep(0.2)
    raise SystemExit("no monitor")


def cmd(sock, text, wait=0.3):
    sock.sendall((text + "\n").encode())
    time.sleep(wait)
    data = b""
    sock.settimeout(0.5)
    try:
        while True:
            chunk = sock.recv(65536)
            if not chunk:
                break
            data += chunk
    except socket.timeout:
        pass
    return data.decode(errors="replace")


def session(fn):
    s = connect()
    try:
        out = fn(s)
        cmd(s, "x", 0.1)
    finally:
        s.close()
    return out


time.sleep(3)
for line in open(script):
    parts = line.split()
    if not parts or parts[0].startswith("#"):
        continue
    op = parts[0]
    if op == "wait":
        time.sleep(float(parts[1]))
    elif op == "key":
        addr = key_buf_address()
        for h in parts[1:]:                 # one key at a time: key_buf holds one
            code = PETSCII_IN[int(h, 16)]
            session(lambda s, c=code: cmd(s, "> $%04x %02x" % (addr, c)))
            time.sleep(0.3 if WARP else 0.6)
    elif op == "shot":
        session(lambda s, f=parts[1]: cmd(s, 'screenshot "%s" 2' % f, 1.0))
    elif op == "mem":
        out = session(lambda s, a=parts[1], n=parts[2]: cmd(s, "m %s %s" % (a, n), 0.5))
        print(out)
    elif op == "mon":
        text = line.strip()[4:]
        out = session(lambda s, t=text: cmd(s, t, 1.5))
        print(out)
    elif op == "quit":
        break
proc.kill()
