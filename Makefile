# skortsi64 - Commodore 64 build (cc65)
#
#   make            build skortsi64.prg, the packed skortsi64x.prg and
#                   skortsi64.d64: the boot file "skortsi64" (loading
#                   picture, progress bar) and the packed game "skortsi64 game"
#   make run        start in VICE (x64sc), with the VICE labels (skortsi64.lbl)
#   make runpacked  start the packed program from the D64 in VICE
#   make data       regenerate src/data64.c from ../scorchinc/data.c
#   make sfx        regenerate src/sfx_data.s, sfx.h, sfx.inc from ../scorchinc/sfx.c
#   make clean

CL65    ?= cl65
C1541   ?= c1541
X64     ?= x64sc
# Exomizer 3 (https://bitbucket.org/magli143/exomizer, build src/ with make);
# without it the D64 gets the unpacked program
EXOMIZER ?= $(shell command -v exomizer || echo ./exomizer/src/exomizer)
CFG     = cfg/skortsi64.cfg
CFLAGS  = -t c64 -Ors -Cl   # no -Oi: inlining costs 3.4 KB
SRC_C   = src/main.c src/text.c src/terrain.c src/ai.c src/math.c src/data64.c
SRC_S   = src/hw.s src/bitmap.s src/hicopy.s src/hot.s src/fastmath.s src/textout.s src/shot.s src/tank.s src/weapons.s src/items.s src/ui.s src/sid.s src/sfx_data.s src/drone.s src/ground.s src/clouds.s src/music.s src/music_data.s

all: skortsi64.d64

skortsi64.prg: $(SRC_C) $(SRC_S) src/hw.h src/game64.h src/weapons.h src/data64.h src/game.inc src/sfx.h src/sfx.inc $(CFG)
	$(CL65) $(CFLAGS) -C $(CFG) -m skortsi64.map -Ln skortsi64.lbl -o $@ $(SRC_C) $(SRC_S)

# self-unpacking: 44% smaller, so it loads in about half the time
skortsi64x.prg: skortsi64.prg
	@if [ -x "$(EXOMIZER)" ]; then \
	    $(EXOMIZER) sfx sys -n -q -o $@ skortsi64.prg; \
	else \
	    echo "exomizer not found (set EXOMIZER=...): the D64 gets the unpacked program"; \
	    cp skortsi64.prg $@; \
	fi

# boot file: the loader (src/boot/loader.s, at $C400) and loading.kla
# (Koala: bitmap -> $E000, screen -> $D000, colours + background -> $C000)
boot.bin: src/boot/loader.s src/music.s src/music_data.s cfg/loader.cfg skortsi64x.prg tools/gameinfo.py
	$(CL65) -t none -C cfg/loader.cfg $$(python3 -I tools/gameinfo.py skortsi64x.prg) -o $@ src/boot/loader.s src/music.s src/music_data.s

boot.prg: boot.bin loading.kla
	$(EXOMIZER) sfx 0xc400 -n -q -o $@ boot.bin@0xc400 loading.kla@0xe000,2,8000 \
	    loading.kla@0xd000,8002,1000 loading.kla@0xc000,9002,1001

skortsi64.d64: boot.prg skortsi64x.prg
	rm -f $@
	$(C1541) -format skortsi64,64 d64 $@ -write boot.prg skortsi64 \
	    -write skortsi64x.prg "skortsi64 game" >/dev/null

data:
	python3 -I tools/gen_data.py ../scorchinc/data.c src/data64.c

# the menu music, from musicsource/data.asm
music:
	python3 -I tools/gen_music.py musicsource/data.asm src/music_data.s

sfx:
	python3 -I tools/gen_sfx.py ../scorchinc/sfx.c ../scorchinc/sfx.h src/

run: skortsi64.prg
	$(X64) -moncommands skortsi64.lbl -autostart skortsi64.prg

runpacked: skortsi64.d64
	$(X64) -autostart skortsi64.d64

clean:
	rm -f boot.bin boot.prg src/boot/*.o skortsi64.prg skortsi64x.prg skortsi64x.lbl skortsi64.d64 skortsi64.map skortsi64.lbl src/*.o

.PHONY: all data sfx music run runpacked clean
