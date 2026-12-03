;
; ground.s - ground colours: wavy strata in three shades
;
; Ground pixels (value 2) take their colour from the low nibble of the
; screen RAM cell they are in, so the ground can change colour per 4 x 8
; pixel cell. field_colors_restore gives each cell one of three shades
; (terrain.c picks them per round: light, the ground colour, dark):
;
;   - strata: a list of 32 layers, each one cell row thick, in runs of
;     one or two layers of a shade (half the ground colour, 3/8 dark,
;     1/8 light);
;   - each cell column shifts the layers by 0..3 rows, a random walk from
;     column to column, so the strata wave;
;   - one cell in 16 gets the next shade: rocks;
;   - a cell whose shade is the sky colour of its row gets the ground
;     colour instead, so the ground never blends into the sky.
;
; The colours stay where they are when terrain moves, so craters cut
; through the layers. The pattern comes from its own random generator,
; started from strata_seed (set by terrain.c once per round), so every
; call draws the same pattern, and the game's random numbers are not
; used.
;
; Colour RAM (value 3: napalm, effects) is set to orange, the screen RAM
; high nibble (value 1: stars, trails) to light grey, as before.
;
        .export _field_colors_restore
        .import _ground_shade, _strata_seed             ; terrain.c
        .import _sky_band, _band_count                  ; hw.s
        .importzp ptr1, ptr2

SCREEN      = $8400
CRAM        = $D800
ROW0        = 2                         ; first character row of the field
ROWS        = 23
COL_LGREY   = 15
COL_ORANGE  = 8
LAYERS      = 32

        .segment "BSS"
gs:         .res 2      ; the generator's state
layer:      .res LAYERS ; shade (0 light, 1 ground, 2 dark) per layer
wave:       .res 40     ; layer shift per cell column
gk:         .res 1
grow:       .res 1
gsky:       .res 1      ; sky colour of this row

        .segment "CODE"

; A = next random byte (16-bit xorshift 7/9/8, as fastmath.s rnd)
grnd:   lda gs+1                        ; s ^= s << 7
        lsr
        lda gs
        ror
        eor gs+1
        sta gs+1
        lda #0
        ror
        eor gs
        sta gs
        lda gs+1                        ; s ^= s >> 9
        lsr
        eor gs
        sta gs
        eor gs+1                        ; s ^= s << 8
        sta gs+1
        rts

; void field_colors_restore(void)
_field_colors_restore:
        lda _strata_seed
        sta gs
        lda _strata_seed+1
        sta gs+1

        ldx #0                          ; layers: runs of 1 or 2
@run:   jsr grnd
        and #7
        ldy #1                          ; 0..3: the ground colour
        cmp #4
        bcc :+
        ldy #2                          ; 4..6: dark
        cmp #7
        bcc :+
        ldy #0                          ; 7: light
:       jsr grnd
        and #1                          ; run length - 1
        sta gk
:       tya
        sta layer,x
        inx
        cpx #LAYERS
        bcs @waves
        dec gk
        bpl :-
        jmp @run

@waves: ldy #1                          ; per column shift: random walk 0..3
        ldx #0
@wc:    jsr grnd
        and #3
        bne :+
        dey                             ; 0: one row up
        bpl @ws
        iny
        jmp @ws
:       cmp #1
        bne @ws
        iny                             ; 1: one row down
        cpy #4
        bcc @ws
        dey
@ws:    tya
        sta wave,x
        inx
        cpx #40
        bcc @wc

        lda #<(SCREEN + ROW0 * 40)      ; the cells
        sta ptr1
        lda #>(SCREEN + ROW0 * 40)
        sta ptr1+1
        lda #<(CRAM + ROW0 * 40)
        sta ptr2
        lda #>(CRAM + ROW0 * 40)
        sta ptr2+1
        lda #0
        sta grow
@row:   ldx #0                          ; sky colour of the row
        lda _band_count
        cmp #2
        bcc :+
        ldx grow
:       lda _sky_band,x
        sta gsky
        ldy #0
@cell:  lda grow                        ; shade = layer[(row + wave) & 31]
        clc
        adc wave,y
        and #LAYERS - 1
        tax
        lda layer,x
        tax
        jsr grnd                        ; 1 in 16: a rock, the next shade
        and #15
        bne :+
        inx
        cpx #3
        bcc :+
        ldx #0
:       lda _ground_shade,x
        cmp gsky                        ; the sky's colour here: ground colour
        bne :+
        lda _ground_shade+1
:       ora #COL_LGREY << 4
        sta (ptr1),y
        lda #COL_ORANGE
        sta (ptr2),y
        iny
        cpy #40
        bcc @cell
        lda ptr1                        ; next row
        clc
        adc #40
        sta ptr1
        bcc :+
        inc ptr1+1
:       lda ptr2
        clc
        adc #40
        sta ptr2
        bcc :+
        inc ptr2+1
:       inc grow
        lda grow
        cmp #ROWS
        bcc @row
        rts
