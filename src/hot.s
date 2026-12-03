;
; hot.s - assembly versions of the hottest game routines
;
; These are called many times per frame during a shot (see the VICE
; profile in README.md), so they are written in assembly instead of C:
;
;   proj_move      one physics tick of a projectile (32-bit adds)
;   solid_terrain  is the terrain at (pt_x, pt_y) solid?
;   line_next      next point of the shared Bresenham line walker
;   dot_show/erase projectile dots drawn into the bitmap with save-under
;   fill_span      fill a span of a row given in logical coordinates
;   disc_fill      fill a disc (explosions, craters) from a span table
;   cell_color     colour RAM address of a terrain pixel
;   tank_at_pt     is a live tank's solid pixel at (pt_x, pt_y)?
;   proj_step      projectile tick with collision tests (walls: C helper)
;   line_begin     set up the line walker
;   spr_rows       tank body rows into a sprite, shifted right
;   color_box      colour RAM square around an explosion
;   brush          clear a pixel and its four neighbours (digger)
;
; Conventions (cc65): a function's last argument arrives in A (low byte)
; and X (high byte); results are returned in A/X. Everything else is
; passed in the global variables documented above each routine. The
; routines may change A, X, Y and the zero page temporaries below.
;

        .export _proj_move, _pm_x, _pm_y
        .export _solid_terrain
        .export _line_next, _lw_x, _lw_y, _lw_x1, _lw_y1, _lw_dx, _lw_dy
        .export _lw_sx, _lw_sy, _lw_err, _lw_end
        .exportzp _pt_x, _pt_y
        .export _dot_show, _dot_erase, _dots_erase, _dot_px, _dot_py, _dot_pc
        .export _fill_span, _disc_fill, _cell_color, _tank_at_pt
        .export _proj_step, _line_begin, _spr_rows
        .export _color_box, _brush
        .exportzp _sr_src, _sr_dst, _sr_h, _sr_ox
        .export cell_ptr, brush_xy              ; for weapons.s
        .exportzp cptr
        .import _proj_wall                      ; shot.c: wall bounces
        .import _shot_wall, _tanks_top, _hit_x, _hit_y   ; shot.c

        .import popa, popax                     ; cc65 runtime: C stack
        .import _bm_lspan                       ; bitmap.s
        .importzp _bm_lx1, _bm_lx2, _bm_ly
        .import _span_b                         ; shot.c: disc half widths
        .import _g, _tank_info, _tank_solid, _bit_mask

        .import _shot_wind                      ; int, wind per tick (shot.c)
        .import _bm_get, _bm_put                ; bitmap.s
        .importzp _bm_x, _bm_y, _bm_v

FIELD_COLS  = 160
FIELD_ROWS  = 184
FIELD_W     = 320                               ; logical width (2 px per column)
G_TICK      = 40                                ; gravity per tick, 1/256 px
PIX_GROUND  = 2
PIX_FX      = 3
MAX_DOTS    = 12
CRAM        = $D800                             ; colour RAM

;
; C structures read here (shot.c checks these sizes at compile time):
;   Player  (game64.h): tank, alive, falling, kills, int x, int y, ... 17 bytes
;   Game    (game64.h): Player players[8], unsigned char nplayers, ...
;   TankInfo (data64.h): turret_x, turret_y, turret_len, left_base,
;                        right_base, w, h                    7 bytes
;   tank_solid[6][11][3]: 33 bytes per tank, 3 bytes per row
PL_SIZE     = 17
PL_TANK     = 0
PL_ALIVE    = 1
PL_X        = 4
PL_Y        = 6
G_NPLAYERS  = 8 * PL_SIZE
TI_W        = 5
TI_H        = 6

; Offsets into the C struct Proj (weapons.h); shot.c checks the size.
;   long px; long py; int vx, dy; int x, y, prev_x, prev_y;
;   unsigned int ticks; unsigned char events;
P_PX        = 0
P_PY        = 4
P_VX        = 8
P_DY        = 10
P_X         = 12
P_Y         = 14
P_PREVX     = 16
P_PREVY     = 18
P_TICKS     = 20

PS_FLY      = 0                                 ; proj_step results (weapons.h)
PS_HIT      = 1
PS_GONE     = 2
PH_NONE     = 0                                 ; proj_step collision tests
PH_LINE     = 1
PH_POINT    = 2

        .segment "ZEROPAGE"

_pt_x:  .res 2          ; current point (line walker output, solid_terrain input)
_pt_y:  .res 2
pptr:   .res 2          ; proj_move: pointer to the Proj struct
add0:   .res 1          ; proj_move: 32-bit addend, bytes 0..1 ...
add1:   .res 1
addsx:  .res 1          ; ... and its sign extension ($00 or $FF) for bytes 2..3
e2:     .res 2          ; line_next: 2 * error term
cptr:   .res 2          ; dot routines: colour RAM address
dix:    .res 1          ; dot routines: current dot index
dk:     .res 1          ; dot routines: current row of the dot (0 or 1)
tmpc:   .res 1          ; cell_ptr: column / 4
dcx:    .res 2          ; disc_fill: centre x
dr:     .res 1          ; disc_fill: radius
didx:   .res 1          ; disc_fill: span table index (|dy|)
dstep:  .res 1          ; disc_fill: $FF upper half, 0 lower half
tp:     .res 2          ; tank_at_pt: pointer to the player
ti:     .res 1          ; tank_at_pt: player index
tc:     .res 1          ; tank_at_pt: column inside the tank
tr:     .res 1          ; tank_at_pt: row inside the tank
chk:    .res 1          ; proj_step: collision test (PH_*)
_sr_src:.res 2          ; spr_rows: tank body rows (3 bytes each)
_sr_dst:.res 2          ; spr_rows: sprite rows (3 bytes each)
_sr_h:  .res 1          ; spr_rows: number of rows (counts down)
_sr_ox: .res 1          ; spr_rows: right shift in pixels
s0:     .res 1          ; spr_rows: row bytes 0 and 1 while shifting
s1:     .res 1

        .segment "BSS"

cb_c0:  .res 2          ; color_box: first/last column, first/last row
cb_c1:  .res 2          ;   (16-bit while clamping)
cb_r0:  .res 2
cb_r1:  .res 2
cb_col: .res 1          ; color_box: colour
cb_r:   .res 1          ; color_box: half size
cb_v:   .res 2          ; color_box: value being split into a range
cb_lo:  .res 2          ; color_box: (v - r) >> 3
cb_hi:  .res 2          ; color_box: (v + r) >> 3
_pm_x:  .res 2          ; proj_move result: px >> 8 (logical x)
_pm_y:  .res 2          ; proj_move result: py >> 8 (logical y)

; line walker state, written by line_begin() in C
_lw_x:  .res 2          ; current position
_lw_y:  .res 2
_lw_x1: .res 2          ; end point
_lw_y1: .res 2
_lw_dx: .res 2          ; |x1 - x0|        (>= 0)
_lw_dy: .res 2          ; -|y1 - y0|       (<= 0, Bresenham "all octants" form)
_lw_sx: .res 2          ; +1 or -1
_lw_sy: .res 2          ; +1 or -1
_lw_err:.res 2          ; error term dx + dy
_lw_end:.res 1          ; 1 after the end point has been returned

; dot draw inputs
_dot_px:.res 2          ; logical x
_dot_py:.res 2          ; logical y
_dot_pc:.res 1          ; colour (C64 colour number)

; per dot: is it drawn, where, and what was under it (pixel + colour RAM)
dot_on:  .res MAX_DOTS
dot_col: .res MAX_DOTS  ; terrain column 0..159
dot_row: .res MAX_DOTS  ; row 0..183 of the upper pixel
dot_rows:.res MAX_DOTS  ; 2 (normal) or 1 (on the last row)
dot_v:   .res 2*MAX_DOTS ; saved pixel values (row 0 at i, row 1 at i+MAX_DOTS)
dot_c:   .res 2*MAX_DOTS ; saved colour RAM nibbles, same layout

        .segment "RODATA"

; colour RAM address of each character row (row * 40 + $D800)
crow_lo:
        .repeat 25, I
        .byte <(CRAM + I * 40)
        .endrepeat
crow_hi:
        .repeat 25, I
        .byte >(CRAM + I * 40)
        .endrepeat

; TankInfo and tank_solid offsets of each tank type (no multiply needed)
times7:  .byte 0, 7, 14, 21, 28, 35
times33: .byte 0, 33, 66, 99, 132, 165

        .segment "CODE"

; =====================================================================
; void proj_move(Proj *pr)
;
; One tick of projectile physics (C64PORTPLAN.md 5.2):
;     px += vx + shot_wind      (px, py: 32-bit, 1/256 pixel)
;     py += dy
;     dy += G_TICK
;     ticks++
; and the new position in whole pixels:  pm_x = px >> 8,  pm_y = py >> 8.
; Because px is in 1/256 pixels, ">> 8" is simply bytes 1..2 of px.
; In: A/X = pr.
; =====================================================================
_proj_move:
        sta pptr
        stx pptr+1

        ; addend = vx + shot_wind (16-bit), then sign-extend it to 32 bits
        ldy #P_VX
        lda (pptr),y
        clc
        adc _shot_wind
        sta add0
        iny
        lda (pptr),y
        adc _shot_wind+1
        sta add1
        jsr sign_extend                 ; addsx = $FF if negative, else $00

        ; px += addend (4 bytes, low byte first)
        ldy #P_PX
        jsr add32

        ; addend = dy, sign-extended
        ldy #P_DY
        lda (pptr),y
        sta add0
        iny
        lda (pptr),y
        sta add1
        jsr sign_extend

        ; py += dy
        ldy #P_PY
        jsr add32

        ; dy += G_TICK (16-bit)
        ldy #P_DY
        lda (pptr),y
        clc
        adc #G_TICK
        sta (pptr),y
        iny
        lda (pptr),y
        adc #0
        sta (pptr),y

        ; ticks++ (16-bit)
        ldy #P_TICKS
        lda (pptr),y
        clc
        adc #1
        sta (pptr),y
        iny
        lda (pptr),y
        adc #0
        sta (pptr),y

        ; pm_x = bytes 1..2 of px, pm_y = bytes 1..2 of py
        ldy #P_PX+1
        lda (pptr),y
        sta _pm_x
        iny
        lda (pptr),y
        sta _pm_x+1
        ldy #P_PY+1
        lda (pptr),y
        sta _pm_y
        iny
        lda (pptr),y
        sta _pm_y+1
        rts

; addsx = sign extension of the 16-bit value add1:add0
sign_extend:
        ldx #$00
        lda add1
        bpl :+
        ldx #$FF                        ; negative: upper bytes are all ones
:       stx addsx
        rts

; 32-bit add of (addsx, addsx, add1, add0) into the long at (pptr),y
add32:
        clc
        lda (pptr),y
        adc add0
        sta (pptr),y
        iny
        lda (pptr),y
        adc add1
        sta (pptr),y
        iny
        lda (pptr),y
        adc addsx
        sta (pptr),y
        iny
        lda (pptr),y
        adc addsx
        sta (pptr),y
        rts

; =====================================================================
; unsigned char solid_terrain(void)
;
; Is the terrain at logical point (pt_x, pt_y) solid for a projectile?
;   - outside the left/right edges or below the field: solid (1)
;   - above the field (y < 0): open sky (0)
;   - otherwise the bitmap pixel at column x/2: ground or napalm (>= 2)
; Tanks are tested separately in C (shot.c solid_at).
; Out: A = 1 solid / 0 free, X = 0.
; =====================================================================
_solid_terrain:
        lda _pt_x+1
        bmi @solid                      ; x < 0
        cmp #>FIELD_W
        bcc @xok                        ; x < 256
        bne @solid                      ; x >= 512
        lda _pt_x
        cmp #<FIELD_W
        bcs @solid                      ; 320 <= x < 512
@xok:   lda _pt_y+1
        bmi @free                       ; y < 0: above the screen is sky
        bne @solid                      ; y >= 256
        lda _pt_y
        cmp #FIELD_ROWS
        bcs @solid                      ; below the field
        sta _bm_y
        lda _pt_x+1                     ; bm_x = x / 2 (9-bit value >> 1)
        lsr
        lda _pt_x
        ror
        sta _bm_x
        jsr _bm_get                     ; A = pixel value 0..3
        cmp #PIX_GROUND
        bcs @solid
@free:  lda #0
        ldx #0
        rts
@solid: lda #1
        ldx #0
        rts

; =====================================================================
; unsigned char line_next(void)
;
; Bresenham line walker (all octants). line_begin() in C sets up the
; state; each call returns the next point in pt_x/pt_y:
;     if done: return 0
;     pt = (x, y)
;     if (x, y) == end: done = 1
;     else:
;         e2 = 2 * err
;         if e2 >= dy: err += dy; x += sx
;         if e2 <= dx: err += dx; y += sy
;     return 1
; dx >= 0 and dy <= 0 (dy is stored negated), so err stays small.
; Out: A = 1 (point in pt_x/pt_y) or 0 (line finished), X = 0.
; =====================================================================
_line_next:
        lda _lw_end
        beq :+
        lda #0                          ; finished
        tax
        rts
:
        ; pt = current position
        lda _lw_x
        sta _pt_x
        lda _lw_x+1
        sta _pt_x+1
        lda _lw_y
        sta _pt_y
        lda _lw_y+1
        sta _pt_y+1

        ; reached the end point? (compare all four bytes)
        lda _lw_x
        cmp _lw_x1
        bne @step
        lda _lw_x+1
        cmp _lw_x1+1
        bne @step
        lda _lw_y
        cmp _lw_y1
        bne @step
        lda _lw_y+1
        cmp _lw_y1+1
        bne @step
        lda #1
        sta _lw_end
        bne @ret                        ; always taken

@step:  ; e2 = 2 * err
        lda _lw_err
        asl
        sta e2
        lda _lw_err+1
        rol
        sta e2+1

        ; if (e2 >= dy) ... : signed 16-bit compare via e2 - dy.
        ; After the subtraction N xor V is the "less than" flag; the
        ; eor #$80 on overflow turns the result's sign into that flag.
        lda e2
        cmp _lw_dy
        lda e2+1
        sbc _lw_dy+1
        bvc :+
        eor #$80
:       bmi @noxstep                    ; e2 < dy
        clc                             ; err += dy
        lda _lw_err
        adc _lw_dy
        sta _lw_err
        lda _lw_err+1
        adc _lw_dy+1
        sta _lw_err+1
        clc                             ; x += sx
        lda _lw_x
        adc _lw_sx
        sta _lw_x
        lda _lw_x+1
        adc _lw_sx+1
        sta _lw_x+1
@noxstep:
        ; if (e2 <= dx) ... : same compare as dx - e2 >= 0
        lda _lw_dx
        cmp e2
        lda _lw_dx+1
        sbc e2+1
        bvc :+
        eor #$80
:       bmi @ret                        ; dx < e2
        clc                             ; err += dx
        lda _lw_err
        adc _lw_dx
        sta _lw_err
        lda _lw_err+1
        adc _lw_dx+1
        sta _lw_err+1
        clc                             ; y += sy
        lda _lw_y
        adc _lw_sy
        sta _lw_y
        lda _lw_y+1
        adc _lw_sy+1
        sta _lw_y+1
@ret:   lda #1
        ldx #0
        rts

; =====================================================================
; Projectile dots
;
; A dot is a 1 x 2 block of multicolor pixels (2 x 2 hires pixels) drawn
; as value 3 (colour from colour RAM) into the bitmap. Before drawing, the
; pixel values and colour RAM nibbles underneath are saved, so the terrain
; is restored exactly when the dot is erased. Up to MAX_DOTS dots can be
; on screen at once (MIRV warheads, funky bomb particles).
;
; Saved values live in two-part tables: entry i is row 0 of dot i,
; entry i + MAX_DOTS is row 1 (see "slot").
; =====================================================================

; cptr = colour RAM byte of the character cell holding (column A, row Y).
; Y is a field row; the field starts at character row 2 (16 raster
; lines), and one character cell is 4 multicolor columns wide.
cell_ptr:
        lsr                             ; column / 4 = character column
        lsr
        sta tmpc
        tya
        clc
        adc #16                         ; field row -> screen line
        lsr                             ; / 8 = character row
        lsr
        lsr
        tay
        lda crow_lo,y
        clc
        adc tmpc
        sta cptr
        lda crow_hi,y
        adc #0
        sta cptr+1
        rts

; Point at row dk (0 or 1) of dot dix: sets bm_x, bm_y for bm_get/bm_put
; and cptr for the colour RAM byte.
seek:
        ldx dix
        lda dot_row,x
        clc
        adc dk
        sta _bm_y
        tay
        lda dot_col,x
        sta _bm_x
        jmp cell_ptr                    ; A = column, Y = row

; X = table index of row dk of dot dix (dix, or dix + MAX_DOTS for row 1).
; Keeps A, changes Y.
slot:
        pha
        lda dix
        ldy dk
        beq :+
        clc
        adc #MAX_DOTS
:       tax
        pla
        rts

; ---------------------------------------------------------------------
; void dot_erase(unsigned char i): restore what was under dot i.
; In: A = dot index. Rows are restored last-row first, the reverse of
; the save order, so a colour RAM byte shared by both rows ends up right.
; ---------------------------------------------------------------------
_dot_erase:
        tax
        lda dot_on,x
        beq dot_out                     ; not on screen
        stx dix
        lda dot_rows,x                  ; dk = rows - 1 down to 0
        sec
        sbc #1
        sta dk
@row:   jsr seek
        jsr slot
        lda dot_v,x                     ; old pixel value
        sta _bm_v
        jsr _bm_put
        jsr slot
        lda dot_c,x                     ; old colour RAM nibble
        ldy #0
        sta (cptr),y
        dec dk
        bpl @row
        ldx dix
        lda #0
        sta dot_on,x
dot_out:
        rts

; ---------------------------------------------------------------------
; void dots_erase(void): erase all dots, highest index first, so dots
; that overlap are restored in the reverse order of drawing.
; ---------------------------------------------------------------------
_dots_erase:
        lda #MAX_DOTS - 1
@loop:  pha
        jsr _dot_erase
        pla
        sec
        sbc #1
        bpl @loop
        rts

; ---------------------------------------------------------------------
; void dot_show(unsigned char i): draw dot i at logical (dot_px, dot_py)
; in colour dot_pc. The dot's previous position is erased first; a point
; outside the field is not drawn. C calls this through the dot_draw macro.
; In: A = dot index.
; ---------------------------------------------------------------------
_dot_show:
        sta dix
        jsr _dot_erase                  ; A is still the index

        ; clip: 0 <= x < 320 and 0 <= y < 184
        lda _dot_px+1
        bmi dot_out                     ; x < 0
        cmp #>FIELD_W
        bcc @xok                        ; x < 256
        bne dot_out                     ; x >= 512
        lda _dot_px
        cmp #<FIELD_W
        bcs dot_out                     ; 320 <= x < 512
@xok:   lda _dot_py+1
        bne dot_out                     ; y < 0 or y >= 256
        lda _dot_py
        cmp #FIELD_ROWS
        bcs dot_out

        ; remember where: row, column = x / 2, and 2 rows (1 on the last)
        ldx dix
        sta dot_row,x
        ldy #2
        cmp #FIELD_ROWS - 1
        bcc :+
        dey
:       tya
        sta dot_rows,x
        lda _dot_px+1
        lsr                             ; 9-bit x >> 1: high bit into carry
        lda _dot_px
        ror
        sta dot_col,x

        ; save every row first: pixel value and colour RAM nibble
        lda #0
        sta dk
@save:  jsr seek
        jsr _bm_get
        jsr slot
        sta dot_v,x
        ldy #0
        lda (cptr),y
        and #$0F                        ; upper bits of colour RAM are random
        jsr slot
        sta dot_c,x
        inc dk
        lda dk
        ldx dix
        cmp dot_rows,x
        bcc @save

        ; then paint: colour into colour RAM, pixel value 3
        lda #0
        sta dk
@paint: jsr seek
        lda _dot_pc
        ldy #0
        sta (cptr),y
        lda #PIX_FX
        sta _bm_v
        jsr _bm_put
        inc dk
        lda dk
        ldx dix
        cmp dot_rows,x
        bcc @paint

        lda #1
        sta dot_on,x
        rts

; =====================================================================
; void fill_span(int xl, int xr, int y, unsigned char v)
;
; Fill logical x xl..xr of field row y with pixel value v; bm_lspan
; (bitmap.s) clips to the field and halves x. Nothing when xl > xr.
; In: A = v; y, xr, xl on the C stack (popped in reverse order).
; =====================================================================
_fill_span:
        sta _bm_v
        jsr popax                       ; y
        sta _bm_ly
        stx _bm_ly+1
        jsr popax                       ; xr
        sta _bm_lx2
        stx _bm_lx2+1
        jsr popax                       ; xl
        sta _bm_lx1
        stx _bm_lx1+1
        lda _bm_lx2                     ; signed xr - xl < 0 ?  (N xor V)
        cmp _bm_lx1
        lda _bm_lx2+1
        sbc _bm_lx1+1
        bvc :+
        eor #$80
:       bmi :+
        jmp _bm_lspan
:       rts

; =====================================================================
; void disc_fill(int x, int y, unsigned char r, unsigned char v)
;
; Fill a disc of radius r around logical (x, y) with value v, row by row
; from the top: row y + dy gets the span x - h .. x + h with
; h = span_b[|dy|] (half widths made by circle_spans in shot.c).
; The span table index walks r, r-1 .. 0 (upper half), then 1 .. r.
; In: A = v; r, y, x on the C stack.
; =====================================================================
_disc_fill:
        sta _bm_v
        jsr popa                        ; r
        sta dr
        jsr popax                       ; y
        sta tmpc                        ; (scratch: y low byte)
        stx dcx                         ; (scratch: y high byte)
        sec                             ; first row: y - r
        lda tmpc
        sbc dr
        sta _bm_ly
        lda dcx
        sbc #0
        sta _bm_ly+1
        jsr popax                       ; x
        sta dcx
        stx dcx+1
        lda #$FF
        sta dstep                       ; start in the upper half
        ldy dr                          ; at index r
@row:   sty didx
        lda dcx                         ; lx1 = x - h
        sec
        sbc _span_b,y
        sta _bm_lx1
        lda dcx+1
        sbc #0
        sta _bm_lx1+1
        lda dcx                         ; lx2 = x + h
        clc
        adc _span_b,y
        sta _bm_lx2
        lda dcx+1
        adc #0
        sta _bm_lx2+1
        jsr _bm_lspan                   ; (keeps lx1, lx2, ly and v)
        inc _bm_ly                      ; next row down
        bne :+
        inc _bm_ly+1
:       ldy didx
        bit dstep
        bpl @lower
        dey                             ; upper half: index r .. 0
        bpl @row
        lda #0                          ; centre row done: lower half
        sta dstep
        tay
@lower: iny                             ; lower half: index 1 .. r
        cpy dr
        bcc @row
        beq @row
        rts

; =====================================================================
; unsigned char *cell_color(unsigned char col, unsigned char row)
;
; Colour RAM address of the character cell holding terrain pixel
; (col 0..159, row 0..183).
; In: A = row, col on the C stack. Out: A/X = address.
; =====================================================================
_cell_color:
        sta tr                          ; (scratch)
        jsr popa                        ; col
        ldy tr
        jsr cell_ptr
        lda cptr
        ldx cptr+1
        rts

; =====================================================================
; unsigned char tank_at_pt(void)
;
; Is there a solid pixel of a live tank at logical (pt_x, pt_y)?
; For each live player p, the point relative to the tank's top-left,
;     c = pt_x - p->x,  r = pt_y - p->y,
; must be inside the tank box (0 <= c < w, 0 <= r < h); then bit c of
; row r of the tank's solid mask decides:
;     tank_solid[tank][r][c / 8] & bit_mask[c % 8]
; Out: A = 1 hit / 0 none, X = 0.
; =====================================================================
_tank_at_pt:
        lda #<_g                        ; tp = &g.players[0]
        sta tp
        lda #>_g
        sta tp+1
        lda #0
        sta ti
@player:
        lda ti
        cmp _g + G_NPLAYERS
        bcs @none                       ; all players checked
        ldy #PL_ALIVE
        lda (tp),y
        beq @next                       ; dead: no tank
        ldy #PL_X                       ; c = pt_x - x (16-bit; must be 0..255)
        lda _pt_x
        sec
        sbc (tp),y
        sta tc
        iny
        lda _pt_x+1
        sbc (tp),y
        bne @next                       ; left of the tank or far right
        ldy #PL_Y                       ; r = pt_y - y
        lda _pt_y
        sec
        sbc (tp),y
        sta tr
        iny
        lda _pt_y+1
        sbc (tp),y
        bne @next                       ; above the tank or far below
        ldy #PL_TANK
        lda (tp),y
        tay                             ; Y = tank type
        ldx times7,y                    ; X = offset of its TankInfo
        lda tc
        cmp _tank_info + TI_W,x
        bcs @next                       ; c >= w
        lda tr
        cmp _tank_info + TI_H,x
        bcs @next                       ; r >= h
        asl                             ; mask byte index:
        adc tr                          ;   tank * 33 + r * 3 + c / 8
        adc times33,y                   ; (no carries: all < 200)
        sta tmpc
        lda tc
        lsr
        lsr
        lsr
        clc                             ; (lsr left bit 2 of c in carry)
        adc tmpc
        tay
        lda tc
        and #7
        tax
        lda _tank_solid,y
        and _bit_mask,x
        bne @hit
@next:  lda tp                          ; next player (17 bytes on)
        clc
        adc #PL_SIZE
        sta tp
        bcc :+
        inc tp+1
:       inc ti
        bne @player                     ; always
@none:  lda #0
        tax
        rts
@hit:   lda #1
        ldx #0
        rts

; =====================================================================
; void line_begin(int x0, int y0, int x1, int y1)
;
; Set up the Bresenham walker (line_next) for a line from (x0, y0) to
; (x1, y1), in the "all octants" form:
;     dx = |x1 - x0|,  sx = x0 < x1 ? 1 : -1
;     dy = -|y1 - y0|, sy = y0 < y1 ? 1 : -1
;     err = dx + dy
; In: A/X = y1; x1, y0, x0 on the C stack.
; line_init does the same for points already stored in lw_x/lw_y (start)
; and lw_x1/lw_y1 (end).
; =====================================================================
_line_begin:
        sta _lw_y1
        stx _lw_y1+1
        jsr popax
        sta _lw_x1
        stx _lw_x1+1
        jsr popax
        sta _lw_y
        stx _lw_y+1
        jsr popax
        sta _lw_x
        stx _lw_x+1
line_init:
        lda _lw_x1                      ; dx = x1 - x0
        sec
        sbc _lw_x
        sta _lw_dx
        lda _lw_x1+1
        sbc _lw_x+1
        sta _lw_dx+1
        bmi @xneg                       ; x1 < x0
        ora _lw_dx
        bne @xpos                       ; x1 > x0
@xneg:  lda #0                          ; x1 <= x0: dx = -dx, sx = -1
        sec
        sbc _lw_dx
        sta _lw_dx
        lda #0
        sbc _lw_dx+1
        sta _lw_dx+1
        lda #$FF
        sta _lw_sx
        sta _lw_sx+1
        bne @y                          ; always
@xpos:  lda #1                          ; sx = +1
        sta _lw_sx
        lda #0
        sta _lw_sx+1
@y:     lda _lw_y1                      ; dy = y1 - y0
        sec
        sbc _lw_y
        sta _lw_dy
        lda _lw_y1+1
        sbc _lw_y+1
        sta _lw_dy+1
        bmi @yneg                       ; y1 < y0: dy is already -|y1 - y0|
        ora _lw_dy
        bne @ypos                       ; y1 > y0
@yneg:  lda #$FF                        ; y1 <= y0: sy = -1
        sta _lw_sy
        sta _lw_sy+1
        bne @err                        ; always
@ypos:  lda #0                          ; y1 > y0: dy = -dy, sy = +1
        sec
        sbc _lw_dy
        sta _lw_dy
        lda #0
        sbc _lw_dy+1
        sta _lw_dy+1
        lda #1
        sta _lw_sy
        lda #0
        sta _lw_sy+1
@err:   lda _lw_dx                      ; err = dx + dy
        clc
        adc _lw_dy
        sta _lw_err
        lda _lw_dx+1
        adc _lw_dy+1
        sta _lw_err+1
        lda #0
        sta _lw_end
        rts

; ---------------------------------------------------------------------
; solid_at: is (pt_x, pt_y) solid for a projectile? Terrain, or a tank
; pixel when the point is low enough to reach a tank (pt_y >= tanks_top).
; Out: A = 1 / 0 with the Z flag set to match.
; ---------------------------------------------------------------------
solid_at:
        jsr _solid_terrain
        tax                             ; (sets Z from A)
        bne @yes
        lda _pt_y                       ; signed pt_y - tanks_top < 0 ?
        cmp _tanks_top
        lda _pt_y+1
        sbc _tanks_top+1
        bvc :+
        eor #$80
:       bmi @no                         ; above every tank
        jsr _tank_at_pt
        tax
@yes:   rts
@no:    lda #0
        rts

; C = 1 if pm_x is outside the field (pm_x < 0 or pm_x >= 320)
nx_outside:
        lda _pm_x+1
        bmi @out                        ; negative
        cmp #>FIELD_W
        bcc @in                         ; < 256 (C = 0)
        bne @out                        ; >= 512
        lda _pm_x
        cmp #<FIELD_W                   ; C = 1 when >= 320
@in:    rts
@out:   sec
        rts

; hit_x/hit_y = pt_x/pt_y, return PS_HIT
hit_pt: lda _pt_x
        sta _hit_x
        lda _pt_x+1
        sta _hit_x+1
        lda _pt_y
        sta _hit_y
        lda _pt_y+1
        sta _hit_y+1
        lda #PS_HIT
        ldx #0
        rts

; =====================================================================
; unsigned char proj_step(Proj *pr, unsigned char check_hits)
;
; One tick of a projectile: move it (proj_move), then
;   - outside the field with walls on: proj_wall() in C (wrap, bounce,
;     concrete); it may end the shot or move the point back inside
;   - left or right of the field: PS_GONE
;   - below the last row: PS_HIT at the bottom row
;   - PH_POINT: hit when the new point is solid (cluster particles)
;   - PH_LINE: hit at the first solid point of the line from the
;     previous position to the new one (only with both on or below
;     the top of the screen)
; Otherwise the new point becomes the current one: PS_FLY.
; Hits are returned in hit_x/hit_y.
; In: A = check_hits, pr on the C stack. Out: A = PS_*, X = 0.
; =====================================================================
_proj_step:
        sta chk
        jsr popax
        jsr _proj_move                  ; (also sets pptr = pr)
        lda _shot_wall
        beq @inside                     ; no walls
        jsr nx_outside
        bcs @wall
        lda _pm_y+1
        bpl @inside                     ; inside, or below the field
@wall:  lda pptr
        ldx pptr+1
        jsr _proj_wall                  ; C, updates pm_x/pm_y
        cmp #PS_FLY
        beq @inside
        rts                             ; PS_HIT or PS_GONE
@inside:
        jsr nx_outside
        bcc @below
        lda #PS_GONE
        ldx #0
        rts
@below: lda _pm_y+1                     ; y >= FIELD_ROWS (and not negative)?
        bmi @tests
        bne @bottom
        lda _pm_y
        cmp #FIELD_ROWS
        bcc @tests
@bottom:
        lda _pm_x                       ; hit at (x, last row)
        sta _hit_x
        lda _pm_x+1
        sta _hit_x+1
        lda #FIELD_ROWS - 1
        sta _hit_y
        lda #0
        sta _hit_y+1
        lda #PS_HIT
        ldx #0
        rts
@tests: lda chk
        beq @fly                        ; PH_NONE
        cmp #PH_POINT
        bne @line
        lda _pm_x                       ; PH_POINT: test the new point
        sta _pt_x
        lda _pm_x+1
        sta _pt_x+1
        lda _pm_y
        sta _pt_y
        lda _pm_y+1
        sta _pt_y+1
        bmi @fly                        ; above the screen: open sky
        jsr solid_at
        beq @fly
        jmp hit_pt
@line:  lda _pm_y+1                     ; PH_LINE: both ends at y >= 0?
        bmi @fly
        ldy #P_PREVY+1
        lda (pptr),y
        bmi @fly
        ldy #P_PREVX                    ; walker from (prev_x, prev_y) ...
        lda (pptr),y
        sta _lw_x
        iny
        lda (pptr),y
        sta _lw_x+1
        iny
        lda (pptr),y
        sta _lw_y
        iny
        lda (pptr),y
        sta _lw_y+1
        lda _pm_x                       ; ... to (pm_x, pm_y)
        sta _lw_x1
        lda _pm_x+1
        sta _lw_x1+1
        lda _pm_y
        sta _lw_y1
        lda _pm_y+1
        sta _lw_y1+1
        jsr line_init
@walk:  jsr _line_next
        tax                             ; (sets Z from A)
        beq @fly                        ; whole line free
        lda _pt_y+1
        bmi @walk                       ; above the screen
        jsr solid_at
        beq @walk
        jmp hit_pt
@fly:   ldy #P_X                        ; x = prev_x = pm_x, y = prev_y = pm_y
        jsr @store
        ldy #P_PREVX
        jsr @store
        lda #PS_FLY
        ldx #0
        rts
@store: lda _pm_x
        sta (pptr),y
        iny
        lda _pm_x+1
        sta (pptr),y
        iny
        lda _pm_y
        sta (pptr),y
        iny
        lda _pm_y+1
        sta (pptr),y
        rts

; =====================================================================
; void spr_rows(void)
;
; Copy sr_h rows of a tank body (3 bytes = 24 pixels per row, from
; sr_src) into sprite rows at sr_dst, each row shifted right by sr_ox
; pixels to centre the tank in the 24-pixel sprite. The three bytes are
; shifted as one 24-bit value: lsr/ror/ror moves bits across the bytes.
; Changes sr_h.
; =====================================================================
_spr_rows:
        ldy #0                          ; byte offset, same in both
@row:   lda _sr_h
        beq @done
        dec _sr_h
        lda (_sr_src),y
        sta s0
        iny
        lda (_sr_src),y
        sta s1
        iny
        lda (_sr_src),y                 ; byte 2 stays in A
        ldx _sr_ox
        beq @store
@shift: lsr s0                          ; 24-bit shift right by one
        ror s1
        ror a
        dex
        bne @shift
@store: sta (_sr_dst),y                 ; byte 2
        dey
        lda s1
        sta (_sr_dst),y                 ; byte 1
        dey
        lda s0
        sta (_sr_dst),y                 ; byte 0
        iny                             ; next row
        iny
        iny
        bne @row                        ; always (Y <= 33)
@done:  rts

; =====================================================================
; void color_box(int x, int y, unsigned char r, unsigned char color)
;
; Paint the colour RAM of all character cells touched by the square
; x - r .. x + r, y - r .. y + r (logical px; the field starts at screen
; line 16) with color, clipped to the field (columns 0..39, rows 2..24):
;     c0 = (x - r) >> 3        c1 = (x + r) >> 3
;     r0 = (y - r + 16) >> 3   r1 = (y + r + 16) >> 3
; (arithmetic shifts: one logical px is 1/8 of a cell, two hires px).
; In: A = color; r, y, x on the C stack.
; =====================================================================
_color_box:
        sta cb_col
        jsr popa
        sta cb_r
        jsr popax                       ; y + 16 -> r0 (- r) and r1 (+ r)
        clc
        adc #16
        bcc :+
        inx
:       jsr cb_range                    ; (A/X - r) >> 3, (A/X + r) >> 3
        stx cb_r0                       ; X = low >> 3, Y = high >> 3
        sty cb_r1
        lda cb_lo+1
        sta cb_r0+1
        lda cb_hi+1
        sta cb_r1+1
        jsr popax                       ; x -> c0, c1
        jsr cb_range
        stx cb_c0
        sty cb_c1
        lda cb_lo+1
        sta cb_c0+1
        lda cb_hi+1
        sta cb_c1+1

        ; clamp: c0 >= 0, c1 <= 39, r0 >= 2, r1 <= 24 (signed 16-bit)
        lda cb_c0+1
        bpl :+
        lda #0                          ; c0 < 0 -> 0
        sta cb_c0
        sta cb_c0+1
:       lda cb_c1+1
        bmi @none                       ; c1 < 0: left of the screen
        bne @c1max                      ; c1 >= 256
        lda cb_c1
        cmp #40
        bcc :+
@c1max: lda #39
        sta cb_c1
:       lda cb_r0+1
        bmi @r0min
        bne @none                       ; r0 >= 256
        lda cb_r0
        cmp #2
        bcs :+
@r0min: lda #2
        sta cb_r0
:       lda cb_r1+1
        bmi @none                       ; r1 < 0
        bne @r1max
        lda cb_r1
        cmp #25
        bcc :+
@r1max: lda #24
        sta cb_r1
:       lda cb_c0+1                     ; c0 >= 256: right of the screen
        bne @none
        lda cb_c1                       ; c0 > c1 or r0 > r1: nothing
        cmp cb_c0
        bcc @none
        lda cb_r1
        cmp cb_r0
        bcc @none

        ldx cb_r0                       ; rows r0 .. r1
@row:   lda crow_lo,x                   ; cptr = colour RAM row + c0
        clc
        adc cb_c0
        sta cptr
        lda crow_hi,x
        adc #0
        sta cptr+1
        lda cb_c1                       ; Y = c1 - c0 .. 0
        sec
        sbc cb_c0
        tay
        lda cb_col
:       sta (cptr),y
        dey
        bpl :-
        cpx cb_r1
        inx
        bcc @row
@none:  rts

; cb_range: for v = A/X (signed) and r = cb_r:
;     cb_lo = (v - r) >> 3,  cb_hi = (v + r) >> 3   (arithmetic shifts)
; Out also: X = low byte of cb_lo, Y = low byte of cb_hi.
cb_range:
        sta cb_v
        stx cb_v+1
        sec                             ; cb_lo = v - r
        sbc cb_r
        sta cb_lo
        txa
        sbc #0
        sta cb_lo+1
        lda cb_v                        ; cb_hi = v + r
        clc
        adc cb_r
        sta cb_hi
        lda cb_v+1
        adc #0
        sta cb_hi+1
        ldx #3                          ; both >> 3, keeping the sign
@sh:    lda cb_lo+1
        cmp #$80                        ; C = sign bit
        ror cb_lo+1
        ror cb_lo
        lda cb_hi+1
        cmp #$80
        ror cb_hi+1
        ror cb_hi
        dex
        bne @sh
        ldx cb_lo
        ldy cb_hi
        rts

; =====================================================================
; void brush(unsigned char c, unsigned char r)
;
; Digger tunnel: set pixel (c, r) and its left, right, upper and lower
; neighbours (inside the field) to sky.
; In: A = r, c on the C stack.
; =====================================================================
_brush:
        sta _bm_y
        jsr popa
        sta _bm_x
brush_xy:                               ; entry with bm_x, bm_y already set
        lda #0                          ; PIX_SKY
        sta _bm_v
        jsr _bm_put                     ; centre
        ldx _bm_x
        beq :+                          ; c = 0: no left neighbour
        dec _bm_x
        jsr _bm_put
        inc _bm_x
:       lda _bm_x
        cmp #FIELD_COLS - 1
        bcs :+                          ; c = 159: no right neighbour
        inc _bm_x
        jsr _bm_put
        dec _bm_x
:       lda _bm_y
        beq :+                          ; r = 0: no upper neighbour
        dec _bm_y
        jsr _bm_put
        inc _bm_y
:       lda _bm_y
        cmp #FIELD_ROWS - 1
        bcs :+                          ; last row: no lower neighbour
        inc _bm_y
        jsr _bm_put
:       rts
