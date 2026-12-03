;
; bitmap.s - multicolor bitmap = terrain map (160 x 184 field)
;
; Field row 0 is screen row 16 (character row 2), so field rows are
; cell aligned. Pixel values (2 bits):
;   0 = sky, 1 = trail/star (behaves like sky), 2 = ground, 3 = napalm/effect
;
; Arguments are passed in zero page: bm_x (column 0..159), bm_x2,
; bm_y (row 0..183), bm_v (value 0..3). Callers keep them in range.
;

        .exportzp _bm_x, _bm_x2, _bm_y, _bm_v, _bm_lx1, _bm_lx2, _bm_ly
        .export _bm_init, _bm_get, _bm_put, _bm_hspan, _bm_drop, _bm_top, _bm_compact, _bm_lspan

BITMAP      = $A000
FIELD_BASE  = BITMAP + 2 * 320
FIELD_ROWS  = 184
FIELD_COLS  = 160

        .segment "ZEROPAGE"

_bm_x:  .res 1
_bm_x2: .res 1
_bm_y:  .res 1
_bm_v:  .res 1
_bm_lx1: .res 2                 ; bm_lspan: logical x from (signed)
_bm_lx2: .res 2                 ; logical x to (signed, >= bm_lx1)
_bm_ly:  .res 2                 ; row (signed)
ptr:    .res 2
uptr:   .res 2
sptr:   .res 2
tmp:    .res 2
cnt:    .res 1
col:    .res 1
row:    .res 1
srow:   .res 1
upper:  .res 1
lower:  .res 1
thick:  .res 1
flags:  .res 1
mmask:  .res 1
gbits:  .res 1
cnts:   .res 4                  ; bm_compact: ground count / first ground row per sub-column
cells:  .res 1
bcol:   .res 1
bval:   .res 1
dstart: .res 1                  ; bm_drop: first (lowest) row to scan
tmin:   .res 1                  ; bm_compact: first ground row, lowest and
tmax:   .res 1                  ;   highest over the four sub-columns

        .segment "BSS"

rowlo:  .res FIELD_ROWS
rowhi:  .res FIELD_ROWS
collo:  .res FIELD_COLS
colhi:  .res FIELD_COLS
colpos: .res FIELD_COLS

        .segment "RODATA"

; index = pos * 4 + value
clrmask4:
        .byte $3F, $3F, $3F, $3F
        .byte $CF, $CF, $CF, $CF
        .byte $F3, $F3, $F3, $F3
        .byte $FC, $FC, $FC, $FC
valtab:
        .byte $00, $40, $80, $C0
        .byte $00, $10, $20, $30
        .byte $00, $04, $08, $0C
        .byte $00, $01, $02, $03
fullpat:
        .byte $00, $55, $AA, $FF
posmask:
        .byte $C0, $30, $0C, $03
gpat:                           ; ground (%10) at each position
        .byte $80, $20, $08, $02

        .segment "CODE"

; ---------------------------------------------------------------------
_bm_init:
        lda #<FIELD_BASE
        sta ptr
        lda #>FIELD_BASE
        sta ptr+1
        ldy #0
@rows:  lda ptr
        sta rowlo,y
        lda ptr+1
        sta rowhi,y
        tya
        and #7
        cmp #7
        beq @cell
        inc ptr
        bne @rnext
        inc ptr+1
        jmp @rnext
@cell:  lda ptr
        clc
        adc #<313
        sta ptr
        lda ptr+1
        adc #>313
        sta ptr+1
@rnext: iny
        cpy #FIELD_ROWS
        bne @rows

        ldx #0
@cols:  txa
        and #3
        sta colpos,x
        txa
        lsr
        lsr
        sta tmp
        lda #0
        sta tmp+1
        asl tmp
        rol tmp+1
        asl tmp
        rol tmp+1
        asl tmp
        rol tmp+1
        lda tmp
        sta collo,x
        lda tmp+1
        sta colhi,x
        inx
        cpx #FIELD_COLS
        bne @cols
        rts

; ptr = address of byte holding (bm_x, bm_y); X = bm_x
setptr:
        ldy _bm_y
        ldx _bm_x
        lda rowlo,y
        clc
        adc collo,x
        sta ptr
        lda rowhi,y
        adc colhi,x
        sta ptr+1
        rts

; ---------------------------------------------------------------------
; unsigned char bm_get(void): value 0..3 of (bm_x, bm_y)
_bm_get:
        jsr setptr
        ldy #0
        lda (ptr),y
        ldy colpos,x
        beq @p0
        dey
        beq @p1
        dey
        beq @p2
        and #3
        ldx #0
        rts
@p0:    lsr
        lsr
@p1:    lsr
        lsr
@p2:    lsr
        lsr
        and #3
        ldx #0
        rts

; void bm_put(void): set (bm_x, bm_y) to bm_v
_bm_put:
        jsr setptr
        lda colpos,x
        asl
        asl
        ora _bm_v
        tax
        ldy #0
        lda (ptr),y
        and clrmask4,x
        ora valtab,x
        sta (ptr),y
        rts

; ---------------------------------------------------------------------
; void bm_hspan(void): fill columns bm_x..bm_x2 (bm_x <= bm_x2) of row bm_y
_bm_hspan:
        jsr setptr
        lda _bm_x2
        sec
        sbc _bm_x
        sta cnt                 ; pixels left - 1
        lda colpos,x
        asl
        asl
        ora _bm_v
        tax                     ; X = pos * 4 + value
        ldy #0
@loop:  cpx #4                  ; at a byte boundary with 4+ pixels left?
        bcs @pixel
        lda cnt
        cmp #3
        bcc @pixel
        lda fullpat,x
        sta (ptr),y
        lda cnt
        sec
        sbc #4
        bcc @done
        sta cnt
        jmp @nextbyte
@pixel: lda (ptr),y
        and clrmask4,x
        ora valtab,x
        sta (ptr),y
        lda cnt
        beq @done
        dec cnt
        txa
        clc
        adc #4
        cmp #16
        bcc @same
        and #3
        tax
@nextbyte:
        lda ptr
        clc
        adc #8
        sta ptr
        bcc @loop
        inc ptr+1
        jmp @loop
@same:  tax
        jmp @loop
@done:  rts

; ---------------------------------------------------------------------
; void bm_drop(void): let loose ground fall in columns bm_x..bm_x2,
; scanning upward from row bm_y (rows below it cannot change: the terrain
; is always kept collapsed, so callers pass the lowest row they touched).
;
; One bottom-up pass per column. The read position walks up from the
; bottom row; every ground pixel found moves to the write position, which
; is the next free row of the pile. Napalm pixels are barriers (the pile
; restarts above them); trail/star pixels are left where they are unless
; the pile covers them. Rows are walked as cell base + line (0..7) with
; (ptr),y, so no per-row pointer arithmetic except at cell boundaries.
_bm_drop:
        lda _bm_y
        cmp #FIELD_ROWS
        bcc :+
        lda #FIELD_ROWS - 1
:       sta dstart
        lda _bm_x
        sta col
@column:
        ldx col
        ldy colpos,x
        lda posmask,y
        sta mmask
        eor #$FF
        sta tmp                 ; clear mask
        lda gpat,y
        sta gbits
        ldy dstart
        tya
        and #7
        sta row                 ; read line in cell
        sta srow                ; write line in cell
        lda rowlo,y             ; cell base of the start row = row address - line
        sec
        sbc row
        sta ptr
        lda rowhi,y
        sbc #0
        sta ptr+1
        lda ptr
        clc
        adc collo,x
        sta ptr                 ; read cell base
        sta uptr                ; write cell base
        lda ptr+1
        adc colhi,x
        sta ptr+1
        sta uptr+1
        lda dstart
        sta upper               ; read row number
        sta lower               ; write row number

@row:   ldy row
        lda (ptr),y
        and mmask
        beq @next               ; sky
        cmp mmask
        beq @barrier            ; napalm
        cmp gbits
        bne @next               ; trail / star
        lda upper               ; ground: move it to the write position
        cmp lower
        beq @wstep
        lda (ptr),y
        and tmp
        sta (ptr),y
        ldy srow
        lda (uptr),y
        and tmp
        ora gbits
        sta (uptr),y
@wstep: dec lower               ; write position one row up
        dec srow
        bpl @next
        lda #7
        sta srow
        lda uptr
        sec
        sbc #<320
        sta uptr
        lda uptr+1
        sbc #>320
        sta uptr+1
        jmp @next
@barrier:
        lda ptr                 ; pile restarts just above the barrier
        sta uptr
        lda ptr+1
        sta uptr+1
        lda row
        sta srow
        lda upper
        sta lower
        jmp @wstep
@next:  lda upper               ; read position one row up
        beq @colend
        dec upper
        dec row
        bpl @row
        lda #7
        sta row
        lda ptr
        sec
        sbc #<320
        sta ptr
        lda ptr+1
        sbc #>320
        sta ptr+1
        jmp @row
@colend:
        lda col
        cmp _bm_x2
        bcs @end
        inc col
        jmp @column
@end:   rts

; ---------------------------------------------------------------------
; unsigned char bm_top(void): first row of column bm_x holding ground or
; napalm (value >= 2), or FIELD_ROWS if the column is empty
_bm_top:
        ldx _bm_x
        ldy colpos,x
        lda gpat,y              ; high bit of the pixel pair
        sta gbits
        lda #<FIELD_BASE
        clc
        adc collo,x
        sta ptr
        lda #>FIELD_BASE
        adc colhi,x
        sta ptr+1
        lda #0
        sta upper
        tay
@loop:  lda (ptr),y
        and gbits
        bne @found
        inc upper
        lda upper
        cmp #FIELD_ROWS
        beq @found
        iny
        cpy #8
        bne @loop
        ldy #0
        lda ptr
        clc
        adc #<320
        sta ptr
        lda ptr+1
        adc #>320
        sta ptr+1
        jmp @loop
@found: lda upper
        ldx #0
        rts

; ---------------------------------------------------------------------
; void bm_compact(void): fast collapse for freshly generated terrain,
; which holds only sky and ground pixels. All ground of every column moves
; to the bottom. Works on whole bytes (4 columns at a time): pass 1 counts
; ground per sub-column, pass 2 repaints each byte column top to bottom.
_bm_compact:
        lda #0
        sta bcol
@bytecol:
        lda bcol                ; ptr = FIELD_BASE + bcol * 8
        asl
        asl
        asl
        sta ptr
        lda #0
        rol                     ; carry of the last shift (bcol >= 32)
        sta ptr+1
        lda ptr
        clc
        adc #<FIELD_BASE
        sta ptr
        sta uptr
        lda ptr+1
        adc #>FIELD_BASE
        sta ptr+1
        sta uptr+1
        lda #0
        sta cnts
        sta cnts+1
        sta cnts+2
        sta cnts+3

        lda #23                 ; pass 1: count ground pixels
        sta cells
@c1:    ldy #0
@l1:    lda (ptr),y             ; only %00 and %10 pairs here, so the
        beq @n1                 ; high bit of each pair is "ground"
        cmp #$AA                ; all sky: nothing; all ground: count 4
        bne @mixed
        inc cnts
        inc cnts+1
        inc cnts+2
        inc cnts+3
        bne @n1                 ; always (counts stay below 256)
@mixed: asl                     ; bit 7: pixel 0
        bcc :+
        inc cnts
:       asl                     ; bit 5: pixel 1
        asl
        bcc :+
        inc cnts+1
:       asl                     ; bit 3: pixel 2
        asl
        bcc :+
        inc cnts+2
:       asl                     ; bit 1: pixel 3
        asl
        bcc @n1
        inc cnts+3
@n1:    iny
        cpy #8
        bne @l1
        lda ptr
        clc
        adc #<320
        sta ptr
        lda ptr+1
        adc #>320
        sta ptr+1
        dec cells
        bne @c1

        ldx #3                  ; first ground row = 184 - count;
        lda #FIELD_ROWS         ; tmin/tmax: smallest and largest of them
        sta tmin
        lda #0
        sta tmax
@thr:   lda #FIELD_ROWS
        sec
        sbc cnts,x
        sta cnts,x
        cmp tmin
        bcs :+
        sta tmin
:       cmp tmax
        bcc :+
        sta tmax
:       dex
        bpl @thr

        lda uptr                ; pass 2: repaint
        sta ptr
        lda uptr+1
        sta ptr+1
        lda #23
        sta cells
        ldx #0                  ; row number
@c2:    ldy #0
@l2:    lda #0                  ; rows above every threshold: all sky
        cpx tmin
        bcc @put
        lda #$AA                ; rows below every threshold: all ground
        cpx tmax
        bcs @put
        lda #0                  ; in between: pixel by pixel
        cpx cnts
        bcc :+
        ora #$80
:       cpx cnts+1
        bcc :+
        ora #$20
:       cpx cnts+2
        bcc :+
        ora #$08
:       cpx cnts+3
        bcc :+
        ora #$02
:
@put:   sta (ptr),y
        inx
        iny
        cpy #8
        bne @l2
        lda ptr
        clc
        adc #<320
        sta ptr
        lda ptr+1
        adc #>320
        sta ptr+1
        dec cells
        bne @c2

        inc bcol
        lda bcol
        cmp #40
        beq @done
        jmp @bytecol
@done:  rts

; ---------------------------------------------------------------------
; void bm_lspan(void): fill logical x bm_lx1..bm_lx2 (signed, 0..319 on
; screen, bm_lx1 <= bm_lx2) of row bm_ly (signed) with bm_v, clipped.
_bm_lspan:
        lda _bm_ly+1            ; row outside 0..183?
        bne @out
        lda _bm_ly
        cmp #FIELD_ROWS
        bcs @out
        sta _bm_y
        lda _bm_lx2+1           ; right end left of the screen?
        bmi @out
        lda _bm_lx1+1
        bmi @left0              ; left end negative -> column 0
        cmp #1
        bcc @leftok
        bne @out                ; >= 512
        lda _bm_lx1
        cmp #$40                ; >= 320
        bcs @out
@leftok:
        lda _bm_lx1+1
        lsr
        lda _bm_lx1
        ror
        sta _bm_x
        jmp @right
@left0: lda #0
        sta _bm_x
@right: lda _bm_lx2+1
        cmp #1
        bcc @rightok
        bne @right159
        lda _bm_lx2
        cmp #$40
        bcs @right159
@rightok:
        lda _bm_lx2+1
        lsr
        lda _bm_lx2
        ror
        sta _bm_x2
        jmp _bm_hspan
@right159:
        lda #FIELD_COLS - 1
        sta _bm_x2
        jmp _bm_hspan
@out:   rts
