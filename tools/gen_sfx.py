#!/usr/bin/env python3
"""Generate the SID effect scripts from scorchinc's sfx.c.

usage: tools/gen_sfx.py ../scorchinc/sfx.c ../scorchinc/sfx.h src/

Writes src/sfx_data.s (effect scripts for src/sid.s), src/sfx.h (the
SFX_* ids for C) and src/sfx.inc (the same for assembly).

scorchinc renders each effect into PCM from up to six segments: a voice
with a waveform, a linear pitch sweep, vibrato, an envelope and a
sweeping one-pole low-pass filter. Here every segment becomes a SID note
script, timed in 50 Hz frames (PAL):

  - frequency: SID register = Hz * 2^24 / 985248, swept linearly per frame
    (16.8 fixed point); capped at $FFFF (noise above 3.8 kHz)
  - waveform: the control register's waveform bits
  - pulse width: pw * 16 (12-bit register)
  - envelope: SID ADSR. ENV_PUNCH (fast attack, squared decay to 0) and
    ENV_LINEAR decay to sustain 0 over the note; ENV_HOLD holds a sustain
    level from the volume and releases over the last eighth
  - vibrato: a triangle LFO added to the frequency
  - filter: the SID has one filter, so only the most filtered segment of
    an effect uses it: low-pass, cutoff swept per frame. The one-pole
    coefficient k maps to a cutoff fc = -ln(1 - k/256) * 11025 / 2 pi
  - volume: the SID has no per-voice volume; segments quieter than 64/255
    are left out (only a faint layer of the shield sound)

The segments of an effect are packed onto at most three tracks (one SID
voice each); segments on one track play one after another.
"""
import math
import os
import re
import sys

FRAME_MS = 20                   # PAL: 50 frames per second
CLOCK = 985248                  # PAL system clock
ATTACK_MS = [2, 8, 16, 24, 38, 56, 68, 80, 100, 250, 500, 800, 1000, 3000, 5000, 8000]
DECAY_MS = [6, 24, 48, 72, 114, 168, 204, 240, 300, 750, 1500, 2400, 3000, 9000, 15000, 24000]
WAVE = {"W_PULSE": 0x40, "W_TRI": 0x10, "W_SAW": 0x20, "W_NOISE": 0x80}
ENV = {"ENV_LINEAR": 0, "ENV_PUNCH": 1, "ENV_HOLD": 2}
F_VIB, F_FLT = 0x02, 0x04       # flags in the control byte's unused bits
MIN_VOL = 64

# priority: a new effect takes voices from effects of the same or lower
# priority (UI 1, small game sounds 2, weapons 3, explosions and deaths 4)
PRIORITY = {
    "SFX_MENU_MOVE": 1, "SFX_MENU_SELECT": 1, "SFX_MENU_BACK": 1, "SFX_BUY": 1,
    "SFX_ERROR": 1, "SFX_WEAPON": 1, "SFX_FIRE": 2, "SFX_EXPLODE": 4,
    "SFX_BIG_EXPLODE": 4, "SFX_LASER": 3, "SFX_PLASMA": 3, "SFX_NAPALM": 3,
    "SFX_SAND": 3, "SFX_DIGGER": 3, "SFX_ROLLER": 3, "SFX_FUNKY": 3, "SFX_MIRV": 3,
    "SFX_BOUNCE": 2, "SFX_INTERCEPT": 3, "SFX_DRONE": 2, "SFX_SHIELD": 2,
    "SFX_ITEM": 1, "SFX_LAND": 2, "SFX_TANK_DIE": 4, "SFX_WIN": 3,
    "SFX_NEW_ROUND": 2, "SFX_FUEL": 1,
}


def nearest(table, ms):
    ms = max(ms, 1)
    return min(range(16), key=lambda i: abs(math.log(table[i] / ms)))


def freq_reg(hz):
    return min(0xFFFF, max(1, round(hz * (1 << 24) / CLOCK)))


def cutoff(k):
    """one-pole coefficient (1..256) -> SID cutoff, high 8 of 11 bits"""
    if k >= 256:
        return 255
    fc = -math.log(1 - k / 256) * 11025 / (2 * math.pi)
    reg = (fc - 30) / 5.8                       # 8580: about 30 Hz + 5.8 Hz per step
    return max(0, min(255, round(reg) >> 3))


def frames(ms):
    return max(1, round(ms / FRAME_MS))


def parse(sfx_c, sfx_h):
    ids = re.search(r"enum\s*{(.*?)SFX_COUNT", open(sfx_h).read(), re.S).group(1)
    ids = [x.strip() for x in ids.split(",") if x.strip()]
    src = open(sfx_c).read()
    body = re.search(r"defs\[SFX_COUNT\]\s*=\s*{(.*)};\s*\n\s*/\* sample pool", src, re.S).group(1)
    body = re.sub(r"/\*.*?\*/", "", body, flags=re.S)
    body = re.sub(r"\bNOTE\(([^)]*)\)", lambda m: "{%s}" % note(m.group(1), "W_PULSE", 100), body)
    body = re.sub(r"\bTNOTE\(([^)]*)\)", lambda m: "{%s}" % note(m.group(1), "W_TRI", 128), body)
    for k, v in list(WAVE.items()) + list(ENV.items()):
        body = re.sub(r"\b%s\b" % k, "'%s'" % k, body)
    defs = eval("[" + body.replace("{", "[").replace("}", "]") + "]")
    assert len(defs) == len(ids), (len(defs), len(ids))
    return ids, defs


def note(args, wave, pw):
    s, d, f, v = [a.strip() for a in args.split(",")]
    env = "ENV_PUNCH"
    return "%s, %s, %s, %s, %s, %s, 2, %s, 256, 256, 0, 0, %d" % (s, d, wave, f, f, v, env, pw)


def segment(seg, filtered):
    start, dur, wave, f0, f1, vol, att, env, lp0, lp1, vib_hz, vib_depth, pw = seg
    dur_f = frames(dur)
    env = ENV[env]
    att_i = nearest(ATTACK_MS, att)
    if env == 2:                                # hold: sustain from the volume
        sus = max(1, min(15, round(vol * 15 / 255)))
        gate_f = max(1, round(dur * 7 / 8 / FRAME_MS))
        ad = att_i << 4 | 1
        sr = sus << 4 | nearest(DECAY_MS, dur / 8)
    else:                                       # decay to 0 over the note
        decay = max(dur - att, 1) * (1.3 if env == 0 else 1.0)
        gate_f = dur_f
        ad = att_i << 4 | nearest(DECAY_MS, decay)
        sr = 0x00 | 1
    r0, r1 = freq_reg(f0), freq_reg(f1)
    df = round((r1 - r0) * 256 / dur_f) & 0xFFFFFF
    ctrl = WAVE[wave]
    ext = []
    if vib_depth and vib_hz:
        ctrl |= F_VIB
        amp = min(32000, round(vib_depth * (1 << 24) / CLOCK))
        half = max(1, round(1000 / FRAME_MS / (2 * vib_hz)))
        step = round(2 * amp / half)
        ext += [step & 0xFF, step >> 8, half, (-amp) & 0xFF, ((-amp) >> 8) & 0xFF]
    if filtered:
        ctrl |= F_FLT
        c0, c1 = cutoff(lp0), cutoff(lp1)
        dc = round((c1 - c0) * 256 / dur_f) & 0xFFFF
        ext += [c0, dc & 0xFF, dc >> 8]
    return {
        "start": round(start / FRAME_MS), "gate": gate_f, "vol": vol,
        "bytes": [gate_f, ctrl, ad, sr, r0 & 0xFF, r0 >> 8,
                  df & 0xFF, (df >> 8) & 0xFF, df >> 16, pw & 0xFF] + ext,
    }


def effect(name, d):
    n, segs = d[0], d[1][:d[0]]
    segs = [s for s in segs if s[5] >= MIN_VOL]
    # the filter goes to the most filtered segment
    lows = [min(s[8], s[9]) for s in segs]
    flt = lows.index(min(lows)) if lows and min(lows) < 256 else -1
    made = [segment(s, i == flt) for i, s in enumerate(segs)]
    made.sort(key=lambda m: m["start"])
    tracks = []                                 # [end frame, [segments]]
    for m in made:
        for t in tracks:                        # first track free by then
            if t[0] <= m["start"] + 1:          # (one frame of overlap: cut)
                prev = t[1][-1]
                if t[0] > m["start"]:
                    prev["gate"] -= t[0] - m["start"]
                    prev["bytes"][0] = prev["gate"] = max(1, prev["gate"])
                    t[0] = m["start"]
                m["delay"] = max(0, m["start"] - t[0] - 1)
                t[1].append(m)
                t[0] = m["start"] + m["gate"]
                break
        else:
            if len(tracks) == 3:
                print("%s: segment dropped (no voice)" % name, file=sys.stderr)
                continue
            m["delay"] = m["start"]
            tracks.append([m["start"] + m["gate"], [m]])
    return tracks


def main():
    sfx_c, sfx_h, out = sys.argv[1:4]
    ids, defs = parse(sfx_c, sfx_h)
    lines = [
        "; sfx_data.s - SID effect scripts, generated by tools/gen_sfx.py from",
        "; scorchinc sfx.c. Do not edit.",
        ";",
        "; Effect: priority, number of tracks, a pointer per track.",
        "; Track: segments, then $FF. Segment (see src/sid.s):",
        ";   delay (frames of silence before it, + 1), gate frames, control",
        ";   (waveform | $02 vibrato | $04 filter), AD, SR, frequency (16 bits),",
        ";   sweep per frame (24 bits, 16.8), pulse width / 16,",
        ";   [vibrato: step (16), half period (frames), start offset (16)],",
        ";   [filter: cutoff (8.8 high byte), sweep per frame (16, 8.8)]",
        "",
        '        .export sfx_lo, sfx_hi',
        '        .segment "RODATA"',
        "",
    ]
    total = 0
    body = []
    for name, d in zip(ids, defs):
        tracks = effect(name, d)
        lab = name.lower()
        body.append("%s:  .byte %d, %d" % (lab, PRIORITY[name], len(tracks)))
        body.append("        .addr " + ", ".join("%s_t%d" % (lab, k) for k in range(len(tracks))))
        total += 2 + 2 * len(tracks)
        for k, (_, segs) in enumerate(tracks):
            body.append("%s_t%d:" % (lab, k))
            for m in segs:
                b = [m["delay"]] + m["bytes"]
                body.append("        .byte " + ", ".join("$%02X" % x for x in b))
                total += len(b)
            body.append("        .byte $FF")
            total += 1
    lines.append("sfx_lo: .lobytes " + ", ".join(n.lower() for n in ids))
    lines.append("sfx_hi: .hibytes " + ", ".join(n.lower() for n in ids))
    lines += [""] + body + [""]
    open(os.path.join(out, "sfx_data.s"), "w").write("\n".join(lines))
    hdr = ["/* sfx.h - effect ids, generated by tools/gen_sfx.py. Do not edit. */",
           "#ifndef SFX_H", "#define SFX_H", "", "enum {"]
    hdr += ["    %s," % n for n in ids] + ["    SFX_COUNT", "};", "",
            "void sfx_init(void);", "void sfx_play(unsigned char id);   /* sid.s */", "", "#endif", ""]
    open(os.path.join(out, "sfx.h"), "w").write("\n".join(hdr))
    inc = ["; sfx.inc - effect ids, generated by tools/gen_sfx.py. Do not edit."]
    inc += ["%-16s = %d" % (n, i) for i, n in enumerate(ids)] + [""]
    open(os.path.join(out, "sfx.inc"), "w").write("\n".join(inc))
    print("%d effects, %d bytes of scripts" % (len(ids), total + 2 * len(ids)))


if __name__ == "__main__":
    main()
