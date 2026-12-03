;
; drone.s - interceptor drones (scorchinc game.c, "interceptor drones")
;
; A drone hovers above its tank and shoots down enemy shots that come
; close: within 36 pixels and in sight it chases the shot, within 4
; pixels the shot is destroyed, and the drone with it. Otherwise it flies
; back to its post above the tank, drifting with the wind. Explosions
; destroy drones near them (radius * 1.08, at least 8 pixels).
;
; C64 version:
;   - Drones move once per projectile tick (= two scorchinc steps), so
;     the speeds are doubled: chase 6.4 px, return 1.76 px per tick.
;   - Each axis moves by up to the speed (scorchinc moves along the exact
;     direction): no square root and divisions per drone and tick.
;   - The drone is a 15-pixel diamond drawn into the bitmap with pixel
;     value 1 (trail colour, behaves like sky, so shots fly through it
;     and terrain drops leave it alone). A mask remembers which pixels it
;     set, so stars and trails under it come back when it moves.
;   - Positions are in 1/16 pixel.
;
        .include "game.inc"
        .include "sfx.inc"
        .macpack longbranch

        .export _dr_on, drone_launch, drone_tick, drones_show, drones_blast
        .export dt_x, dt_y, dt_sh, dt_ix, dt_iy, intercept_fx, bl_x, bl_y

        .importzp tmp1, tmp2, tmp3, tmp4
        .import _g, _tank_info, _sfx_play, _hw_wait_frame
        .import mul8                                    ; fastmath.s
        .importzp ma, mb
        .import _line_begin, _line_next, pushax         ; hot.s, runtime
        .importzp _pt_x, _pt_y
        .import _dot_show, _dots_erase, _dot_px, _dot_py, _dot_pc
        .import _bm_get, _bm_put                        ; bitmap.s
        .importzp _bm_x, _bm_y, _bm_v
        .import solid_at, bx, by                        ; weapons.s

ACQUIRE     = 36                        ; chase range, pixels
HIT         = 4                         ; interception range
CHASE       = 102                       ; 6.4 px per tick, 1/16 px
IDLE        = 28                        ; 1.76 px per tick
MARGIN      = 4                         ; drones stay 4 px inside the field
NPIX        = 15                        ; pixels of the drone shape

; ===================================================================
        .segment "BSS"

_dr_on:     .res MAX_PLAYERS    ; 1 = player i has a drone up
dr_xl:      .res MAX_PLAYERS    ; position, 1/16 pixel
dr_xh:      .res MAX_PLAYERS
dr_yl:      .res MAX_PLAYERS
dr_yh:      .res MAX_PLAYERS
dr_col:     .res MAX_PLAYERS    ; where it is drawn: column, row
dr_row:     .res MAX_PLAYERS
dr_ml:      .res MAX_PLAYERS    ; pixels it set (bit k = shape pixel k)
dr_mh:      .res MAX_PLAYERS

dt_x:       .res 2      ; drone_tick: the shot (pixels), its shooter
dt_y:       .res 2
dt_sh:      .res 1
dt_ix:      .res 2      ;   where it was intercepted
dt_iy:      .res 2
di:         .res 1      ; drone being worked on
px:         .res 2      ; its position in pixels
py:         .res 2
tx:         .res 2      ; target (1/16 pixel)
ty:         .res 2
nx:         .res 2      ; new position (1/16 pixel)
ny:         .res 2
spd:        .res 1      ; speed (1/16 pixel)
chase:      .res 1      ; 1 = chasing the shot
lx:         .res 2      ; line_clear: line end (pixels)
ly:         .res 2
ddx:        .res 2      ; |shot - drone| (pixels)
ddy:        .res 2
mk:         .res 1      ; shape pixel loop
mbit:       .res 2      ; its mask bit
fr:         .res 1      ; intercept_fx frame
bl_r:       .res 1      ; drones_blast: radius * 1.08
bl_x:       .res 2
bl_y:       .res 2

; ===================================================================
        .segment "RODATA"

; the shape: 15 pixels as (column, row) offsets, a diamond
;   row -3, -2: centre; -1: 3 columns; 0: 5 columns; 1: 3; 2, 3: centre
shp_c:  .byte 0,  0,  $FF, 0, 1,  $FE, $FF, 0, 1, 2,  $FF, 0, 1,  0, 0
shp_r:  .byte $FD, $FE, $FF, $FF, $FF, 0, 0, 0, 0, 0, 1, 1, 1, 2, 3
bitlo:  .byte 1, 2, 4, 8, 16, 32, 64, 128
pl17:   .byte 0, 17, 34, 51, 68, 85, 102, 119
ti7:    .byte 0, 7, 14, 21, 28, 35
; interception debris: 8 directions (dx, dy) per step
deb_x:  .byte 2, $FE, 0, 0, 1, $FF, 1, $FF
deb_y:  .byte 0, 0, 2, $FE, 1, 1, $FF, $FF

; ===================================================================
        .segment "CODE"

; ---- position helpers ----------------------------------------------

; px, py = drone X's position in pixels, rounded (positions are >= 0);
; keeps X
drone_px:
        lda dr_xl,x
        clc
        adc #8
        sta px
        lda dr_xh,x
        adc #0
        sta px+1
        lda dr_yl,x
        clc
        adc #8
        sta py
        lda dr_yh,x
        adc #0
        sta py+1
        ldy #4
:       lsr px+1
        ror px
        lsr py+1
        ror py
        dey
        bne :-
        rts

; ---- drawing -------------------------------------------------------

; draw drone X at its position: pixels that are sky become 1, the mask
; remembers them
draw:   jsr drone_px
        lda px+1                        ; column = px / 2
        lsr
        lda px
        ror
        sta dr_col,x
        lda py
        sta dr_row,x
        lda #0
        sta dr_ml,x
        sta dr_mh,x
        stx di
        ldy #0
@k:     sty mk
        jsr pix_at
        jsr _bm_get
        cmp #PIX_SKY
        bne @n
        lda #PIX_TRAIL
        sta _bm_v
        jsr _bm_put
        ldx di
        ldy mk
        jsr set_bit
@n:     ldx di
        ldy mk
        iny
        cpy #NPIX
        bcc @k
        rts

; erase drone X: its pixels that still have value 1 become sky
erase:  stx di
        ldy #0
@k:     sty mk
        jsr get_bit
        beq @n
        jsr pix_at
        jsr _bm_get
        cmp #PIX_TRAIL
        bne @n
        lda #PIX_SKY
        sta _bm_v
        jsr _bm_put
@n:     ldx di
        ldy mk
        iny
        cpy #NPIX
        bcc @k
        lda #0
        sta dr_ml,x
        sta dr_mh,x
        rts

; bm_x, bm_y = shape pixel Y of drone X (as drawn)
pix_at: lda dr_col,x
        clc
        adc shp_c,y
        sta _bm_x
        lda dr_row,x
        clc
        adc shp_r,y
        sta _bm_y
        rts

; mask bit Y of drone X: set_bit sets it, get_bit -> Z = 0 when set
set_bit:cpy #8
        bcs :+
        lda bitlo,y
        ora dr_ml,x
        sta dr_ml,x
        rts
:       lda bitlo-8,y
        ora dr_mh,x
        sta dr_mh,x
        rts
get_bit:cpy #8
        bcs :+
        lda bitlo,y
        and dr_ml,x
        rts
:       lda bitlo-8,y
        and dr_mh,x
        rts

; void drones_show: draw the drones again (an explosion or effect may
; have painted over them)
drones_show:
        ldx #MAX_PLAYERS - 1
@d:     lda _dr_on,x
        beq :+
        jsr erase
        jsr draw
:       dex
        bpl @d
        rts

; ---- clear-sky tests -----------------------------------------------

; C = 1 when pixel (bx, by) is no place for a drone: within MARGIN of the
; field edges, or not sky (drone_point_clear negated)
blocked:lda bx+1
        bne @no                         ; x < 0 or >= 256: check the range
        lda bx
        cmp #MARGIN
        bcc @yes
        bcs @y
@no:    bmi @yes
        cmp #1
        bne @yes
        lda bx
        cmp #<(FIELD_W - MARGIN)
        bcs @yes
@y:     lda by+1
        bne @yes
        lda by
        cmp #MARGIN
        bcc @yes
        cmp #FIELD_ROWS - MARGIN
        bcs @yes
        jmp solid_at                    ; ground / effect pixel?
@yes:   sec
        rts

; C = 1 when the line from (px, py) to (lx, ly) is blocked
line_blocked:
        lda px
        ldx px+1
        jsr pushax
        lda py
        ldx py+1
        jsr pushax
        lda lx
        ldx lx+1
        jsr pushax
        lda ly
        ldx ly+1
        jsr _line_begin
@pt:    jsr _line_next
        tax
        beq @clear
        lda _pt_x
        sta bx
        lda _pt_x+1
        sta bx+1
        lda _pt_y
        sta by
        lda _pt_y+1
        sta by+1
        jsr blocked
        bcc @pt
        rts
@clear: clc
        rts

; ---- launch --------------------------------------------------------

; drone_launch: player A launches a drone above its tank (at its post,
; moved with the wind, the first clear point upwards). C = 1 done,
; C = 0 not possible (already up, or no room)
drone_launch:
        sta di
        tax
        lda _dr_on,x
        bne @no
        jsr post                        ; tx, ty = the post (pixels)
@up:    lda tx
        sta bx
        lda tx+1
        sta bx+1
        lda ty
        sta by
        lda #0
        sta by+1
        jsr blocked
        bcc @found
        dec ty
        lda ty
        cmp #MARGIN
        bcs @up
@no:    clc
        rts
@found: ldx di
        lda tx                          ; position = post * 16
        sta dr_xl,x
        lda tx+1
        sta dr_xh,x
        lda ty
        sta dr_yl,x
        lda #0
        sta dr_yh,x
        ldy #4
:       asl dr_xl,x
        rol dr_xh,x
        asl dr_yl,x
        rol dr_yh,x
        dey
        bne :-
        lda #1
        sta _dr_on,x
        lda #0
        sta dr_ml,x
        sta dr_mh,x
        jsr draw
        lda #SFX_DRONE
        jsr _sfx_play
        sec
        rts

; tx, ty = the post of drone di in pixels: above the tank centre, at
; least 6 from the top, moved by wind * 0.72; kept inside the margins
post:   ldx di
        lda pl17,x
        tay
        ldx _g+PL_TANK,y
        lda ti7,x
        tax
        lda _tank_info+TI_W,x
        lsr
        clc
        adc _g+PL_X,y
        sta tx
        lda _g+PL_X+1,y
        adc #0
        sta tx+1
        lda _g+PL_Y,y                   ; y - 17, at least 6
        sec
        sbc #17
        sta ty
        lda _g+PL_Y+1,y
        sbc #0
        bmi @y6
        bne @yok
        lda ty
        cmp #6
        bcs @yok
@y6:    lda #6
        sta ty
@yok:   lda _g+G_WIND                   ; wind * 0.72 (* 184 / 256)
        php
        bpl :+
        eor #$FF
        clc
        adc #1
:       ldx #184
        stx mb
        jsr mul8                        ; A = |wind| * 184 >> 8
        plp
        bpl :+
        eor #$FF                        ; negative wind
        sec
        adc tx
        sta tx
        lda tx+1
        sbc #0
        sta tx+1
        jmp @clamp
:       clc
        adc tx
        sta tx
        bcc @clamp
        inc tx+1
@clamp: lda tx+1                        ; x within MARGIN .. W - MARGIN - 1
        bmi @xmin
        bne @xbig
        lda tx
        cmp #MARGIN
        bcs @ymax
@xmin:  lda #MARGIN
        sta tx
        lda #0
        sta tx+1
        beq @ymax
@xbig:  lda tx
        cmp #<(FIELD_W - MARGIN)
        bcc @ymax
        lda #<(FIELD_W - MARGIN - 1)
        sta tx
@ymax:  lda ty
        cmp #FIELD_ROWS - MARGIN
        bcc :+
        lda #FIELD_ROWS - MARGIN - 1
        sta ty
:       rts

; ---- explosions ----------------------------------------------------

; drones_blast: destroy the drones within A * 1.08 (at least 8) of
; (bl_x, bl_y); X = a player whose drone survives ($FF: none)
drones_blast:
        stx tmp4
        sta mb                          ; r * 1.08 = r + r * 20 / 256
        lda #20
        jsr mul8
        clc
        adc mb
        cmp #8
        bcs :+
        lda #8
:       sta bl_r
        ldx #MAX_PLAYERS - 1
@d:     stx di
        lda _dr_on,x
        beq @next
        cpx tmp4
        beq @next
        jsr drone_px
        lda px                          ; |dx|, |dy| <= r, dx^2 + dy^2 <= r^2
        sec
        sbc bl_x
        sta ddx
        lda px+1
        sbc bl_x+1
        sta ddx+1
        lda py
        sec
        sbc bl_y
        sta ddy
        lda py+1
        sbc bl_y+1
        sta ddy+1
        jsr dist2                       ; A = 0: within bl_r
        bne @next
        ldx di
        jsr erase
        lda #0
        sta _dr_on,x
@next:  ldx di
        dex
        bpl @d
        rts

; Z = 1 when (ddx, ddy) is within bl_r: |dx|, |dy| <= r and
; dx^2 + dy^2 <= r^2 (r <= 255; squares as 16 bits)
dist2:  ldx #0
        jsr abs_d
        bne @far
        ldx #2
        jsr abs_d
        bne @far
        lda ddx                         ; dx^2
        sta mb
        jsr mul8
        sta tmp2
        lda ma
        sta tmp1
        lda ddy
        sta mb
        jsr mul8
        tax
        lda ma
        clc
        adc tmp1
        sta tmp1
        txa
        adc tmp2
        sta tmp2
        bcs @far
        lda bl_r                        ; r^2
        sta mb
        jsr mul8
        tax
        lda ma
        cmp tmp1                        ; r^2 >= d^2 ?
        txa
        sbc tmp2
        bcc @far
        lda #0
        rts
@far:   lda #1
        rts

; |ddx| (X = 0) or |ddy| (X = 2) in place; A = 0 (Z) when it is <= bl_r
abs_d:  lda ddx+1,x
        bpl :+
        lda #0
        sec
        sbc ddx,x
        sta ddx,x
        lda #0
        sbc ddx+1,x
        sta ddx+1,x
:       lda ddx+1,x
        bne @r
        lda bl_r
        cmp ddx,x
        lda #0
        bcs @r
        lda #1
@r:     rts

; ---- the tick --------------------------------------------------------

; drone_tick: one projectile tick of every drone, for the shot at
; (dt_x, dt_y) of player dt_sh. C = 1 when a drone shot it down (at
; dt_ix, dt_iy; that drone is gone).
drone_tick:
        ldx #MAX_PLAYERS - 1
@d:     stx di
        lda _dr_on,x
        jeq @next
        cpx dt_sh
        jeq @next
        lda pl17,x
        tay
        lda _g+PL_ALIVE,y
        jeq @next
        jsr drone_px
        lda px                          ; the drone must be in clear sky
        sta bx
        lda px+1
        sta bx+1
        lda py
        sta by
        lda py+1
        sta by+1
        jsr blocked
        jcs @next
        lda #0
        sta chase
        lda dt_x                        ; shot in range?
        sec
        sbc px
        sta ddx
        lda dt_x+1
        sbc px+1
        sta ddx+1
        lda dt_y
        sec
        sbc py
        sta ddy
        lda dt_y+1
        sbc py+1
        sta ddy+1
        lda #ACQUIRE
        sta bl_r
        jsr dist2
        bne @home
        lda dt_x                        ; in range: chase it if in sight,
        sta bx                          ;   else stay put
        lda dt_x+1
        sta bx+1
        lda dt_y
        sta by
        lda dt_y+1
        sta by+1
        jsr blocked
        jcs @next
        lda dt_x
        sta lx
        lda dt_x+1
        sta lx+1
        lda dt_y
        sta ly
        lda dt_y+1
        sta ly+1
        jsr line_blocked
        jcs @next
        inc chase
        ldx #3                          ; target = the shot (* 16)
:       lda dt_x,x
        sta tx,x
        dex
        bpl :-
        jsr tgt16
        lda #CHASE
        sta spd
        jmp @move
@home:  jsr post                        ; target = the post (* 16), if
        lda tx                          ;   the way there is clear
        sta lx
        lda tx+1
        sta lx+1
        lda ty
        sta ly
        lda #0
        sta ty+1
        sta ly+1
        jsr line_blocked
        bcs @drift
        jsr tgt16
        lda #IDLE
        sta spd
@move:  ldx di                          ; each axis: up to spd toward it
        ldy #0
        jsr axis
        ldy #2
        jsr axis
        jsr new_px                      ; the step itself must be clear
        jsr line_blocked
        bcs @drift
        ldx di
        lda nx
        sta dr_xl,x
        lda nx+1
        sta dr_xh,x
        lda ny
        sta dr_yl,x
        lda ny+1
        sta dr_yh,x
@drift: ldx di                          ; wind: wind / 3 sixteenths
        lda _g+G_WIND
        jsr div3s
        sta tmp1
        ldx #0
        cmp #$80
        bcc :+
        dex
:       stx tmp2
        ldx di
        lda dr_xl,x
        clc
        adc tmp1
        sta nx
        lda dr_xh,x
        adc tmp2
        sta nx+1
        lda dr_yl,x
        sta ny
        lda dr_yh,x
        sta ny+1
        jsr drone_px
        jsr new_px
        jsr line_blocked
        bcs @clamp
        ldx di
        lda nx
        sta dr_xl,x
        lda nx+1
        sta dr_xh,x
@clamp: ldx di
        jsr clamp
        jsr drone_px                    ; moved on screen: draw again
        lda px+1
        lsr
        lda px
        ror
        cmp dr_col,x
        bne :+
        lda py
        cmp dr_row,x
        beq @hit
:       jsr erase
        jsr draw
@hit:   lda chase                       ; caught it?
        beq @next
        lda dt_x
        sec
        sbc px
        sta ddx
        lda dt_x+1
        sbc px+1
        sta ddx+1
        lda dt_y
        sec
        sbc py
        sta ddy
        lda dt_y+1
        sbc py+1
        sta ddy+1
        lda #HIT
        sta bl_r
        jsr dist2
        bne @next
        ldx di                          ; yes: shot and drone are gone
        jsr erase
        lda #0
        sta _dr_on,x
        ldx #3
:       lda px,x
        sta dt_ix,x
        dex
        bpl :-
        sec
        rts
@next:  ldx di
        dex
        jpl @d
        clc
        rts

; tx, ty (pixels) -> 1/16 pixel
tgt16:  ldy #4
:       asl tx
        rol tx+1
        asl ty
        rol ty+1
        dey
        bne :-
        rts

; one axis of drone X (Y = 0: x, 2: y): nx/ny = position moved toward
; tx/ty by at most spd
axis:   lda dr_xl,x                     ; (x and y use dr_xl/dr_yl tables)
        cpy #0
        beq :+
        lda dr_yl,x
:       sta tmp1
        lda dr_xh,x
        cpy #0
        beq :+
        lda dr_yh,x
:       sta tmp2
        lda tx,y                        ; d = target - position
        sec
        sbc tmp1
        sta tmp3
        lda tx+1,y
        sbc tmp2
        sta tmp4
        bmi @neg
        bne @pmax                       ; d >= 256: full step
        lda tmp3
        cmp spd
        bcc @add                        ; d < spd: reach it
@pmax:  lda spd
        sta tmp3
        lda #0
        sta tmp4
        beq @add
@neg:   cmp #$FF                        ; d < 0: at most -spd
        bne @nmax
        lda tmp3
        clc
        adc spd
        bcs @add                        ; -d <= spd
@nmax:  lda #0
        sec
        sbc spd
        sta tmp3
        lda #$FF
        sta tmp4
@add:   lda tmp1
        clc
        adc tmp3
        sta nx,y
        lda tmp2
        adc tmp4
        sta nx+1,y
        rts

; lx, ly = (nx, ny) in pixels, rounded
new_px: lda nx
        clc
        adc #8
        sta lx
        lda nx+1
        adc #0
        sta lx+1
        lda ny
        clc
        adc #8
        sta ly
        lda ny+1
        adc #0
        sta ly+1
        ldy #4
:       lda lx+1
        cmp #$80
        ror lx+1
        ror lx
        lda ly+1
        cmp #$80
        ror ly+1
        ror ly
        dey
        bne :-
        rts

; keep drone X within the margins: x 4 .. 315, y 4 .. 180 (1/16 pixel)
clamp:  lda dr_xh,x
        bpl :+
        lda #0                          ; (negative: to the minimum)
        sta dr_xh,x
        sta dr_xl,x
:       lda dr_xl,x
        cmp #<(MARGIN * 16)
        lda dr_xh,x
        sbc #>(MARGIN * 16)
        bcs :+
        lda #<(MARGIN * 16)
        sta dr_xl,x
        lda #>(MARGIN * 16)
        sta dr_xh,x
:       lda #<((FIELD_W - MARGIN - 1) * 16)
        cmp dr_xl,x
        lda #>((FIELD_W - MARGIN - 1) * 16)
        sbc dr_xh,x
        bcs :+
        lda #<((FIELD_W - MARGIN - 1) * 16)
        sta dr_xl,x
        lda #>((FIELD_W - MARGIN - 1) * 16)
        sta dr_xh,x
:       lda dr_yh,x
        bpl :+
        lda #0
        sta dr_yh,x
        sta dr_yl,x
:       lda dr_yl,x
        cmp #<(MARGIN * 16)
        lda dr_yh,x
        sbc #>(MARGIN * 16)
        bcs :+
        lda #<(MARGIN * 16)
        sta dr_yl,x
        lda #>(MARGIN * 16)
        sta dr_yh,x
:       lda #<((FIELD_ROWS - MARGIN) * 16)
        cmp dr_yl,x
        lda #>((FIELD_ROWS - MARGIN) * 16)
        sbc dr_yh,x
        bcs :+
        lda #<((FIELD_ROWS - MARGIN) * 16)
        sta dr_yl,x
        lda #>((FIELD_ROWS - MARGIN) * 16)
        sta dr_yh,x
:       rts

; A = the signed byte A / 3 (toward zero)
div3s:  cmp #$80
        php
        bcc :+
        eor #$FF
        clc
        adc #1
:       ldx #$FF
        sec
:       inx
        sbc #3
        bcs :-
        txa
        plp
        bcc :+
        eor #$FF
        clc
        adc #1
:       rts

; ---- interception ------------------------------------------------------

; intercept_fx: debris flying out from (dt_ix, dt_iy): 8 dots, 5 steps
intercept_fx:
        lda #SFX_INTERCEPT
        jsr _sfx_play
        lda #1
        sta fr
@step:  jsr _dots_erase
        ldx #0                          ; (lowest first: dots_erase restores
@dot:   stx mk                          ;  from the highest, overlaps undo)
        lda deb_x,x                     ; dt_ix + dx * step
        sta mb
        lda fr
        jsr smul
        clc
        adc dt_ix
        sta _dot_px
        txa
        adc dt_ix+1
        sta _dot_px+1
        ldx mk
        lda deb_y,x
        sta mb
        lda fr
        jsr smul
        clc
        adc dt_iy
        sta _dot_py
        txa
        adc dt_iy+1
        sta _dot_py+1
        jsr on_field
        bcs @skip
        ldx mk
        lda #COL_YELLOW
        cpx #4
        bcc :+
        lda #COL_WHITE
:       sta _dot_pc
        txa
        jsr _dot_show
@skip:  ldx mk
        inx
        cpx #8
        bcc @dot
        jsr _hw_wait_frame
        jsr _hw_wait_frame
        inc fr
        lda fr
        cmp #6
        bcc @step
        jsr _dots_erase
        jmp drones_show                 ; (debris may have covered drones)

; A/X = A * the signed byte mb (A = 1..5)
smul:   tax
        lda #0
        clc
:       adc mb
        dex
        bne :-
        ldx #0
        bit mb
        bpl :+
        dex
:       rts

; C = 1 when (dot_px, dot_py) is off the field
on_field:
        lda _dot_px+1
        bmi @off
        beq :+
        cmp #1
        bne @off
        lda _dot_px
        cmp #<FIELD_W
        bcs @off
:       lda _dot_py+1
        bne @off
        lda _dot_py
        cmp #FIELD_ROWS
        rts
@off:   sec
        rts
