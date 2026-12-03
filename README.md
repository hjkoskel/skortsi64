# skortsi64

Commodore 64 port of Skortsi (`../scorchinc`), built with cc65 and 6502
assembly. Target: **PAL** C64 (50 Hz); NTSC machines are not supported. See `C64PORTPLAN.md` for the full plan.

## Build and run

```sh
make            # skortsi64.prg, packed skortsi64x.prg, skortsi64.d64
                # (needs cc65, c1541 from VICE, and Exomizer 3)
make run        # start the unpacked program in VICE x64sc, with labels
make runpacked  # start the D64 (packed program) in VICE
make data       # regenerate src/data64.c from ../scorchinc/data.c
make sfx        # regenerate the sound effect scripts from ../scorchinc/sfx.c
make music      # repack the menu music from musicsource/data.asm
```

Load on a real C64 or emulator with `LOAD"SKORTSI64",8` and `RUN`. The
D64 holds two files: `SKORTSI64`, a small boot program that shows the
loading picture (`loading.kla`) with a progress bar, and
`SKORTSI64 GAME`, the packed game, which the boot program loads.

Exomizer is not packaged for Arch/Manjaro any more (the AUR package's
download link is gone), so build it from source:

```sh
git clone https://bitbucket.org/magli143/exomizer.git
make -C exomizer/src exomizer
```

The Makefile uses `exomizer` from the `PATH`, else
`../../tools-src/exomizer/src/exomizer`; set `EXOMIZER=...` for another
place. Without Exomizer the D64 gets the unpacked program.

## Controls

| Action | Joystick (port 2) | Keyboard |
|---|---|---|
| Turn turret | left / right | CRSR ⇔ (SHIFT for left) |
| Power ±10 | up / down | CRSR ⇕ (SHIFT for up) |
| Power ±100 | | `+` / `-` |
| Fire | fire | SPACE / RETURN |
| Next weapon (with ammo) | | `W` / F1 |
| Inventory and items | | `I` |
| Statistics | | `S` |
| System menu (statistics, keys, mass kill, quit game) | | RUN/STOP |
| Menu music on/off (any screen) | | `M` |

In menus, CRSR up/down (or the joystick) moves, fire selects, and left/right
(or `+`/`-`) change values or the shop order.

## Status

Milestones 0–8 of the plan are done, including the interceptor drones,
plus walls. Of milestone 9, the PAL check and the packing are done; a
test on a real C64 is left.

- **Loading picture** (`src/boot/loader.s`, `loading.kla`): the boot file
  (17 blocks) is the loader and the Koala picture, packed by Exomizer.
  - Unpacking puts the picture where VIC-II bank 3 shows it: bitmap at
    $E000 (under the KERNAL ROM), screen colours at $D000 (RAM under the
    I/O area), colour data at $C000, copied to colour RAM by the loader.
    Neither the game file nor the game's unpacking touches those areas.
  - The loader reads the game file byte by byte through the KERNAL and
    fills a progress bar in 60 steps; the file length is built in by the
    Makefile (`tools/gameinfo.py`). Then it starts the game's unpacker,
    as `RUN` would.
  - The bar is drawn into the picture's bitmap under the "LOADING..."
    banner, a character row with its own colours: black outline, brown
    empty, yellow full. A sprite bar hung the load: on the bar's lines
    the sprite DMA and the bitmap's badlines took so many CPU cycles that
    the KERNAL missed bits from the drive.
  - The game turns the screen off as it starts (`hicopy.s`), before it
    copies its code over the picture's bitmap.
  - The menu music plays during the load (below).
  - Tested in VICE with a real 1541 emulated (true drive emulation), in
    real time: the picture comes up, the bar fills through the load, and
    the setup screen appears 89 s after power-on, including VICE's own
    loading of the boot file. A load error turns the border red.
- **Packing** (Exomizer 3.1, `exomizer sfx sys -n`): the game file is a
  self-unpacking program of about 24 KB instead of 42.7 KB: 96 blocks
  instead of 169, so it loads in about half the time with the standard
  1541 loader. (No unpacking effect: it would flicker a corner of the
  loading picture.) It unpacks to the same $0801–$AED4 area and starts the
  game at $080D, the same as `RUN` on the unpacked file. Checked in VICE:
  after unpacking, the code and data at $0840–$70B8, CODE9 at $9000 and
  HICODE at $E000 are byte for byte the same as in the unpacked program.
  The only exceptions are the 2 interrupt-handler bytes that `hw.s` writes
  while running, which differ in the unpacked program too.

- **PAL only:** `hw_init` measures the raster lines per frame (the last
  line is $137 on PAL, $105/$106 on NTSC). On an NTSC machine the game
  says it needs a PAL C64 and stops, because it would run about 20% too
  fast and play out of tune. Tested with VICE in PAL and NTSC mode.

- **Economy and items** (`src/items.s`, scorchinc rules):
  - Cash, with a starting amount set on the setup screen.
  - $10 per point of damage dealt to others. The kill bounty is $40 000
    for a human and $10 000, $20 000 or $30 000 for the three AI types. A
    suicide costs $10 000.
  - Limited ammo for every weapon except missiles. `W` skips empty
    weapons, and an empty weapon falls back to missiles.
  - Items:
    - Shields (light, medium, heavy) take 90%, 95% or 99% of the damage
      until worn down.
    - A parachute stops fall damage over 5 pixels.
    - A battery adds 100 power.
    - Tracer: each shot leaves a dotted trail.
    - Fuel drives the tank one pixel per step and climbs 1-pixel steps.
    - Auto defense: at round start, the AI switches on its best shield,
      parachute and tracer; a human gets the defensive part of the
      inventory.
  - "Unlimited items" gives everyone 99 of everything each round, except
    interceptor drones: 10 per round. With unlimited drones every shot
    could be shot down and a round might never end.
  - The money and item data is one array per field, indexed by player, kept
    out of `Player` (whose layout the assembly code uses); cc65 makes much
    smaller code for `array[player]` than for a struct per player.
  - Interceptor drones (`src/drone.s`, scorchinc rules):
    - A drone hovers above its tank. An enemy shot within 36 pixels and
      in sight is chased, and shot down within 4 pixels: no impact, and
      the drone is used up. Otherwise the drone flies back to its post
      above the tank, drifting with the wind.
    - Explosions destroy drones within radius × 1.08 (at least 8 pixels).
      A plasma blast spares the shooter's own drone (scorchinc docks it).
    - Launched from the inventory ("launch" / "online"), by auto defense,
      and by the AI at the start of its turn. scorchinc's
      `prepare_ai_defenses` also switches on the AI's best shield then,
      and so does this port now.
    - The AI buys drones as a defensive item (desirability 17 000).
    - C64 version:
      - Drones move once per projectile tick, which is two scorchinc
        steps, so the speeds are doubled: chase 6.4 px, return 1.76 px.
      - Each axis moves by up to the speed (scorchinc moves along the
        exact direction). This needs no square root or division per drone
        and tick.
      - The drone is a 15-pixel diamond drawn into the bitmap with the
        trail pixel value: shots fly through it and terrain drops leave
        it alone. A mask restores stars and trails under it when it moves.
      - All 8 sprites are tanks, so the drones are not sprites.
    - Tested in VICE: a human with a drone, a Cyborg AI firing at it, on
      three terrains. The drone shot the missile down each time, and the
      tank was not hit. Each interception leaves 8 debris dots for 5
      steps, with nothing left behind afterwards.
- **Screens** (`src/ui.s`, full-screen text):
  - The shop, at game start and between rounds.
  - The inventory (select a weapon, use items, start driving with fuel).
  - The round-end statistics: kills and money earned this round and this
    game, sorted by earnings, with the choice to go shopping.
  - The statistics, the system menu and the key help.
  - Leaving a text screen redraws the field colours (they are uniform per
    round) instead of saving them.
- **Shield and parachute** are drawn into the tank's sprite. The shield is
  an ellipse around the tank (two for the heavy one), dotted when less than
  half of its strength is left. The parachute is scorchinc's 14 × 10 shape
  above the turret while the tank falls.
- **AI shopping** follows scorchinc:
  - The Shooter buys at random.
  - The Cyborg buys the most desirable thing it can afford, by a table of
    scorchinc's purchase power.
  - The Killer buys weapons, plus up to two defensive items.
  - The AI does not buy the laser or plasma (it only aims ballistic shots),
    and it fires a favourite weapon it has ammo for, else its strongest.
  - Shopping takes 0.2–0.4 s per AI with $50 000.

- **Memory map** (`cfg/skortsi64.cfg`, plan section 4.2): the VIC-II uses
  bank 2, and BASIC and KERNAL ROM are both switched out (`$01 = $35`).
  - $0801–$7FFF: code and data.
  - $8000–$83FF: more code (CODE2).
  - $9000–$9FFF: code (CODE9), then work buffers (BSS9: the napalm's flame
    and frontier lists, 856 bytes). The VIC-II sees character ROM here, but
    the CPU sees RAM and can run code from it. The copied 4 KB image is
    zero-filled, so BSS9 starts at zero.
  - $C000–$CFFF: BSS, then the C stack growing down from $D000.
  - $E000–$FFF9: code (HICODE) under the KERNAL ROM.
  - HICODE and CODE9 arrive in the file's load window at $8400–$B3F9. A
    start-up constructor (`src/hicopy.s`) copies HICODE to $E000, then
    moves CODE9 up to $9000 (backwards, because the two areas overlap), and
    switches the ROMs out.
- **Raster interrupt chain** (`src/hw.s`, own handlers on the hardware IRQ
  vector): a 2-row text HUD with the ROM font, a multicolor bitmap field, sky
  colour bands per character row, and display blanking during screen
  switches.
  - Each colour change is timed into the border, so bands start exactly on
    character rows and the HUD/field split has no broken line.
  - Rows with the same sky colour as the row above take no interrupt.
- **Keyboard** (`src/hw.s`): the frame interrupt scans the few keys the game
  uses straight from the CIA 1 matrix, with key repeat (after 12 frames,
  then every 2 frames, like the joystick), and `hw_key()` hands them to C as
  game input codes.
- **Aiming:** a turn step only rewrites the angle digits (880 cycles,
  0.05 frame). The turret sprite (0.9 frame) is redrawn once the turn key or
  joystick is released, and power keys only rewrite the power digits.
  Redrawing the whole HUD and the sprite for every step took about 4 frames.
- **Text output and the HUD in assembly** (`src/textout.s`): `txt_put`,
  `txt_put_rev`, `txt_fill`, `txt_num`, `hud_draw`, `hud_power` and
  `hud_angle`.
  - A full HUD redraw now takes 7 650 cycles instead of 64 700 (0.39 frame
    instead of 3.3).
  - The code is 529 bytes smaller.
  - The output is byte for byte the same as the C version: compared on screen
    and colour RAM over numbers from −32768 to 32767, all character ranges,
    clipping, and 25 HUD states (every player slot and AI type, extreme
    wind, power and round values, over-long messages).
  - `text.c` checks the struct offsets the HUD code uses at compile time.
- **The bitmap is the terrain map** (`src/bitmap.s`), with all of these in
  assembly:
  - pixel get/put;
  - span fill, including a clipped version for logical coordinates;
  - terrain collapse (`drop`), which starts at the lowest row that changed;
  - a byte-wise collapse for fresh terrain;
  - surface search.
- **Terrain:** generation, a random sky in one solid colour (blue, light
  blue, purple, cyan, dark grey, or black with stars), and ground colours
  that never match the sky or a tank. A new round takes about 2.5 s to
  build on a PAL C64.
  - The sky never has a tank's colour (with 8 players, 8 colours are
    taken): a clash becomes blue, dark grey, black or brown.
  - The raster-bar gradient skies are gone. Their random numbers are still
    drawn (one of the colours becomes the solid sky), so the terrain and
    the games are the same as before. Without per-row sky colours the
    raster interrupt only splits HUD and field, which made the benchmark
    2.8% faster.
  - **Clouds** (`src/clouds.s`): three clouds on sprites 5, 6 and 7, which
    players 6..8 use too (sprite multiplexing). The clouds are at the top
    of the field and the tanks lower down, so a sprite can show a cloud at
    the top and a tank below it in the same frame:
    - The bottom raster interrupt moves the clouds and sets sprites 5..7
      up as clouds for the next frame.
    - Another raster interrupt, 10 lines above the highest tank that shares
      a sprite (the switch itself takes 5-6 lines), sets those sprites back to their tanks (shape, colour,
      position, enable bit). The tank code keeps these in shadow tables
      for that and writes only sprites 0..4 directly.
    - A sprite shows for 21 raster lines from its Y position and cannot be
      reused before, so the clouds are not stretched vertically: 16-row
      shapes, x-expanded to 48 × 16 pixels.
    - A cloud on a shared sprite only shows if it ends above that line. A
      tank that drives up into the cloud band hides that one cloud, never
      itself.
    - Each cloud is multicolor, white with light grey and grey shading, in
      three shapes. Clouds sit behind the hills and in front of the sky and
      stars.
    - Once a frame the clouds move by the wind's drift on shots, wind ×
      20 / 256 pixels a frame. So they always move with the wind of the
      moment, changing winds included, and wrap around at the screen
      edges.
    - Tested with 8 players: all 8 tanks and the 3 clouds on screen
      together.
    - Positions and shapes come from their own random numbers per round:
      the game's sequence is untouched.
  - **Ground shades** (`src/ground.s`): the ground colour comes from each
    4 × 8 pixel cell (screen RAM), so the ground is shaded per cell:
    - wavy strata in three shades: the ground colour and two related
      ones from a list per ground colour (brown: orange, red, ...), never a
      tank's colour;
    - layers one or two cell rows thick, shifted up or down per column by
      a random walk;
    - one cell in 16 is a "rock" in another shade;
    - a cell whose shade is the sky colour of its row gets the plain
      ground colour, so the ground never blends into the sky.
  - The colours stay in place when terrain moves, so craters cut through
    the layers.
  - The pattern comes from its own random generator, started once per
    round from the game's random state without advancing it. Games play
    out exactly as before, and the pattern is drawn the same way after
    every text screen.
- **Tanks:** up to 8 hardware sprites. The sprite shape is rebuilt only when
  the angle changes; settling only moves the sprite.
- **Physics:** additions only (16.8 fixed point), wind, and all 8 wall types.
  A shared `Proj` stepper is used by shots, MIRV warheads and funky particles.
- **All 18 weapons** (`src/shot.s`, `src/weapons.s`):

  | Weapon | C64 version |
  |---|---|
  | Missile, Baby Nuke, Nuke | Fireball drawn into the bitmap with colour RAM cycling, which then becomes the crater |
  | Sand Bomb | Falling cone of loose sand |
  | Rollers | Roll downhill and explode at a stop or a tank |
  | Diggers | Random walkers tunnel through the ground |
  | Funky Bomb/Nuke | Coloured particles, then all impacts explode together, then the big blast |
  | MIRV, Death Head | Split at the apex; the warheads explode together |
  | Napalm, Hot Napalm | Flows downhill (Skortsi's frontier algorithm), burns with flickering flames and colour cycling, damages by distance |
  | Laser | Beam drawn, flashed and carved; damage depends on distance from the beam |
  | Plasma Blast | Raster sky and border flash; heavy damage to everyone else nearby |

- **Damage and deaths:** blast damage like Skortsi. Chain-reaction tank deaths
  go through a queue instead of recursion.
- **AI players** (`src/ai.c`): Shooter, Cyborg and Killer, assigned after
  the humans as in Skortsi.
  - **Aiming:** mostly analytic. The tick physics has an exact closed form, so
    the landing point at the target's height needs one square root, and the
    power for an angle comes from bisection on that formula. For 6 angles, one
    silent real flight checks that terrain doesn't block the shot. The turret
    sweeps on screen while the AI thinks, about 2 s in total.
  - **Personalities:**

    | Type | Target | Aim error | Weapons |
    |---|---|---|---|
    | Shooter | random enemy | ±3°, ±35 power | light |
    | Cyborg | nearest enemy | ±2°, ±18 power | medium |
    | Killer | weakest enemy | none | heavy |

  - **Safety:** every AI keeps a weapon-specific distance from its own blast;
    funky bombs, napalm and rollers spread further than their radius.
  - **Demo mode:** with every player set to AI, the game plays itself, and the
    results screen continues after 5 s.
- **Game flow:** rounds, the round-end table, and the setup screen (players,
  AI players, wind, walls, rounds).
- **Sound** (`src/sid.s`, milestone 8): all 27 effects of scorchinc's
  `sfx.c` on the SID.
  - `tools/gen_sfx.py` (`make sfx`) turns each effect's segments into SID
    note scripts in 50 Hz frames (`src/sfx_data.s`, 946 bytes):
    - frequency register `Hz * 2^24 / 985248` with a per-frame sweep;
    - waveform and pulse width;
    - an ADSR chosen from the envelope type and length;
    - vibrato as a triangle added to the frequency;
    - a low-pass filter sweep: the SID has one filter, so each effect's
      most filtered segment gets it.
  - The SID has no volume per voice, so the one very quiet layer (part of
    the shield sound) is left out.
  - An effect's segments are packed onto at most three tracks, one SID
    voice each.
  - `sfx_play(id)` gives each track a free voice, or takes the voice of
    the lowest-priority effect playing (UI 1, small game sounds 2, weapons
    3, explosions and deaths 4).
  - The driver runs once a frame in the bottom raster interrupt, about
    1.5% of the CPU over the benchmark.
  - When a voice's last note has faded (its release time), the driver
    stops the oscillator (waveform off, frequency 0). A 6581 SID still
    leaks a running oscillator at zero volume, which left a faint whine
    at the last pitch after every effect.
  - The sounds play where scorchinc plays them:
    - menu move, select, back;
    - buy, or error when the order is not possible;
    - weapon switch, items, shield, fuel steps;
    - firing, every weapon, bounces, landing after a fall of more than
      3 pixels;
    - explosions (big from radius 30), tank deaths;
    - the new round fanfare and the win tune.
  - Checked by recording VICE's SID output to a WAV file with every effect
    in turn: each one's length is within one or two frames of the
    original, and the main frequencies match (for example menu move
    880 Hz, error 137 Hz for 140, new round 522 Hz).

- **Music** (`src/music.s`, `src/music_data.s`): "Tykkimarssi" from
  `musicsource/` (a PSID with its ACME player) plays on the menu and the
  other text screens (shop, round end, system menu), and while the game
  loads. `M` turns it off and on, on any screen (`hw.s`, `scan_keys`; the
  setup screen and the keys help say so).
  - `tools/gen_music.py` (`make music`) packs the three note streams: one
    byte per note (note and length as indexes into 16-entry tables per
    voice) instead of two, 1441 bytes instead of 2703. The player is a
    port of `musicsource/player.asm`: pulse waves with sweeping widths,
    the harmony through the low-pass filter, a snare on any voice, hard
    restart. No zero page (the stream pointer is self-modified code).
    Compared with the original `.sid` in VICE's `vsid`: the loudness
    envelopes of the two recordings correlate 0.93 over 10 s.
  - In the game it runs in the bottom raster IRQ after the effect driver,
    only while a text screen is up; on the field its voices go quiet
    (oscillators stopped). It keeps its place, so it goes on where it
    stopped.
  - Menu sounds still play: an effect takes a voice, the music leaves
    that voice alone (it keeps time) and gets it back at its next note.
    The music sets the filter only while no effect uses it.
  - The loader links the same player and data (`cfg/loader.cfg`,
    $C400–$CD45 with the loader) and plays it from a 50 Hz raster IRQ
    through the KERNAL's IRQ vector, in place of the 60 Hz timer IRQ.
    The KERNAL's serial byte transfer runs with interrupts off, so the
    load is not disturbed: tested with true drive emulation in real time,
    the music plays through the whole 66 s load; the game then unpacks
    (about 5 s quiet) and the menu starts the song from the beginning.
  - Size in the game: 1472 bytes of data (below $8000), 434 of code
    (CODE2), 21 of variables.

Weapon turn lengths at real PAL speed, measured with the KERNAL jiffy clock
before the assembly work below (most turns are now shorter; see the CPU
benchmark):

| Weapon | Time |
|---|---|
| Missile | 0.5 s |
| Nuke | 2.7 s |
| MIRV | 3.0 s |
| Heavy Digger | 3.4 s |
| Funky Bomb | 4.4–5.5 s |

Tank deaths add their own explosions to these times.

### Memory

| Area | Used | Free |
|---|---|---|
| Program, $0801–$7FFF (code, read-only data, start-up, music data) | 29.2 KB | 779 bytes |
| CODE2, $8000–$83FF (and the music player) | 664 bytes | 360 bytes |
| CODE9 + BSS9, $9000–$9FFF (`items.s`, napalm buffers) | 2295 + 856 bytes | 945 bytes |
| HICODE, $E000–$FFF9 (`main.c`, `ai.c`, `hw.s`, `textout.s`) | 6948 bytes | 1174 bytes |
| BSS + C stack, $C000–$CFFF | 3331 bytes + 16 bytes of stack at most | 749 bytes |
| Zero page, $02–$7F | 126 bytes (full) | 0 bytes |

Milestone 6 (money, items, shop, inventory, statistics, menus) added
10.8 KB of code, which left 2.6 KB of code space. Moving the weapons,
items, firing, tanks and menus to assembly (below) brought code down to
29.5 KB, with 11.7 KB of code space free. The SID driver and the effect
scripts (milestone 8) then took 1.6 KB, and the interceptor drones 2.3 KB
(the drone code is 1869 bytes); the ground shades, clouds and the menu
music took the rest down to 3.2 KB of code space free now.

The C stack is small because `-Cl` makes local variables static: it only
holds call arguments. The benchmark measures its deepest use (16 bytes) by
filling the free stack area with a pattern first.

A clean-up pass first recovered 2.5 KB with no change in behaviour:
- **Shared line walker** for shot collisions, the laser and the turret line,
  replacing three copies of the Bresenham loop.
- **`turret_pos`:** one call returns both coordinates, with 16-bit math.
- **Damage from the nearest corner** of the tank only: one square root
  instead of four.
- **Simpler laser:** distance and hit are measured while the beam is drawn.
- **Napalm grid code on `unsigned char`:** a step off the edge wraps to 255,
  so one comparison checks both edges.
- **Unused code removed.**

### Assembly for speed and size

The hot paths then moved from C to assembly, with block and line comments.
Each step was kept only if it made the code both faster and smaller:
- **`src/hot.s`:**
  - `proj_step`: projectile tick and the shot-path test; the rare wall
    bounce stays in C as `proj_wall`.
  - `proj_move`: the physics tick, with 32-bit additions.
  - `solid_terrain` and `tank_at_pt`: hit tests.
  - `line_begin` and `line_next`: the line walker.
  - `fill_span`, `disc_fill` and `color_box`: explosions.
  - `cell_color`, `brush` (digger), `spr_rows` (tank sprites), and the
    projectile dots.
- **`src/fastmath.s`:**
  - `umul16`: 16 × 16 multiply, with an 8-bit fast path.
  - `udiv24`: 24 ÷ 8 divide.
  - `isqrt32`, `launch`, and the AI's closed-form landing point `land_x`.
  - `rnd` and `rnd_n`.
  - `fill_ellipse`: terrain generation.
- **`bm_compact`:** takes whole all-sky and all-ground bytes in one step.
- **C fixes:** the digger's and the explosion's `% 10` and `% 6` became
  counters, and the AI computes the turret tip once per angle instead of
  once per bisection step.

Against the C version: code is 1571 bytes smaller and 1559 more bytes are
free in the code areas. The cost is 46 bytes of zero page, which is now
full. All of this is checked by the CPU benchmark below.

### CPU benchmark

`tools/bench.py` builds a benchmark variant (`tools/bench/bench.c`) and runs
it in VICE. Every workload starts from the same seed and terrain, frame waits
are skipped, and CIA 2's timers count cycles. After each workload it also
stores a checksum of the terrain bitmap and the players' positions, health
and state. Equal checksums mean the two builds played the game identically.
`--save`, `--compare` and `--src DIR` compare builds and versions.

Results, in cycles (one PAL frame is 19656), before and after the assembly
work. Every outcome is the same:

| Workload | C version | Now | Change |
|---|---:|---:|---:|
| Terrain + tank placement | 2 278 000 | 1 414 000 | −38% |
| AI, 8 turns | 33 250 000 | 9 326 000 | −72% |
| Missile | 447 000 | 240 000 | −46% |
| Nuke | 2 550 000 | 1 692 000 | −34% |
| Sand bomb | 1 224 000 | 976 000 | −20% |
| Roller | 3 763 000 | 2 602 000 | −31% |
| Heavy digger | 3 655 000 | 2 078 000 | −43% |
| Funky bomb | 6 373 000 | 4 360 000 | −32% |
| Napalm | 1 146 000 | 960 000 | −16% |
| MIRV | 819 000 | 418 000 | −49% |
| Laser | 2 203 000 | 2 004 000 | −9% |
| Walls: wrap, rubber, padded, spring, concrete | | | −37% to −58% |
| Funky bomb with rubber walls | 5 417 000 | 3 282 000 | −39% |
| **Total** | **65 558 000** | **30 756 000** | **−53%** |

These numbers are from the KERNAL layout. Switching the KERNAL out then made
every workload with a split screen another 8.4–9.8% faster (total
30 754 000 → 28 103 000, −8.6%, all outcomes the same). The interrupt
handlers no longer go through the KERNAL's IRQ entry and keyboard scan, and
rows that keep the sky colour take no interrupt. Terrain building gains only
0.7% because its screen is blanked, so only the bottom interrupt runs.

What is left is mostly real work: span filling and column drops in
`bitmap.s`, and the AI's multiply, divide and square root.

### Weapons and items in assembly

`weapons.c` (7.2 KB of code) and `items.c` (3.9 KB) were rewritten in
assembly as `src/weapons.s` and `src/items.s`, with block and line
comments. Struct offsets are shared in `src/game.inc` and checked against
the C structures at compile time in `text.c`. The C originals are kept in
`ref/` for reference; they are not built.

- Each routine does the same work in the same order as the C version,
  including every random number, so games play out exactly as before. The
  benchmark gained workloads for hot napalm, Death Head, the plasma blast,
  and AI shopping with item use and money; all 21 outcomes match the C
  version.
- `sid_trigger`, `drop_range` and `proj_init` moved from `shot.c` to
  `weapons.s`, since the weapons are their main users; C still calls them.
- Prices use a 3-byte table, and one flag byte per shop row says whether it
  is for sale, the AI may buy it, it is defensive, or it is a weapon.

| | C | Assembly | Change |
|---|---:|---:|---:|
| Weapons code (and the three moved functions) | 7673 bytes | 5089 bytes | −2584 |
| Items code and tables | 3932 bytes | 2120 bytes | −1812 |
| All code | 38 633 bytes | 33 992 bytes | −4641 |
| Free code space | 2635 bytes | 7133 bytes | +4498 |

CPU cycles from the benchmark (frame waits skipped, so this is computing
time; in the game, effects that already ran at one step per frame look the
same):

| Workload | C | Assembly | Change |
|---|---:|---:|---:|
| Sand bomb | 881 500 | 647 000 | −27% |
| Roller | 2 370 500 | 2 012 000 | −15% |
| Heavy digger | 1 907 500 | 1 546 600 | −19% |
| Funky bomb | 3 960 400 | 3 438 700 | −13% |
| Napalm | 882 000 | 570 700 | −35% |
| Hot napalm | 4 138 100 | 3 081 500 | −26% |
| Laser | 1 830 300 | 878 100 | −52% |
| Plasma blast | 109 900 | 102 900 | −6% |
| AI shopping for 4 AIs, item use | 5 098 100 | 1 080 000 | −79% |
| **All 21 workloads** | **38 534 000** | **30 308 100** | **−21%** |

MIRV and Death Head change by less than 1%: their time goes into the
projectile steps in `hot.s`, which were already assembly.

### Firing, tanks and menus in assembly

`shot.c`, `tank.c` and `ui.c` followed as `src/shot.s`, `src/tank.s` and
`src/ui.s`; each one was kept because it saved memory. The benchmark gained
three more workloads first: driving with fuel, a nuke among tanks with
parachutes and a shield, and the tank sprite shapes (every tank, shield
ring and the parachute, checksummed from sprite memory). All 24 outcomes
match the C version. The menus are not in the benchmark; a VICE script
through the shop, auto defense, inventory, statistics, system menu, help,
round end and the second shop gave pixel-identical screens for the C and
assembly builds.

| File | C (code + data) | Assembly | Saved |
|---|---:|---:|---:|
| `shot.c` → `shot.s` | 4675 bytes | 3643 bytes | 1032 |
| `tank.c` → `tank.s` | 4240 bytes | 2602 bytes | 1638 |
| `ui.c` → `ui.s` (and `txt_player` from `text.c`) | 5267 bytes | 3790 bytes | 1477 |

Code and read-only data together went from 36 553 to 31 950 bytes; the rest
of the gain is cc65 runtime routines that nothing calls any more. Free code
space went from 7133 to 11 739 bytes.

- The menus print fixed texts inline: `jsr print` followed by the row,
  column, colour and the text, 7 bytes plus the text instead of about 20
  for a C call.
- The two places where C divided a signed number by 2 use an arithmetic
  shift, as cc65 compiles it (it rounds down: −1 / 2 is −1, not 0). That is
  where the parachute sits over the narrowest tank.
- Converting showed a latent bug in `items.s`: the player index from a
  player pointer was one too small when a player's data crossed a page
  boundary. It did not happen in the game's layout; it is fixed.

CPU time against the build before these three (frame waits skipped):

| Workload | Before | After | Change |
|---|---:|---:|---:|
| Missile | 217 700 | 132 200 | −39% |
| Nuke | 1 532 700 | 1 139 200 | −26% |
| Roller | 2 012 900 | 1 681 900 | −16% |
| MIRV | 378 400 | 279 500 | −26% |
| Walls (wrap, rubber, padded, spring, concrete) | | | −22% to −43% |
| Plasma blast | 101 700 | 42 800 | −59% |
| Shop + items | 1 079 900 | 789 700 | −27% |
| Fuel drive | 372 300 | 126 500 | −66% |
| Parachutes + shield | 4 682 200 | 3 221 100 | −31% |
| Tank sprites | 3 926 700 | 1 767 900 | −55% |
| AI, 8 turns | 8 829 500 | 8 126 400 | −8% |
| **All 24 workloads** | **39 303 600** | **31 925 800** | **−19%** |

Most of the gain is in settling the tanks and redrawing their sprites,
which every explosion does.

## Layout

| File | Purpose |
|---|---|
| `src/hw.s` | VIC-II bank and modes, raster IRQ chain on the hardware vectors, frame counter, keyboard matrix scan, joystick |
| `src/bitmap.s` | Bitmap/terrain routines: tables, get/put, span fill, drop |
| `src/main.c` | Setup screen, input, rounds, turn loop, driving with fuel |
| `src/text.c` | Game state and names, player names on screen |
| `src/items.s` | Money, ammo, items, shields, AI shopping (CODE9) |
| `src/ui.s` | Shop, inventory, statistics, round end, system menu, help |
| `src/terrain.c` | Sky, colours, terrain generation |
| `src/ground.s` | Ground colours: wavy strata in three shades, rocks |
| `src/clouds.s` | Clouds on sprites 5..7 (shared with tanks below them), drifting with the wind |
| `src/tank.s` | Tank sprites (turret, shield ring, parachute), placement, settling, driving |
| `src/shot.s` | Weapon table, firing, walls, explosions, damage, deaths |
| `src/weapons.s` | Special weapons: sand, rollers, diggers, funky, napalm, MIRV, laser, plasma; terrain drop, projectile setup |
| `src/drone.s` | Interceptor drones: launch, chase and interception per shot tick, blasts, drawing |
| `src/sid.s` | SID sound effect driver: `sfx_play`, voice allocation, per-frame scripts (raster IRQ) |
| `src/sfx_data.s`, `src/sfx.h`, `src/sfx.inc` | Generated: effect scripts and ids (`tools/gen_sfx.py`) |
| `src/music.s` | Menu music player (game and boot loader), sharing the SID with the effects |
| `src/music_data.s` | Generated: the packed music (`tools/gen_music.py` from `musicsource/data.asm`) |
| `musicsource/` | The music's source: PSID, ACME player and data, preview |
| `src/weapons.h` | Weapon and projectile declarations for the C code |
| `src/game.inc` | Struct offsets, constants and macros for the assembly modules |
| `src/hicopy.s` | Start-up constructor that copies HICODE to $E000 and switches the KERNAL out |
| `src/hot.s` | Hot paths in assembly: projectile step and hit tests, line walker, spans, discs, dots, sprites |
| `src/textout.s` | Text output: strings (PETSCII to screen codes, reverse), spaces, decimal numbers, the game HUD |
| `src/fastmath.s` | Assembly math: multiply, divide, square root, launch speed, AI landing point, random numbers, ellipses |
| `src/math.c` | Tables, sine access, random seed |
| `src/data64.c` | Generated: tank shapes, sine table |
| `tools/gen_data.py` | Generates `src/data64.c` |
| `skortsi64x.prg` | Built: the packed game, `SKORTSI64 GAME` on the D64 |
| `boot.prg` | Built: the boot file `SKORTSI64` (loader + picture, packed) |
| `src/boot/loader.s`, `cfg/loader.cfg` | Boot loader: loading picture, progress bar, loads and starts the game |
| `loading.kla` | Loading picture (Koala Painter format) |
| `tools/gameinfo.py` | Game file length and start address for the boot loader |
| `tools/gen_sfx.py` | Generates the effect scripts from `../scorchinc/sfx.c` |
| `tools/gen_music.py` | Packs the menu music (`make music`) |
| `tools/bench.py`, `tools/bench/bench.c` | CPU benchmark with outcome checksums |
| `tools/vice_drive.py` | Drives VICE through its remote monitor |
| `ref/*.c` | The C versions of `weapons.s`, `items.s`, `shot.s`, `tank.s` and `ui.s`, for reference (not built) |

## cc65 notes

- Build with `-Ors -Cl`. Inlining (`-Oi`) makes the code 3.4 KB larger.
- `-Cl` makes locals static, so large local arrays live in BSS.
- Multi-dimensional array indexing and variable shifts call slow runtime
  helpers. Use lookup tables (`bit_mask`, `row40`) and pointer arithmetic in
  hot code.

### Unsigned arithmetic pitfall

cc65 computes `unsigned char * unsigned char`, and `int` combined with
`unsigned char`, as **unsigned**. That breaks negative results in
multiplications, divisions, comparisons and right shifts. For example,
`(x - r) >> 3` with an `unsigned char r` gives 8191 instead of −1. Cast the
`unsigned char` operands to `int` (or use `int` variables) wherever the
result can be negative.

## Automated testing in VICE

`tools/vice_drive.py skortsi64.prg script.txt` starts x64sc in warp mode with
the remote monitor and runs a script:
- `wait SECONDS`
- `key HEX...` presses keys, given as PETSCII codes, for example `0d`
  RETURN, `1d`/`9d` CRSR right/left, `11`/`91` down/up, `03` RUN/STOP.
  VICE cannot press keys in the matrix from the monitor, so the driver puts
  each key into `key_buf` as a game input code. It finds the address in
  `skortsi64.lbl`, the VICE label file that `make` writes; `make run` also
  loads it into the monitor.
- `shot FILE.png`
- `mem ADDR LEN`
- `mon COMMAND`: any VICE monitor command, for example `ll "labels.txt"`,
  `prof on`, `prof off` or `prof flat 20` (CPU profiler; create labels with
  `cl65 ... -Ln labels.txt`)
- `quit`

Set `WARP=0` to run at real speed, for timing and frame-accurate screenshots.

`tools/keytest.py` tests the keyboard scan without VICE: it runs the built
`scan_keys` and `hw_key` code on a small 6502 interpreter with a simulated
CIA keyboard matrix (keys, SHIFT, joystick 1, key repeat, the key buffer).
