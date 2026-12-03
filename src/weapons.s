;
; weapons.s - the special weapons (assembly version of weapons.c, which
;             was ported from scorchinc game.c)
;
; The C64 versions keep the game logic of scorchinc and use cheap effects
; (C64PORTPLAN.md 6.4): colour RAM cycling instead of pixel fire, raster
; sky flashes instead of plasma blobs, short explosions for cluster
; weapons. Every routine does the same work in the same order as the C
; version did, including its random numbers, so a game plays out exactly
; as before (tools/bench.py compares the outcomes).
;
;   sand_bomb    a growing cone of loose sand above the impact
;   roller       rolls downhill, explodes at a stop or a tank
;   digger       ten random walkers tunnel through the ground
;   funky        particles fly out of the impact and explode
;   fire_mirv    the shot splits into warheads at the top of its flight
;   napalm       burning liquid flows downhill, then burns
;   fire_laser   a straight beam that cuts terrain and burns tanks
;   fire_plasma  a flash around the shooter that hurts everyone else
;
; Also here, because the weapons are their main users:
;   drop_range   let terrain columns fall after a change (also from C)
;   proj_init    set up a projectile (also from C)
;
; Conventions (cc65): a C function's last argument arrives in A/X, the
; others on the C stack; results come back in A/X. The routines here use
; the cc65 zero page temporaries ptr1, ptr2, tmp1..tmp4 and sreg, which
; any call into C may change: they are reloaded after such calls. Values
; that must live across calls are kept in BSS.
;
        .include "game.inc"
        .include "sfx.inc"
        .macpack longbranch             ; jcs, jne ...: branch, or branch + jmp when far

        .export _sand_bomb, _roller, _digger, _funky, _napalm
        .export _fire_mirv, _fire_laser, _fire_plasma
        .export _drop_range, _proj_init
        .export pinit, pi_x, pi_y, pi_vx, pi_dy     ; for shot.s, tank.s
        .export center, cx, cy, mul_range, rng, solid_at, bx, by, put

        .import popax, pusha, pushax, pusheax   ; cc65 runtime
        .import tosumodax, tosumulax, tosudivax, tosudiveax
        .importzp sp, sreg, ptr1, ptr2, tmp1, tmp2, tmp3, tmp4

        .import _hw_wait_frame                          ; hw.s
        .import _sfx_play                               ; sid.s
        .import _spr_col                                ; clouds.s
        .import drone_tick, intercept_fx, drones_blast  ; drone.s
        .import dt_x, dt_y, dt_sh, bl_x, bl_y, pl_index
        .import _sky_band, _band_count
        .import _settle_tanks, _turret_pos, _tur_x, _tur_y   ; tank.c
        .import _explode_many, _explode_fast, _apply_damage  ; shot.c
        .import _damage_players, _update_tanks_top, _hit_x, _hit_y
        .import _icos, _isin, _row40                    ; math.c
        .import _g, _tank_info, _player_colors          ; C data
        .import _launch, _ln_vx, _ln_dy, _rnd, _rnd_n, mul8   ; fastmath.s
        .importzp ma, mb
        .import _proj_step, _dot_show, _dot_erase, _dots_erase  ; hot.s
        .import _dot_px, _dot_py, _dot_pc, _line_begin, _line_next
        .import cell_ptr, brush_xy
        .importzp _pt_x, _pt_y, cptr
        .import _bm_get, _bm_put, _bm_drop, _bm_lspan   ; bitmap.s
        .importzp _bm_x, _bm_x2, _bm_y, _bm_v, _bm_lx1, _bm_lx2, _bm_ly

MAX_PARTS   = 12                        ; cluster particles (funky, MIRV)
NAP_MAX     = 84                        ; napalm cells
FRONT_MAX   = 64                        ; napalm frontier, a power of two
FLAME_MAX   = 200                       ; napalm flame pixels

; play a sound effect (sid.s)
.macro  sound   id
        lda #id
        jsr _sfx_play
.endmacro

; ===================================================================
        .segment "BSS"

shooter:    .res 2      ; Player * that fired (damage, money, settling)
wx:         .res 2      ; working position: impact, roller, laser start
wy:         .res 2      ;   (wy must follow wx: same_as reads both)
hist:       .res 8      ; roller: the last two positions (x, y, x, y)
bx:         .res 2      ; solid_at: logical point
by:         .res 2
cx:         .res 2      ; center: tank centre
cy:         .res 2
dv_xl:      .res 2      ; drop_v: logical x range and lowest changed row
dv_xr:      .res 2
dv_yb:      .res 2
pi_v:       .res 11     ; pinit sources, see pi_src
pi_x        = pi_v + 0  ;   x, sign of x
pi_y        = pi_v + 3  ;   y, sign of y
pi_vx       = pi_v + 6
pi_dy       = pi_v + 8  ;   pi_v + 10 stays 0
pl_i:       .res 1      ; player loop index
cnt:        .res 1      ; small loop counters
cnt2:       .res 1
rad:        .res 1      ; blast radius
erad:       .res 1      ; explode_imp: radius
last_off:   .res 1      ; col_blocked: column offset tried
dir:        .res 1      ; roller: -1, 0, 1
vxs:        .res 1      ; roller: high byte of vx (its sign)
two:        .res 1      ; roller: 1 when hist holds two positions
tick:       .res 2      ; roller: ticks left
lines:      .res 1      ; sand: rows done
cur:        .res 1      ; sand: cone width
kk:         .res 1      ; sand: rows left this frame
xx:         .res 2      ; sand: current x
xe:         .res 2      ; sand: last x of the row
xs:         .res 10     ; digger: walker columns
ys:         .res 10     ; digger: walker rows
di:         .res 1      ; digger: current walker
steps:      .res 2      ; digger: steps taken
total:      .res 2      ; digger: steps to take
minc:       .res 1      ; digger, napalm: column / row bounds of the change
maxc:       .res 1
minr:       .res 1
maxr:       .res 1
ncl:        .res 1      ; cluster: number of particles
safe:       .res 1      ; fly_cluster: ticks before particles can hit
coff:       .res 1      ; fly_cluster: colour table offset (0 funky, 6 MIRV)
active:     .res 1      ; fly_cluster: particles still flying
ci:         .res 1      ; particle index
cc:         .res 1      ; fly_cluster: colour index (i % 6)
chk:        .res 1      ; fly_cluster: collision test of this particle
mvx:        .res 2      ; MIRV: speed of the main shot
mev:        .res 1      ; MIRV: wall events of the main shot
parts:      .res MAX_PARTS * P_SIZE
part_done:  .res MAX_PARTS
imp_x:      .res MAX_PARTS * 2          ; impacts (int)
imp_y:      .res MAX_PARTS * 2
nimp:       .res 1

; napalm
budget:     .res 1      ; cells to spread
hot:        .res 1      ; 1 = hot napalm
mask:       .res 1      ; flame height mask
burn:       .res 1      ; burn frames
used:       .res 1      ; cells spread so far
attempts:   .res 2
maxatt:     .res 2
sc:         .res 1      ; impact column / row
sy:         .res 1
lx:         .res 1      ; frontier entry being worked on: x, y, left, right
ly:         .res 1
ll:         .res 1
lr:         .res 1
expanded:   .res 1
kq:         .res 1      ; frontier entries left this frame
ex:         .res 1      ; find_edge result
ey:         .res 1
fi:         .res 1      ; find_edge loop
fk:         .res 1      ;   (and flame height loop)
fp_x:       .res 1      ; front_push arguments
fp_y:       .res 1
fp_l:       .res 1
fp_r:       .res 1
fcolx:      .res 1      ; flow_down: column
ni:         .res 1      ; cell index
nr:         .res 1      ; row of the cell
fh:         .res 1      ; flame height
frame:      .res 1
c0:         .res 1      ; colour RAM columns of the napalm: first, count - 1
clen:       .res 1
row:        .res 1      ; colour RAM row
dmg:        .res 4      ; damage sum (unsigned long)
nap_n:      .res 1
nap_c:      .res NAP_MAX
nap_r:      .res NAP_MAX
fr_head:    .res 1
fr_count:   .res 1
fl_n:       .res 1

        .segment "BSS9"                 ; at $9000 after CODE9 (cfg)
fr_x:       .res FRONT_MAX
fr_y:       .res FRONT_MAX
fr_l:       .res FRONT_MAX
fr_r:       .res FRONT_MAX
fl_c:       .res FLAME_MAX
fl_r:       .res FLAME_MAX
fl_v:       .res FLAME_MAX
        .segment "BSS"

; laser and plasma
rng:        .res 2      ; beam length
lx1:        .res 2      ; beam end
ly1:        .res 2
lex:        .res 2      ; last beam point on the field
ley:        .res 2
minx:       .res 2
maxx:       .res 2
maxy:       .res 2
pass:       .res 1
tw2:        .res 1      ; tank half width / height
th2:        .res 1
ddx:        .res 2      ; |beam point - tank centre|
ddy:        .res 2
bdist_lo:   .res MAX_PLAYERS    ; closest beam point to each tank centre
bdist_hi:   .res MAX_PLAYERS
bhit:       .res MAX_PLAYERS    ; beam went through the tank's box
saved:      .res 23     ; plasma: sky bands, band count, border
savedc:     .res 1
border:     .res 1

        .segment "DATA"


; ===================================================================
        .segment "RODATA"

voice_off:  .byte 0, 7, 14                      ; SID register offset per voice
ti7:        .byte 0, 7, 14, 21, 28, 35          ; tank_info offset per tank

; Proj byte <- pi_v byte (10 = always zero): px = x << 8, py = y << 8,
; vx, dy, x, y, prev_x = x, prev_y = y, ticks = 0, events = 0
pi_src:     .byte 10, 0, 1, 2,  10, 3, 4, 5,  6, 7,  8, 9
            .byte 0, 1,  3, 4,  0, 1,  3, 4,  10, 10,  10

parts_lo:
        .repeat MAX_PARTS, I
        .byte <(parts + I * P_SIZE)
        .endrep
parts_hi:
        .repeat MAX_PARTS, I
        .byte >(parts + I * P_SIZE)
        .endrep

cl_colors:  .byte COL_LRED, COL_YELLOW, COL_WHITE, COL_LGREEN, COL_CYAN, COL_LBLUE  ; funky
            .byte COL_WHITE, COL_YELLOW, COL_WHITE, COL_YELLOW, COL_WHITE, COL_YELLOW ; MIRV
fire_colors:.byte COL_YELLOW, COL_ORANGE, COL_LRED, COL_RED
beam_colors:.byte COL_WHITE, COL_YELLOW, COL_LRED, COL_YELLOW
flash:      .byte COL_WHITE, COL_YELLOW, COL_LRED, COL_RED
            .byte COL_LRED, COL_RED, COL_BROWN, COL_BLACK

edge_dc:    .byte 0, $FF, 1, 0                  ; find_edge: below, left, right, above
edge_dr:    .byte 1, 0, 0, $FF
flame_mask: .byte 3, 7                          ; napalm / hot napalm
burn_frames:.byte 40, 60
nap_div_lo: .byte <1000, <625                   ; damage divisor
nap_div_hi: .byte >1000, >625

sq14:                                           ; (i - 14)^2, i = 0..28
        .repeat 29, I
        .byte (I - 14) * (I - 14)
        .endrep

; ===================================================================
        .segment "CODE"

; -------------------------------------------------------------------
; void drop_range(int xl, int xr, int ybot)
;
; Let the terrain columns of logical x xl..xr fall (bm_drop); ybot is the
; lowest row that changed. Columns are clamped to the field, the row to
; 0..183; nothing happens when no column is left.
; drop_v: the same with the arguments in dv_xl, dv_xr, dv_yb.
; -------------------------------------------------------------------
_drop_range:
        sta dv_yb
        stx dv_yb+1
        jsr popax
        sta dv_xr
        stx dv_xr+1
        jsr popax
        sta dv_xl
        stx dv_xl+1
drop_v:
        lda dv_xr+1                     ; c1 = xr >> 1, at most 159
        bmi @none                       ; xr < 0
        lsr
        tax
        lda dv_xr
        ror
        cpx #0
        bne @c1max
        cmp #FIELD_COLS
        bcc @c1ok
@c1max: lda #FIELD_COLS - 1
@c1ok:  sta _bm_x2
        lda dv_xl+1                     ; c0 = xl >> 1, at least 0
        bmi @c0zero
        lsr
        bne @none                       ; c0 >= 256: right of c1
        lda dv_xl
        ror
        cmp _bm_x2
        beq @c0ok
        bcs @none                       ; c0 > c1
        bcc @c0ok
@c0zero:lda #0
@c0ok:  sta _bm_x
        lda dv_yb+1                     ; row: clamp to 0..183
        bmi @y0
        bne @ymax
        lda dv_yb
        cmp #FIELD_ROWS
        bcc @yok
@ymax:  lda #FIELD_ROWS - 1
        bne @yok
@y0:    lda #0
@yok:   sta _bm_y
        jmp _bm_drop
@none:  rts

; drop_cols: drop the columns touched by a digger or napalm, then settle
; the tanks. A = margin m:
;     drop_range(2 * minc - 2m, 2 * maxc + 2m + 1, maxr + m)
drop_cols:
        sta tmp3                        ; m
        asl
        sta tmp4                        ; 2m
        lda #0
        sta dv_xl+1
        sta dv_xr+1
        sta dv_yb+1
        lda minc
        asl
        rol dv_xl+1
        sec
        sbc tmp4
        sta dv_xl
        bcs :+
        dec dv_xl+1
:       lda maxc
        asl
        rol dv_xr+1
        sec                             ; + 1
        adc tmp4
        sta dv_xr
        bcc :+
        inc dv_xr+1
:       lda maxr
        clc
        adc tmp3
        sta dv_yb
        bcc :+
        inc dv_yb+1
:       jsr drop_v
settle: lda shooter                     ; settle_tanks(shooter)
        ldx shooter+1
        jmp _settle_tanks

; -------------------------------------------------------------------
; void proj_init(Proj *pr, int x, int y, int vx, int dy)
;
; pinit: the same for ptr1 = pr, with pi_x, pi_y, pi_vx, pi_dy set.
; Each byte of the Proj comes from pi_v through the table pi_src.
; -------------------------------------------------------------------
_proj_init:
        sta pi_dy
        stx pi_dy+1
        jsr popax
        sta pi_vx
        stx pi_vx+1
        jsr popax
        sta pi_y
        stx pi_y+1
        jsr popax
        sta pi_x
        stx pi_x+1
        jsr popax
        sta ptr1
        stx ptr1+1
pinit:  lda #$7F                        ; sign bytes: $00 or $FF
        cmp pi_x+1                      ; C = 1 when x >= 0
        lda #0
        sbc #0
        sta pi_x+2
        lda #$7F
        cmp pi_y+1
        lda #0
        sbc #0
        sta pi_y+2
        ldy #P_SIZE - 1
@copy:  ldx pi_src,y
        lda pi_v,x
        sta (ptr1),y
        dey
        bpl @copy
        rts

; ptr1 = &parts[X]
part_ptr:
        lda parts_lo,x
        sta ptr1
        lda parts_hi,x
        sta ptr1+1
        rts

; ptr2 = &g.players[pl_i]
player_ptr:
        lda pl_i
        asl
        asl
        asl
        asl
        adc pl_i                        ; * 17 (C = 0)
        adc #<_g
        sta ptr2
        lda #>_g
        adc #0
        sta ptr2+1
        rts

; centre of the tank of player ptr2 -> cx, cy (C tank_center);
; out: X = tank_info offset of the tank
center: ldy #PL_TANK
        lda (ptr2),y
        tax
        lda ti7,x
        tax
        lda _tank_info+TI_W,x           ; x + w / 2
        lsr
        ldy #PL_X
        clc
        adc (ptr2),y
        sta cx
        iny
        lda #0
        adc (ptr2),y
        sta cx+1
        lda _tank_info+TI_H,x           ; y + h / 2
        lsr
        iny
        clc
        adc (ptr2),y
        sta cy
        iny
        lda #0
        adc (ptr2),y
        sta cy+1
        rts

; set terrain pixel (column X, row Y) to A; off the field: ignored
put:    cpx #FIELD_COLS
        bcs @off
        cpy #FIELD_ROWS
        bcs @off
        stx _bm_x
        sty _bm_y
        sta _bm_v
        jmp _bm_put
@off:   rts

; terrain pixel (column X, row Y) -> A, PIX_GROUND off the field;
; sets bm_x, bm_y when on the field
cell:   cpx #FIELD_COLS
        bcs @off
        cpy #FIELD_ROWS
        bcs @off
        stx _bm_x
        sty _bm_y
        jmp _bm_get
@off:   lda #PIX_GROUND
        rts

; is logical point (bx, by) solid (ground, or off the field)? C = 1 yes
; (the C is_bg() negated)
solid_at:
        lda by+1
        bne @yes                        ; y < 0 or y >= 256
        lda by
        cmp #FIELD_ROWS
        bcs @yes
        sta _bm_y
        lda bx+1
        beq @in
        cmp #1
        bne @yes                        ; x < 0 or x >= 512
        lda bx
        cmp #<FIELD_W
        bcs @yes
@in:    lda bx+1
        lsr
        lda bx
        ror
        sta _bm_x
        jsr _bm_get
        cmp #PIX_GROUND
        rts
@yes:   sec
        rts

; ===================================================================
; void sand_bomb(int x, int y, Player *shooter)
;
; From the impact row upwards, rows of a widening cone (3 pixels, one
; more per row) get loose sand on 6/16 of their pixels; 8 rows a frame,
; at most 100 rows, up to the top of the field. Then the columns drop.
; ===================================================================
_sand_bomb:
        sta shooter
        stx shooter+1
        jsr popax
        sta wy                          ; wy: current row (yl)
        stx wy+1
        jsr popax
        sta wx
        stx wx+1
        lda #0
        sta lines
        lda #3
        sta cur
        sound SFX_SAND
@frame: lda wy+1                        ; while (yl >= 0 && lines < 100)
        jmi @done
        lda lines
        cmp #100
        jcs @done
        lda #8
        sta kk
@line:  lda cur                         ; xx = x - cur / 2, xe = x + cur / 2
        lsr
        sta tmp1
        lda wx
        sec
        sbc tmp1
        sta xx
        lda wx+1
        sbc #0
        sta xx+1
        lda wx
        clc
        adc tmp1
        sta xe
        lda wx+1
        adc #0
        sta xe+1
@px:    lda xe                          ; while (xx <= xe)
        cmp xx
        lda xe+1
        sbc xx+1
        bmi @lend
        lda xx+1                        ; 0 <= xx < 320 ?
        beq @in
        cmp #1
        bne @skip
        lda xx
        cmp #<FIELD_W
        bcs @skip
@in:    jsr _rnd                        ; 6 in 16
        and #$0F
        cmp #6
        bcs @skip
        lda xx+1
        lsr
        lda xx
        ror
        tax
        ldy wy
        lda #PIX_GROUND
        jsr put
@skip:  lda xx                          ; xx += 2
        clc
        adc #2
        sta xx
        bcc @px
        inc xx+1
        jmp @px
@lend:  inc lines
        lda wy
        bne :+
        dec wy+1
:       dec wy
        inc cur
        dec kk
        beq @wait
        lda wy+1
        bmi @wait
        lda lines
        cmp #100
        jcc @line
@wait:  jsr _hw_wait_frame
        jmp @frame
@done:  lda cur                         ; drop x - cur/2 - 2 .. x + cur/2 + 2
        lsr
        clc
        adc #2
        sta tmp1
        lda wx
        sec
        sbc tmp1
        sta dv_xl
        lda wx+1
        sbc #0
        sta dv_xl+1
        lda wx
        clc
        adc tmp1
        sta dv_xr
        lda wx+1
        adc #0
        sta dv_xr+1
        lda #FIELD_ROWS - 1             ; sand can fall below the impact
        sta dv_yb
        lda #0
        sta dv_yb+1
        jsr drop_v
        jmp settle

; ===================================================================
; void roller(int x, int y, int vx, const Weapon *w, Player *shooter)
;
; Each tick (at most 520): fall while all four pixels below are free;
; on the ground pick a direction once (downhill, preferring the flight
; direction), then roll while the column ahead is free. It stops (and
; explodes) when blocked, back at one of its last two positions, at a
; tank or at the bottom.
; ===================================================================
_roller:
        sta shooter
        stx shooter+1
        jsr popax                       ; w
        sta ptr1
        stx ptr1+1
        ldy #W_RADIUS
        lda (ptr1),y
        sta rad
        jsr popax                       ; vx: only its sign matters
        stx vxs
        jsr popax                       ; y - 2
        sec
        sbc #2
        sta wy
        txa
        sbc #0
        sta wy+1
        jsr popax                       ; x
        sta wx
        stx wx+1
        ldx #3                          ; first history entry: the start
:       lda wx,x
        sta hist,x
        dex
        bpl :-
        lda #0
        sta dir
        sta two
        sound SFX_ROLLER
        lda #<520
        sta tick
        lda #>520
        sta tick+1
@tick:  lda #0                          ; our own dot must not block us
        jsr _dot_erase
        lda wx                          ; falling: (x-2 .. x+1, y+2) all free
        sec
        sbc #2
        sta bx
        lda wx+1
        sbc #0
        sta bx+1
        lda wy
        clc
        adc #2
        sta by
        lda wy+1
        adc #0
        sta by+1
        lda #4
        sta cnt
@fall:  jsr solid_at
        bcs @land
        inc16 bx
        dec cnt
        bne @fall
        inc16 wy                        ; fall one pixel
        jmp @moved
@land:  lda dir
        bne @roll
        lda #2                          ; choose: flight direction first
        ldx #<-2
        bit vxs
        bpl :+
        lda #<-2
        ldx #2
:       stx kk                          ; (second choice)
        jsr col_blocked
        bcc @pick
        lda kk
        jsr col_blocked
        bcc @pick
        lda #0
        sta last_off
@pick:  lda last_off                    ; dir = offset / 2: 1, -1 or 0
        cmp #$80
        ror
        sta dir
        jsr add_dir
        jmp @moved
@roll:  lda dir                         ; column 3 pixels ahead free?
        asl
        clc
        adc dir
        jsr col_blocked
        jcs @stop
        jsr add_dir
@moved: ldx #0                          ; back at an earlier position?
        jsr same_as
        beq @stop
        lda two
        beq @first
        ldx #4
        jsr same_as
        beq @stop
        ldx #3                          ; forget the oldest
:       lda hist+4,x
        sta hist,x
        dex
        bpl :-
@first: ldx #3
:       lda wx,x
        sta hist+4,x
        dex
        bpl :-
        lda #1
        sta two
        jsr hits_tank
        bcs @stop
        lda wy+1                        ; y >= FIELD_H - 1: bottom
        bmi @draw
        bne @stop
        lda wy
        cmp #FIELD_ROWS - 1
        bcs @stop
@draw:  mov16 _dot_px, wx               ; dot at (x, y - 1)
        lda wy
        sec
        sbc #1
        sta _dot_py
        lda wy+1
        sbc #0
        sta _dot_py+1
        lda #COL_WHITE
        sta _dot_pc
        lda #0
        jsr _dot_show
        jsr _hw_wait_frame
        lda tick
        bne :+
        dec tick+1
:       dec tick
        lda tick
        ora tick+1
        beq @stop
        jmp @tick
@stop:  lda #0
        jsr _dot_erase
        mov16 imp_x, wx
        mov16 imp_y, wy
        lda rad
        jmp explode_one

; x += dir
add_dir:
        lda dir
        ldx #0
        cmp #$80
        bcc :+
        dex
:       clc
        adc wx
        sta wx
        txa
        adc wx+1
        sta wx+1
        rts

; column at x + A (signed), rows y-2 .. y+1: C = 1 when any is solid
; (the C column_free() negated); remembers A in last_off
col_blocked:
        sta last_off
        ldx #0
        cmp #$80
        bcc :+
        dex
:       clc
        adc wx
        sta bx
        txa
        adc wx+1
        sta bx+1
        lda wy
        sec
        sbc #2
        sta by
        lda wy+1
        sbc #0
        sta by+1
        lda #4
        sta cnt2
@row:   jsr solid_at
        bcs @r
        inc16 by
        dec cnt2
        bne @row
        clc
@r:     rts

; Z = 1 when (wx, wy) equals history entry X (0 or 4)
same_as:
        ldy #0
@b:     lda wx,y
        cmp hist,x
        bne @r
        inx
        iny
        cpy #4
        bne @b
@r:     rts

; C = 1 when (wx, wy) is within 2 pixels of a live tank's box:
;     x + 2 >= p->x  and  x - 2 < p->x + w   <=>   (x - p->x + 2) < w + 4
; (unsigned: a negative difference wraps to a large value); y likewise
hits_tank:
        lda #0
        sta pl_i
@p:     lda pl_i
        cmp _g+G_NPLAYERS
        bcs @no
        jsr player_ptr
        ldy #PL_ALIVE
        lda (ptr2),y
        beq @next
        ldy #PL_TANK
        lda (ptr2),y
        tax
        lda ti7,x
        tax                             ; X = tank_info offset
        lda _tank_info+TI_W,x
        ldy #PL_X
        jsr near
        bcs @next
        lda _tank_info+TI_H,x
        ldy #PL_Y
        jsr near
        bcc @yes
@next:  inc pl_i
        jmp @p
@no:    clc
        rts
@yes:   sec
        rts

; C = 0 when 0 <= (wx/wy - player coordinate at Y) + 2 < A + 4; keeps X
; (Y = PL_X compares wx, Y = PL_Y compares wy)
near:   clc
        adc #4
        sta tmp3                        ; size + 4
        lda wx-PL_X,y
        sec
        sbc (ptr2),y
        sta tmp1
        iny
        lda wx-PL_X,y
        sbc (ptr2),y
        sta tmp2
        lda tmp1
        clc
        adc #2
        sta tmp1
        lda tmp2
        adc #0
        bne @out                        ; negative or far right
        lda tmp1
        cmp tmp3
        rts
@out:   sec
        rts

; ===================================================================
; void digger(int x, int y, const Weapon *w, Player *shooter)
;
; Ten walkers start at the impact and take w->param * 20 steps in all,
; 60 a frame, walker by walker: a random direction, into ground only
; (down always works), clearing a plus-shaped brush. Then the columns
; drop.
; ===================================================================
_digger:
        sta shooter
        stx shooter+1
        jsr popax                       ; w
        sta ptr1
        stx ptr1+1
        ldy #W_PARAM
        lda (ptr1),y
        ldx #20
        stx mb
        jsr mul8                        ; total = param * 20
        sta total+1
        lda ma
        sta total
        jsr popax                       ; row r = min(y, 183) (low byte)
        cpx #0
        bmi @r
        bne @rmax
        cmp #FIELD_ROWS
        bcc @r
@rmax:  lda #FIELD_ROWS - 1
@r:     sta maxr
        jsr popax                       ; column c = x >> 1
        stx tmp1
        lsr tmp1
        ror
        sta minc
        sta maxc
        ldx #9
:       lda minc
        sta xs,x
        lda maxr
        sta ys,x
        dex
        bpl :-
        lda #0
        sta steps
        sta steps+1
        sound SFX_DIGGER
@outer: jsr steps_done
        jcs @end
        lda #60
        sta cnt
        lda #0
        sta di
@inner: jsr steps_done
        jcs @wait
        jsr _rnd
        and #3
        ldx di
        cmp #1
        beq @left
        bcc @right
        cmp #3
        beq @down
        lda ys,x                        ; 2: up, if the pixel 2 above is ground
        cmp #2
        bcc @upd
        sbc #2
        tay
        lda xs,x
        jsr gnd
        bne @upd
        ldx di
        dec ys,x
        jmp @step
@right: lda xs,x                        ; 0: right, into ground
        cmp #FIELD_COLS - 1
        bcs @upd
        adc #1
        ldy ys,x
        jsr gnd
        bne @upd
        ldx di
        inc xs,x
        jmp @step
@left:  lda xs,x                        ; 1: left, into ground
        beq @upd
        sec
        sbc #1
        ldy ys,x
        jsr gnd
        bne @upd
        ldx di
        dec xs,x
        jmp @step
@down:  lda ys,x                        ; 3: down, always a step
        cmp #FIELD_ROWS - 2
        bcs @step
        inc ys,x
@step:  inc16 steps
@upd:   ldx di
        lda xs,x                        ; bounds of the change
        cmp minc
        bcs :+
        sta minc
:       cmp maxc
        bcc :+
        sta maxc
:       sta _bm_x
        lda ys,x
        cmp maxr
        bcc :+
        sta maxr
:       sta _bm_y
        jsr brush_xy                    ; hot.s
        ldx di                          ; next walker (i = k % 10)
        inx
        cpx #10
        bcc :+
        ldx #0
:       stx di
        dec cnt
        jne @inner
@wait:  jsr _hw_wait_frame
        jmp @outer
@end:   lda #2
        jmp drop_cols

; C = 1 when steps >= total
steps_done:
        lda steps
        cmp total
        lda steps+1
        sbc total+1
        rts

; Z = 1 when pixel (column A, row Y) is ground
gnd:    sta _bm_x
        sty _bm_y
        jsr _bm_get
        cmp #PIX_GROUND
        rts

; ===================================================================
; Cluster flights (funky bombs, MIRVs): fly ncl particles of parts[]
; until each one hits or leaves the field. Particles test for hits only
; after A ticks; X = colour table offset. Impacts go to imp_x/imp_y.
; ===================================================================
fly_cluster:
        sta safe
        stx coff
        lda #0
        sta nimp
        ldx #MAX_PARTS - 1
:       sta part_done,x
        dex
        bpl :-
        jsr _update_tanks_top
        lda shooter                     ; (drones: whose particles)
        jsr pl_index
        sta dt_sh
        lda ncl
        sta active
@frame: lda active
        jeq @end
        jsr _dots_erase
        lda #0
        sta ci
@step:  ldx ci
        cpx ncl
        jcs @draw
        lda part_done,x
        jne @snext
        jsr part_ptr
        ldy #P_TICKS+1                  ; ticks >= safe: PH_POINT
        lda (ptr1),y
        bne @point
        dey
        lda (ptr1),y
        cmp safe
        lda #PH_NONE
        bcc @chk
@point: lda #PH_POINT
@chk:   sta chk
        lda ptr1
        ldx ptr1+1
        jsr pushax
        lda chk
        jsr _proj_step
        cmp #PS_FLY
        bne @end1
        ldx ci                          ; flying: enemy drones near it?
        jsr part_ptr
        ldy #P_X
        lda (ptr1),y
        sta dt_x
        iny
        lda (ptr1),y
        sta dt_x+1
        iny
        lda (ptr1),y
        sta dt_y
        iny
        lda (ptr1),y
        sta dt_y+1
        jsr drone_tick
        bcc @snext
        ldx ci                          ; shot down: no impact
        inc part_done,x
        dec active
        jsr intercept_fx
        jmp @snext
@end1:
        ldx ci
        inc part_done,x
        dec active
        cmp #PS_HIT
        bne @snext
        lda nimp
        asl
        tax
        lda _hit_x
        sta imp_x,x
        lda _hit_x+1
        sta imp_x+1,x
        lda _hit_y
        sta imp_y,x
        lda _hit_y+1
        sta imp_y+1,x
        inc nimp
@snext: inc ci
        jmp @step
@draw:  lda #0
        sta ci
        sta cc
@dl:    ldx ci
        cpx ncl
        bcs @wait
        lda part_done,x
        bne @dn
        jsr part_ptr
        ldy #P_X
        lda (ptr1),y
        sta _dot_px
        iny
        lda (ptr1),y
        sta _dot_px+1
        iny
        lda (ptr1),y
        sta _dot_py
        iny
        lda (ptr1),y
        sta _dot_py+1
        lda cc
        clc
        adc coff
        tax
        lda cl_colors,x
        sta _dot_pc
        lda ci
        jsr _dot_show
@dn:    inc ci
        inc cc
        lda cc
        cmp #6
        bcc @dl
        lda #0
        sta cc
        beq @dl
@wait:  jsr _hw_wait_frame
        jmp @frame
@end:   jmp _dots_erase

; explosions: explode_many(imp_x, imp_y, nimp, radius, shooter)
explode_fast_imp:                       ; A = radius: all impacts, short
        ldx #1
        jsr explode_imp
        lda #0
        sta _explode_fast
        rts
explode_one:                            ; A = radius: one at imp_x[0], imp_y[0]
        ldx #1
        stx nimp
        dex
explode_imp:                            ; A = radius, X = explode_fast
        stx _explode_fast
        sta erad
        lda #<imp_x
        ldx #>imp_x
        jsr pushax
        lda #<imp_y
        ldx #>imp_y
        jsr pushax
        lda nimp
        jsr pusha
        lda erad
        jsr pusha
        lda shooter
        ldx shooter+1
        jmp _explode_many

; ===================================================================
; void funky(int x, int y, const Weapon *w, Player *shooter)
;
; w->param particles launched from 2 pixels above the impact at random
; power (0..499) and angle (20..159); small explosions where they land,
; then a big one (5 * param) at the impact.
; ===================================================================
_funky:
        sta shooter
        stx shooter+1
        jsr popax                       ; w
        sta ptr1
        stx ptr1+1
        ldy #W_PARAM
        lda (ptr1),y
        sta ncl
        jsr popax
        sta wy
        stx wy+1
        jsr popax
        sta wx
        stx wx+1
        sound SFX_FUNKY
        lda #0
        sta ci
@part:  lda ci
        cmp ncl
        bcs @fly
        jsr _rnd                        ; launch(rnd() % 500, 20 + rnd_n(140))
        jsr pushax
        lda #<500
        ldx #>500
        jsr tosumodax
        jsr pushax
        lda #140
        jsr _rnd_n
        clc
        adc #20
        ldx #0
        jsr _launch
        mov16 pi_x, wx                  ; proj_init(&parts[i], x, y - 2, vx, dy)
        lda wy
        sec
        sbc #2
        sta pi_y
        lda wy+1
        sbc #0
        sta pi_y+1
        mov16 pi_vx, _ln_vx
        mov16 pi_dy, _ln_dy
        ldx ci
        jsr part_ptr
        jsr pinit
        inc ci
        jmp @part
@fly:   lda #3                          ; hits after 3 ticks, funky colours
        ldx #0
        jsr fly_cluster
        lda #15
        jsr explode_fast_imp
        mov16 imp_x, wx
        mov16 imp_y, wy
        lda ncl                         ; radius 5 * param
        asl
        asl
        adc ncl
        jmp explode_one

; ===================================================================
; void fire_mirv(Player *p, const Weapon *w, Proj *m)
;
; At the top of the flight the shot m splits into w->param warheads,
; spaced 102/256 px per tick in x speed around its own, falling from
; there; they explode together.
; ===================================================================
_fire_mirv:
        sta ptr1
        stx ptr1+1
        ldy #P_X                        ; start point, speed, wall events of m
        lda (ptr1),y
        sta pi_x
        iny
        lda (ptr1),y
        sta pi_x+1
        iny
        lda (ptr1),y
        sta pi_y
        iny
        lda (ptr1),y
        sta pi_y+1
        ldy #P_VX
        lda (ptr1),y
        sta mvx
        iny
        lda (ptr1),y
        sta mvx+1
        ldy #P_EVENTS
        lda (ptr1),y
        sta mev
        jsr popax                       ; w
        sta ptr1
        stx ptr1+1
        ldy #W_RADIUS
        lda (ptr1),y
        sta rad
        iny
        lda (ptr1),y
        sta ncl
        jsr popax                       ; p
        sta shooter
        stx shooter+1
        lda #51                         ; vx = m->vx - 102 * n / 2
        sta mb
        lda ncl
        jsr mul8
        sta tmp1
        lda mvx
        sec
        sbc ma
        sta pi_vx
        lda mvx+1
        sbc tmp1
        sta pi_vx+1
        lda #G_TICK / 2
        sta pi_dy
        lda #0
        sta pi_dy+1
        lda #0
        jsr _dot_erase
        sound SFX_MIRV
        lda #0
        sta ci
@war:   ldx ci
        cpx ncl
        bcs @fly
        jsr part_ptr
        jsr pinit
        ldy #P_EVENTS
        lda mev
        sta (ptr1),y
        lda pi_vx
        clc
        adc #102
        sta pi_vx
        bcc :+
        inc pi_vx+1
:       inc ci
        jmp @war
@fly:   lda #0                          ; hits at once, MIRV colours
        ldx #6
        jsr fly_cluster
        lda rad
        jmp explode_fast_imp

; ===================================================================
; void napalm(int x, int y, const Weapon *w, Player *shooter)
;
; 1. Spread: w->param cells of burning liquid flow from the impact
;    (scorchinc's frontier algorithm, in terrain columns): a frontier
;    entry (x, y, left, right) flows down from its left or right end if
;    it can, else widens sideways, else rises; 4 entries a frame. When
;    the frontier is empty, any free neighbour of a cell starts a new one.
; 2. Burn: 40 (60 hot) frames of flickering flames above the surface
;    cells, colour RAM cycling over the area.
; 3. Damage: scorchinc damage_napalm: for each tank the sum of
;    (200 - d^2)^2 over the cells within d^2 <= 200 of its centre,
;    divided by 1000 (625 hot).
; 4. The cells become sky, colours orange, the columns drop.
; ===================================================================
_napalm:
        sta shooter
        stx shooter+1
        jsr popax                       ; w
        sta ptr1
        stx ptr1+1
        ldy #W_PARAM
        lda (ptr1),y
        sta budget
        ldx #12
        stx mb
        jsr mul8                        ; max_attempts = budget * 12
        sta maxatt+1
        lda ma
        sta maxatt
        ldx #0                          ; hot = budget > 40
        lda budget
        cmp #41
        bcc :+
        inx
:       stx hot
        lda flame_mask,x
        sta mask
        lda burn_frames,x
        sta burn
        jsr popax                       ; impact row: y clamped to 0..183
        cpx #0
        bmi @y0
        bne @ymax
        cmp #FIELD_ROWS
        bcc @yok
@ymax:  lda #FIELD_ROWS - 1
        bne @yok
@y0:    lda #0
@yok:   sta sy
        jsr popax                       ; impact column: x >> 1
        stx tmp1
        lsr tmp1
        ror
        sta sc
        lda #0
        sta nap_n
        sta fr_head
        sta fr_count
        sta attempts
        sta attempts+1
        lda #1
        sta used
        ldx sc                          ; the impact cell, forced
        ldy sy
        lda #1
        jsr nap_add
        lda sc
        ldy sy
        jsr push_cell
        ldx sc                          ; open its left, right and top
        dex
        ldy sy
        lda #PIX_SKY
        jsr put
        ldx sc
        inx
        ldy sy
        lda #PIX_SKY
        jsr put
        ldx sc
        ldy sy
        dey
        lda #PIX_SKY
        jsr put

        ; ---- 1. spread ----
@spread:lda used                        ; while (used < budget
        cmp budget
        jcs @spread_end
        lda attempts                    ;        && attempts++ < max_attempts)
        cmp maxatt
        lda attempts+1
        sbc maxatt+1
        inc16 attempts                  ; (inc keeps C)
        jcs @spread_end
        lda fr_count
        bne @front
        jsr find_edge                   ; empty frontier: restart at an edge
        jcc @spread_end
        ldx ex
        ldy ey
        lda #0
        jsr nap_add
        beq :+
        inc used
:       lda ex
        ldy ey
        jsr push_cell
@front: lda #4
        sta kq
@fk:    lda fr_count
        jeq @fwait
        lda used
        cmp budget
        jcs @fwait
        ldx fr_head                     ; take the oldest entry
        lda fr_x,x
        sta lx
        lda fr_y,x
        sta ly
        lda fr_l,x
        sta ll
        lda fr_r,x
        sta lr
        inx
        txa
        and #FRONT_MAX - 1
        sta fr_head
        dec fr_count
        lda #0
        sta expanded
        ldx ll                          ; flow down from the left end
        jsr flow_down
        jcs @fnext
        ldx lr                          ; or from the right end
        jsr flow_down
        jcs @fnext
        ldx ll                          ; else widen to the left
        dex
        ldy ly
        lda #0
        jsr nap_add
        beq @sr
        dec ll
        inc used
        inc expanded
@sr:    lda used                        ; and to the right
        cmp budget
        bcs @up
        ldx lr
        inx
        ldy ly
        lda #0
        jsr nap_add
        beq @up
        inc lr
        inc used
        lda #1
        sta expanded
@up:    lda expanded                    ; else rise
        bne @push
        ldx lx
        ldy ly
        dey
        jsr cell
        cmp #PIX_GROUND
        bcs @fnext
        ldx lx
        ldy ly
        dey
        lda #0
        jsr nap_add
        beq @fnext
        lda lx
        ldy ly
        dey
        jsr push_cell
        inc used
@push:  lda lx                          ; the entry, widened, goes back
        sta fp_x
        lda ly
        sta fp_y
        lda ll
        sta fp_l
        lda lr
        sta fp_r
        jsr front_push
@fnext: dec kq
        jne @fk
@fwait: jsr _hw_wait_frame
        jmp @spread
@spread_end:
        lda nap_n
        bne :+
        rts
:       lda nap_c                       ; bounds of the cells
        sta minc
        sta maxc
        lda nap_r
        sta minr
        sta maxr
        ldx nap_n
@mm:    dex
        beq @mmdone
        lda nap_c,x
        cmp minc
        bcs :+
        sta minc
:       cmp maxc
        bcc :+
        sta maxc
:       lda nap_r,x
        cmp minr
        bcs :+
        sta minr
:       cmp maxr
        bcc @mm
        sta maxr
        bcs @mm
@mmdone:

        ; ---- 2. burn ----
        sound SFX_NAPALM
        lda #0
        sta fl_n
        sta frame
        lda minc                        ; colour RAM columns
        lsr
        lsr
        sta c0
        lda maxc
        lsr
        lsr
        sec
        sbc c0
        sta clen
@burn:  jsr flames_erase
        lda #PIX_FX
        sta _bm_v
        lda #0
        sta ni
@cell:  ldx ni
        cpx nap_n
        bcs @colors
        lda nap_c,x                     ; (cells are always on the field)
        sta _bm_x
        lda nap_r,x
        sta nr
        beq @flame
        tay                             ; only the surface burns
        dey
        sty _bm_y
        jsr _bm_get
        cmp #PIX_FX
        beq @cnext
@flame: jsr _rnd                        ; flame height 0..3 (0..7 hot)
        and mask
        sta fh
        lda #1
        sta fk
@fl:    lda fh                          ; for k = 1 .. h
        cmp fk
        bcc @cnext
        lda fl_n
        cmp #FLAME_MAX
        bcs @cnext
        lda nr                          ; row r - k >= 0
        cmp fk
        bcc @cnext
        sbc fk
        sta _bm_y
        jsr _bm_get
        cmp #PIX_GROUND
        bcs @cnext
        ldx fl_n                        ; remember the pixel, set it to fire
        sta fl_v,x
        lda _bm_x
        sta fl_c,x
        lda _bm_y
        sta fl_r,x
        inc fl_n
        jsr _bm_put
        inc fk
        bne @fl
@cnext: inc ni
        jmp @cell
@colors:lda minr                        ; rows (minr + 8) / 8 .. (maxr + 16) / 8
        clc
        adc #8
        lsr
        lsr
        lsr
        sta row
@crow:  lda maxr
        clc
        adc #16
        lsr
        lsr
        lsr
        cmp row
        bcc @cdone
        lda row
        cmp #2                          ; not over the HUD
        bcc @cnr
        clc                             ; fire_colors[(frame + row) & 3]
        adc frame
        and #3
        tax
        lda fire_colors,x
        jsr cram_fill
@cnr:   inc row
        bne @crow
@cdone: jsr _hw_wait_frame
        lda frame
        and #7
        bne @nf
        jsr _rnd                        ; (the C version's crackle sound took a
                                        ;  random number here: kept, so games
                                        ;  play out as before)
@nf:    inc frame
        lda frame
        cmp burn
        bcs :+
        jmp @burn
:       jsr flames_erase

        ; ---- 3. damage ----
        lda #0
        sta pl_i
@dp:    lda pl_i
        cmp _g+G_NPLAYERS
        bcc :+
        jmp @ddone
:       jsr player_ptr
        ldy #PL_ALIVE
        lda (ptr2),y
        bne :+
        jmp @dnext
:       jsr center
        lda #0
        sta dmg
        sta dmg+1
        sta dmg+2
        sta dmg+3
        sta ni
@dk:    ldx ni
        cpx nap_n
        jcs @dapply
        lda #0                          ; dx = cx - (2c + 1), -14..14 ?
        sta tmp2
        lda nap_c,x
        asl
        rol tmp2
        ora #1
        sta tmp1
        lda cx
        sec
        sbc tmp1
        sta tmp1
        lda cx+1
        sbc tmp2
        sta tmp2
        lda tmp1
        clc
        adc #14
        sta tmp3                        ; dx + 14
        lda tmp2
        adc #0
        bne @knext
        lda tmp3
        cmp #29
        bcs @knext
        lda cy                          ; dy = cy - r, -14..14 ?
        sec
        sbc nap_r,x
        sta tmp1
        lda cy+1
        sbc #0
        sta tmp2
        lda tmp1
        clc
        adc #14
        tay                             ; dy + 14
        lda tmp2
        adc #0
        bne @knext
        cpy #29
        bcs @knext
        lda sq14,y                      ; d^2 = dx^2 + dy^2 <= 200 ?
        ldy tmp3
        clc
        adc sq14,y
        bcs @knext
        cmp #201
        bcs @knext
        eor #$FF                        ; 200 - d^2
        sec
        adc #200
        sta mb
        jsr mul8                        ; (200 - d^2)^2: A = high, ma = low
        tax
        lda ma
        clc
        adc dmg
        sta dmg
        txa
        adc dmg+1
        sta dmg+1
        bcc @knext
        inc dmg+2
        bne @knext
        inc dmg+3
@knext: inc ni
        jmp @dk
@dapply:lda pl_i                        ; apply_damage(i, dmg / div, shooter)
        jsr pusha
        lda dmg+2
        sta sreg
        lda dmg+3
        sta sreg+1
        lda dmg
        ldx dmg+1
        jsr pusheax
        lda #0
        sta sreg
        sta sreg+1
        ldx hot
        lda nap_div_lo,x
        pha
        lda nap_div_hi,x
        tax
        pla
        jsr tosudiveax
        jsr pushax
        lda shooter
        ldx shooter+1
        jsr _apply_damage
@dnext: inc pl_i
        jmp @dp

        ; ---- 4. clean up ----
@ddone: lda #0
        sta ni
@clr:   ldx ni
        cpx nap_n
        bcs @orange
        ldy nap_r,x
        lda nap_c,x
        tax
        lda #PIX_SKY
        jsr put
        inc ni
        bne @clr
@orange:lda #2
        sta row
:       lda #COL_ORANGE
        jsr cram_fill
        inc row
        lda row
        cmp #25
        bcc :-
        lda #1
        jmp drop_cols

; colour RAM row `row`, columns c0 .. c0 + clen := A
cram_fill:
        pha
        lda row
        asl
        tax
        lda _row40,x
        clc
        adc c0
        sta ptr1
        lda _row40+1,x
        adc #>CRAM
        sta ptr1+1
        pla
        ldy clen
:       sta (ptr1),y
        dey
        bpl :-
        rts

; add napalm cell (column X, row Y) if it is on the field, not napalm
; already, there is room, and it is free (A = force: any pixel); the
; pixel turns to PIX_FX. Out: A = 1 (Z = 0) added, A = 0 (Z = 1) not.
nap_add:
        sta tmp4                        ; force
        stx tmp1
        sty tmp2
        jsr cell
        ldx tmp1
        cpx #FIELD_COLS
        bcs @no
        ldy tmp2
        cpy #FIELD_ROWS
        bcs @no
        ldx nap_n
        cpx #NAP_MAX
        bcs @no
        cmp #PIX_FX
        beq @no
        ldy tmp4
        bne @ok
        cmp #PIX_GROUND
        bcs @no
@ok:    lda #PIX_FX                     ; (bm_x, bm_y set by cell)
        sta _bm_v
        jsr _bm_put
        ldx nap_n
        lda tmp1
        sta nap_c,x
        lda tmp2
        sta nap_r,x
        inc nap_n
        lda #1
        rts
@no:    lda #0
        rts

; frontier entry (A, Y, A, A): a single cell
push_cell:
        sta fp_x
        sta fp_l
        sta fp_r
        sty fp_y
; frontier entry (fp_x, fp_y, fp_l, fp_r) at the end of the ring, if room
front_push:
        lda fr_count
        cmp #FRONT_MAX
        bcs @r
        adc fr_head                     ; C = 0
        and #FRONT_MAX - 1
        tax
        lda fp_x
        sta fr_x,x
        lda fp_y
        sta fr_y,x
        lda fp_l
        sta fr_l,x
        lda fp_r
        sta fr_r,x
        inc fr_count
@r:     rts

; napalm flowing down at column X below row ly: when (X, ly + 1) is free,
; add it (and a frontier entry) and return C = 1; else C = 0
flow_down:
        stx fcolx
        ldy ly
        iny
        jsr cell
        cmp #PIX_GROUND
        bcs @no
        ldx fcolx
        ldy ly
        iny
        lda #0
        jsr nap_add
        beq @done
        lda fcolx
        ldy ly
        iny
        jsr push_cell
        inc used
@done:  sec
        rts
@no:    clc
        rts

; first free neighbour (below, left, right, above) of any napalm cell
; -> ex, ey and C = 1; C = 0 when there is none
find_edge:
        lda #0
        sta fi
@i:     ldx fi
        cpx nap_n
        bcs @none
        lda #0
        sta fk
@k:     ldx fi
        ldy fk
        lda nap_c,x
        clc
        adc edge_dc,y
        sta ex
        lda nap_r,x
        clc
        adc edge_dr,y
        sta ey
        tay
        ldx ex
        jsr cell
        cmp #PIX_GROUND
        bcc @found
        inc fk
        lda fk
        cmp #4
        bcc @k
        inc fi
        bne @i
@none:  clc
        rts
@found: sec
        rts

; restore the pixels under the flames
flames_erase:
        ldx fl_n
        beq @r
        dex
        stx fl_n
        lda fl_c,x
        sta _bm_x
        lda fl_r,x
        sta _bm_y
        lda fl_v,x
        sta _bm_v
        jsr _bm_put
        jmp flames_erase
@r:     rts

; ===================================================================
; void fire_laser(Player *p)
;
; A beam from the muzzle, power * 0.36 pixels long (at least 32), along
; the turret. Pass 0 draws it (clipped to the field) and measures each
; tank: inside its box (+1 px) means hit, and the distance estimate
; max + min / 2 to the closest beam point. Passes 1-16 flash the colour
; RAM, pass 17 carves a 3 pixel wide tunnel. Damage (scorchinc):
; 880 - 24 * distance, at least 500.
; ===================================================================
_fire_laser:
        sta shooter
        stx shooter+1
        sta ptr2
        stx ptr2+1
        ldy #PL_POWER+1                 ; range = power * 36 / 100
        lda (ptr2),y
        tax
        dey
        lda (ptr2),y
        jsr pushax
        lda #36
        ldx #0
        jsr tosumulax
        jsr pushax
        lda #100
        ldx #0
        jsr tosudivax
        cpx #0
        bne :+
        cmp #32
        bcs :+
        lda #32
:       sta rng
        stx rng+1
        lda shooter                     ; turret_pos(p, 2): the muzzle
        ldx shooter+1
        jsr pushax
        lda #2
        jsr _turret_pos
        mov16 wx, _tur_x                ; x0, y0
        mov16 wy, _tur_y
        mov16 lex, wx
        mov16 minx, wx
        mov16 maxx, wx
        mov16 ley, wy
        mov16 maxy, wy
        jsr angle                       ; x1 = x0 + cos * range >> 8
        jsr _icos
        jsr mul_range
        clc
        adc wx
        sta lx1
        txa
        adc wx+1
        sta lx1+1
        jsr angle                       ; y1 = y0 - sin * range >> 8
        jsr _isin
        jsr mul_range
        sta tmp1
        stx tmp2
        lda wy
        sec
        sbc tmp1
        sta ly1
        lda wy+1
        sbc tmp2
        sta ly1+1
        ldx #MAX_PLAYERS - 1
:       lda #$FF
        sta bdist_lo,x
        sta bdist_hi,x
        lda #0
        sta bhit,x
        dex
        bpl :-
        sound SFX_LASER
        lda #0
        sta pass
@pass:  pushv wx                        ; line_begin(x0, y0, end)
        pushv wy
        lda pass
        beq @full
        pushv lex                       ; later passes: to the clipped end
        lda ley
        ldx ley+1
        jmp @lb
@full:  pushv lx1
        lda ly1
        ldx ly1+1
@lb:    jsr _line_begin
@pt:    jsr _line_next
        tax
        bne :+
        jmp @pend
:       lda _pt_x+1                     ; on the field?
        beq @xok
        cmp #1
        bne @out
        lda _pt_x
        cmp #<FIELD_W
        bcs @out
@xok:   lda _pt_y+1
        bne @out
        lda _pt_y
        cmp #FIELD_ROWS
        bcc :+
@out:   jmp @pend
:       lda pass
        beq @p0
        cmp #17
        bcs @carve
        and #3                          ; flash
        tax
        lda beam_colors,x
        pha
        jsr pt_cptr
        pla
        ldy #0
        sta (cptr),y
        jmp @pt
@carve: lda #PIX_SKY                    ; 3 x 3 pixels of sky
        sta _bm_v
        lda _pt_x
        sec
        sbc #1
        sta _bm_lx1
        lda _pt_x+1
        sbc #0
        sta _bm_lx1+1
        lda _pt_x
        clc
        adc #1
        sta _bm_lx2
        lda _pt_x+1
        adc #0
        sta _bm_lx2+1
        lda _pt_y
        sec
        sbc #1
        sta _bm_ly
        lda _pt_y+1
        sbc #0
        sta _bm_ly+1
        jsr _bm_lspan                   ; (keeps lx1, lx2, ly, v)
        inc16 _bm_ly
        jsr _bm_lspan
        inc16 _bm_ly
        jsr _bm_lspan
        jsr pt_cptr
        lda #COL_ORANGE
        ldy #0
        sta (cptr),y
        jmp @pt

@p0:    mov16 lex, _pt_x                ; pass 0: draw and measure
        mov16 ley, _pt_y
        slt16 _pt_x, minx
        bpl :+
        mov16 minx, _pt_x
:       slt16 maxx, _pt_x
        bpl :+
        mov16 maxx, _pt_x
:       slt16 maxy, _pt_y
        bpl :+
        mov16 maxy, _pt_y
:       lda _pt_x+1
        lsr
        lda _pt_x
        ror
        tax
        ldy _pt_y
        lda #PIX_FX
        jsr put
        lda #0
        sta pl_i
@tk:    lda pl_i
        cmp _g+G_NPLAYERS
        bcc :+
        jmp @pt
:       jsr player_ptr
        ldy #PL_ALIVE
        lda (ptr2),y
        bne :+
        jmp @tnext
:       jsr center                      ; X = tank_info offset
        lda _tank_info+TI_W,x
        lsr
        sta tw2
        lda _tank_info+TI_H,x
        lsr
        sta th2
        ldx #0                          ; ddx = |pt_x - cx|
        jsr absdiff
        ldx #2                          ; ddy = |pt_y - cy|
        jsr absdiff
        lda ddx+1                       ; in the box: dx <= w/2 + 1, dy <= h/2 + 1
        ora ddy+1
        bne @far
        lda tw2
        clc
        adc #1
        cmp ddx
        bcc @far
        lda th2
        clc
        adc #1
        cmp ddy
        bcc @far
        ldx pl_i
        lda #1
        sta bhit,x
@far:   ldx #0                          ; distance: dx > dy ? dx + dy/2 : dy + dx/2
        lda ddy
        cmp ddx
        lda ddy+1
        sbc ddx+1
        bcc :+
        ldx #2
:       jsr halfsum
@dmin:  ldx pl_i                        ; keep the smallest
        lda tmp1
        cmp bdist_lo,x
        lda tmp2
        sbc bdist_hi,x
        bcs @tnext
        lda tmp1
        sta bdist_lo,x
        lda tmp2
        sta bdist_hi,x
@tnext: inc pl_i
        jmp @tk

@pend:  lda pass                        ; one frame per flash pass
        beq @pn
        cmp #17
        bcs @pn
        jsr _hw_wait_frame
@pn:    inc pass
        lda pass
        cmp #18
        bcs :+
        jmp @pass
:       lda #0                          ; damage the tanks hit
        sta pl_i
@dm:    lda pl_i
        cmp _g+G_NPLAYERS
        bcs @drop
        tax
        lda bhit,x
        beq @dmn
        txa
        jsr pusha
        ldx pl_i
        lda bdist_hi,x
        bne @d500
        lda bdist_lo,x
        cmp #16
        bcs @d500
        ldx #24                         ; 880 - distance * 24
        stx mb
        jsr mul8
        sta tmp1
        lda #<880
        sec
        sbc ma
        pha
        lda #>880
        sbc tmp1
        tax
        pla
        jmp @ap
@d500:  lda #<500
        ldx #>500
@ap:    jsr pushax
        lda shooter
        ldx shooter+1
        jsr _apply_damage
@dmn:   inc pl_i
        jmp @dm
@drop:  lda minx                        ; drop_range(minx - 3, maxx + 3, maxy + 2)
        sec
        sbc #3
        sta dv_xl
        lda minx+1
        sbc #0
        sta dv_xl+1
        lda maxx
        clc
        adc #3
        sta dv_xr
        lda maxx+1
        adc #0
        sta dv_xr+1
        lda maxy
        clc
        adc #2
        sta dv_yb
        lda maxy+1
        adc #0
        sta dv_yb+1
        jsr drop_v
        jmp settle

; ddx/ddy (X = 0 / 2) = |pt_x - cx| / |pt_y - cy|
; (pt_x, pt_y and cx, cy and ddx, ddy are pairs of adjacent ints)
absdiff:
        lda _pt_x,x
        sec
        sbc cx,x
        sta ddx,x
        lda _pt_x+1,x
        sbc cx+1,x
        sta ddx+1,x
        bpl @r
        lda #0
        sec
        sbc ddx,x
        sta ddx,x
        lda #0
        sbc ddx+1,x
        sta ddx+1,x
@r:     rts

; tmp2:tmp1 = big + small / 2, X = index of the big one (0 ddx, 2 ddy)
halfsum:
        txa
        eor #2
        tay                             ; Y = the small one
        lda ddx+1,y
        lsr
        sta tmp2
        lda ddx,y
        ror
        clc
        adc ddx,x
        sta tmp1
        lda tmp2
        adc ddx+1,x
        sta tmp2
        rts

; A/X = the shooter's angle (ptr2 = shooter)
angle:  lda shooter
        sta ptr2
        lda shooter+1
        sta ptr2+1
        ldy #PL_ANGLE+1
        lda (ptr2),y
        tax
        dey
        lda (ptr2),y
        rts

; A/X = (long)v * rng >> 8 for v = A/X in -255..255 (arithmetic shift,
; like the C: a negative product rounds down). |v| * rng is two 8 x 8
; multiplies: |v| * rng low byte + (|v| * rng high byte << 8).
mul_range:
        stx tmp4                        ; sign
        cpx #$80
        bcc :+
        eor #$FF                        ; |v| (fits a byte)
        clc
        adc #1
:       sta tmp3
        lda rng
        sta mb
        lda tmp3
        jsr mul8                        ; A = high, ma = low (byte 0)
        sta tmp1
        lda ma
        sta tmp2
        lda rng+1
        sta mb
        lda tmp3
        jsr mul8
        tax                             ; byte 2 (+ carry below)
        lda ma
        clc
        adc tmp1                        ; byte 1
        bcc :+
        inx
:       bit tmp4
        bpl @r
        ldy tmp2                        ; negative: -((p + 255) >> 8)
        beq :+
        clc
        adc #1
        bcc :+
        inx
:       eor #$FF
        clc
        adc #1
        pha
        txa
        eor #$FF
        adc #0
        tax
        pla
@r:     rts

; cptr = colour RAM byte of the cell at (pt_x, pt_y)
pt_cptr:
        lda _pt_x+1
        lsr
        lda _pt_x
        ror
        ldy _pt_y
        jmp cell_ptr

; ===================================================================
; void fire_plasma(Player *p, const Weapon *w)
;
; 48 frames of flashing sky, border and tank colour, then damage to
; everyone but the shooter within w->radius, times 2.4.
; ===================================================================
_fire_plasma:
        sta ptr1
        stx ptr1+1
        ldy #W_RADIUS
        lda (ptr1),y
        sta rad
        jsr popax                       ; p
        sta shooter
        stx shooter+1
        sta ptr2
        stx ptr2+1
        jsr center
        ldx #22                         ; save the sky bands and the border
:       lda _sky_band,x
        sta saved,x
        dex
        bpl :-
        lda _band_count
        sta savedc
        lda VIC_BORDER
        sta border
        sound SFX_PLASMA
        lda #0
        sta frame
@f:     lda frame                       ; sky: flash[(frame / 2) & 7], from 40 on flash[7]
        cmp #40
        lda #7
        bcs :+
        lda frame
        lsr
        and #7
:       tax
        lda flash,x
        sta _sky_band
        lda #1
        sta _band_count
        lda frame                       ; border: flash[(frame + 3) & 7]
        clc
        adc #3
        and #7
        tax
        lda flash,x
        sta VIC_BORDER
        ldx _g+G_ACTIVE                 ; tank: white every other 2 frames
        lda _player_colors,x
        tay
        lda frame
        and #2
        beq :+
        ldy #COL_WHITE
:       tya
        sta VIC_SPR_COL,x
        sta _spr_col,x                  ; (shadow: clouds.s)
        jsr _hw_wait_frame
        inc frame
        lda frame
        cmp #48
        bcc @f
        ldx #22
:       lda saved,x
        sta _sky_band,x
        dex
        bpl :-
        lda savedc
        sta _band_count
        lda border
        sta VIC_BORDER
        ldx _g+G_ACTIVE
        lda _player_colors,x
        sta VIC_SPR_COL,x
        sta _spr_col,x                  ; (shadow: clouds.s)
        mov16 bl_x, cx                  ; other drones in the blast are gone
        mov16 bl_y, cy
        lda shooter
        jsr pl_index
        tax
        lda rad
        jsr drones_blast
        pushv cx                        ; damage_players(cx, cy, radius, p, p, 24)
        pushv cy
        lda rad
        jsr pusha
        pushv shooter
        pushv shooter
        lda #24
        jsr _damage_players
        jmp settle
