;
; clouds.s - clouds drifting with the wind, on sprites shared with tanks
;
; Three clouds at the top of the field on sprites 5, 6 and 7. Below the
; clouds the same sprites show players 6..8 (sprite multiplexing): the
; tanks are lower on the screen than the clouds, so one sprite can show a
; cloud at the top and a tank further down in the same frame.
;
;   bottom IRQ (cloud_frame): move the clouds and set sprites 5..7 up as
;       clouds for the next frame;
;   spr_line IRQ (cloud_restore): just below the clouds, set the sprites
;       that tanks share back to their tanks.
;
; A sprite is shown for 21 raster lines from its Y position (it cannot be
; reused before), so the clouds are not stretched vertically: 16-row
; shapes, 21 lines. spr_line is RESTORE_LEAD lines above the highest tank that
; shares a sprite (from the tank's shadow Y); a cloud on a shared sprite
; only shows if it ends above that line. Normally all clouds are higher
; than every tank; a tank that drives up a hill into the cloud band just
; hides the cloud on its sprite until it is lower again.
;
; The tank code (tank.s) keeps each sprite's position, enable bit and
; colour in the shadow tables here; it writes sprites 0..4 directly and
; leaves 5..7 to cloud_restore.
;
; A cloud is multicolor and x-expanded (48 x 16 pixels): white with light
; grey and grey shading. It has priority below the bitmap's foreground, so
; it passes behind the hills, and over the sky and stars (pixel values 0
; and 1 are background). cloud_frame moves every cloud by the wind's
; drift on shots, wind * 20 / 256 pixels a frame (the projectile code adds
; the same, shot_wind, every tick), so the clouds always match the wind of
; the moment. They wrap around: out at one side, in at the other.
;
        .export _clouds_new_round, cloud_frame, cloud_restore, spr_line
        .export _spr_ena, _spr_col, spr_xl, spr_y, spr_msb
        .macpack longbranch
        .import _g, _full_text, _player_colors, _strata_seed

G_NPLAYERS  = 136
G_WIND      = 138
SPRPTR      = $87F8
SPRBLOCK0   = 32                        ; tank sprite i: block 32 + i
CLOUD_DATA  = $8A00                     ; shapes: blocks 40, 41, 42
CLOUD_BLOCK = 40
NCLOUDS     = 3
FIRST       = 5                         ; clouds on sprites 5, 6, 7
CLOUD_BITS  = $E0
COL_WHITE   = 1
COL_GREY    = 12
COL_LGREY   = 15
WRAP_W      = 368                       ; x runs -48 .. 319, then wraps
CLOUD_TOP   = 50 + 16 + 1               ; first field line: 67
SPR_LINES   = 21                        ; a sprite is shown for 21 lines
RESTORE_LEAD = 10                       ; spr_line this many lines above the
                                        ;   highest shared tank: IRQ entry
                                        ;   and cloud_restore take ~5 lines
                                        ;   (more with badlines), and every
                                        ;   write must land before the
                                        ;   sprite's first line

        .segment "BSS"
; tank shadows (tank.s writes them)
_spr_ena:   .res 1      ; tank sprites on
_spr_col:   .res 8      ; tank colours
spr_xl:     .res 8      ; X low byte
spr_y:      .res 8      ; Y
spr_msb:    .res 1      ; X bit 8 (bit i = sprite i)
; clouds
spr_line:   .res 1      ; raster line of cloud_restore, 0 = none
cl_f:       .res NCLOUDS        ; x: fraction (1/256 px), low, high
cl_xl:      .res NCLOUDS
cl_xh:      .res NCLOUDS
cl_y:       .res NCLOUDS        ; sprite Y
cl_blk:     .res NCLOUDS        ; sprite block (shape)
cl_sx:      .res NCLOUDS        ; sprite X low byte
cl_msb:     .res 1      ; their X bit 8 (sprite bits)
cl_vis:     .res 1      ; clouds shown this frame (sprite bits)
shared:     .res 1      ; sprites 5..7 that tanks use too
cl_d0:      .res 1      ; drift this frame (signed, 1/256 px)
cl_d1:      .res 1
cl_d2:      .res 1
cl_s:       .res 1      ; random state
cl_t:       .res 1
cl_u:       .res 1

        .segment "RODATA"

; shapes: multicolor, 12 x 16 pixels (each row twice: as tall as the
; stretched 8-row design); %01 light grey, %10 white, %11 grey
.macro  ROW2    p1, p2, p3
        .byte p1, p2, p3, p1, p2, p3
.endmacro
shapes:
        ROW2 $00, $A0, $00
        ROW2 $0A, $A8, $A0
        ROW2 $2A, $AA, $A8
        ROW2 $AA, $AA, $AA
        ROW2 $AA, $AA, $AA
        ROW2 $6A, $AA, $A9
        ROW2 $16, $AA, $94
        ROW2 $0D, $55, $70
        .res 16
        ROW2 $00, $02, $80
        ROW2 $0A, $0A, $A0
        ROW2 $2A, $AA, $A8
        ROW2 $AA, $AA, $A9
        ROW2 $6A, $AA, $A4
        ROW2 $15, $A9, $50
        ROW2 $03, $D7, $C0
        .res 22
        ROW2 $02, $A0, $00
        ROW2 $2A, $A8, $A0
        ROW2 $AA, $AA, $A8
        ROW2 $AA, $AA, $AA
        ROW2 $6A, $AA, $AA
        ROW2 $1A, $AA, $A9
        ROW2 $05, $5A, $94
        ROW2 $03, $CD, $70
        .res 16
cl_ybase:   .byte CLOUD_TOP, CLOUD_TOP + 6, CLOUD_TOP + 12   ; staggered
bits:       .byte $01, $02, $04, $08, $10, $20, $40, $80

        .segment "CODE"

; A = a random byte (own generator: the game's random numbers stay as
; they are)
crnd:   lda cl_s
        asl
        bcc :+
        eor #$1D
:       sta cl_s
        rts

; void clouds_new_round(void): shapes, places and shades for a new round
_clouds_new_round:
        sei
        ldx #3 * 64 - 1                 ; the shapes
:       lda shapes,x
        sta CLOUD_DATA,x
        dex
        cpx #$FF
        bne :-
        lda _strata_seed                ; (per round, from terrain.c)
        ora #1
        sta cl_s
        lda #0                          ; sprites 5..7 shared with tanks?
        ldx _g+G_NPLAYERS
:       cpx #FIRST + 1
        bcc :+
        dex
        ora bits,x
        jmp :-
:       sta shared
        ldx #NCLOUDS - 1
@cl:    jsr crnd                        ; shape 0..2
        and #3
        cmp #3
        bcc :+
        lda #1
:       clc
        adc #CLOUD_BLOCK
        sta cl_blk,x
        jsr crnd                        ; y: staggered band + 0..3
        and #3
        clc
        adc cl_ybase,x
        sta cl_y,x
        jsr crnd                        ; x: 0 .. 319
        sta cl_xl,x
        jsr crnd
        and #1
        sta cl_xh,x
        beq :+
        lda cl_xl,x
        and #$3F
        sta cl_xl,x
:       lda #0
        sta cl_f,x
        dex
        bpl @cl
        lda #COL_LGREY
        sta $D025
        lda #COL_GREY
        sta $D026
        lda shared                      ; no sharing: the sprites' fixed
        bne @done                       ;   settings once, here
        ldx #NCLOUDS - 1
:       txa
        clc
        adc #FIRST
        tay
        lda cl_blk,x
        sta SPRPTR,y
        lda #COL_WHITE
        sta $D027,y
        tya
        asl
        tay
        lda cl_y,x
        sta $D001,y
        dex
        bpl :-
        lda #CLOUD_BITS
        sta $D01C
        sta $D01D
        sta $D01B
        lda #0
        sta $D017
@done:  cli
        rts

; ---------------------------------------------------------------------
; cloud_frame: bottom raster IRQ, below the field: move the clouds, set
; sprites 5..7 up as clouds for the next frame, choose spr_line.
; Uses only its own variables.
cloud_frame:
        lda #0
        sta spr_line
        lda _full_text                  ; text screens: no sprites (also
        beq :+                          ;   undoes a raster IRQ that turned
        lda #0                          ;   them on just before full_text
        sta $D015                       ;   was set)
        rts
:       jsr move
        lda shared                      ; no tank on sprites 5..7: only the
        bne @full                       ;   X positions change (the rest was
        ldx #NCLOUDS - 1                ;   set by clouds_new_round)
:       txa
        clc
        adc #FIRST
        asl
        tay
        lda cl_sx,x
        sta $D000,y
        dex
        bpl :-
        lda $D010
        and #<~CLOUD_BITS
        ora cl_msb
        sta $D010
        lda $D015
        ora #CLOUD_BITS
        sta $D015
        rts
@full:  lda #$FF                        ; highest shared tank: its sprite Y
        sta cl_t
        ldx #7
@tk:    lda bits,x
        and shared
        and _spr_ena
        beq :+
        lda spr_y,x
        cmp cl_t
        bcs :+
        sta cl_t
:       dex
        cpx #FIRST
        bcs @tk
        lda cl_t                        ; spr_line = RESTORE_LEAD above it
        cmp #$FF                        ;   (if any)
        beq @vis
        sec
        sbc #RESTORE_LEAD
        bcc :+
        cmp #CLOUD_TOP + 2              ; (at least below the split IRQ)
        bcs :++
:       lda #CLOUD_TOP + 2
:       sta spr_line
@vis:   lda #0                          ; clouds that fit
        sta cl_vis
        ldx #NCLOUDS - 1
@v:     lda bits+FIRST,x
        and shared
        beq @show                       ; no tank on it: always
        lda spr_line
        beq @show
        lda cl_y,x
        clc
        adc #SPR_LINES
        cmp spr_line
        beq @show
        bcs @nv                         ; would still show at spr_line
@show:  lda bits+FIRST,x
        ora cl_vis
        sta cl_vis
@nv:    dex
        bpl @v
        ldx #NCLOUDS - 1                ; sprites 5..7: clouds
@set:   txa
        clc
        adc #FIRST
        tay
        lda cl_blk,x
        sta SPRPTR,y
        lda #COL_WHITE
        sta $D027,y
        tya
        asl
        tay
        lda cl_sx,x
        sta $D000,y
        lda cl_y,x
        sta $D001,y
        dex
        bpl @set
        lda $D010
        and #<~CLOUD_BITS
        ora cl_msb
        sta $D010
        lda #CLOUD_BITS                 ; multicolor, x-expanded, behind
        sta $D01C                       ;   the ground; tanks: none of it
        sta $D01D
        sta $D01B
        lda #0
        sta $D017
        lda _spr_ena                    ; tanks 0..4 and the clouds
        and #<~CLOUD_BITS
        ora cl_vis
        sta $D015
        rts

; move the clouds by the drift; cl_sx / cl_msb = their sprite X
move:   lda _g+G_WIND                   ; drift = wind * 20 (1/256 px):
        sta cl_d0                       ;   wind * 4 + wind * 16
        ldy #0
        cmp #$80
        bcc :+
        dey
:       sty cl_d1
        sty cl_d2                       ; (sign of the 24-bit drift)
        asl cl_d0                       ; * 4
        rol cl_d1
        asl cl_d0
        rol cl_d1
        lda cl_d0                       ; cl_t:cl_u = * 16
        sta cl_t
        lda cl_d1
        sta cl_u
        asl cl_t
        rol cl_u
        asl cl_t
        rol cl_u
        lda cl_d0
        clc
        adc cl_t
        sta cl_d0
        lda cl_d1
        adc cl_u
        sta cl_d1
        lda #0
        sta cl_msb
        ldx #NCLOUDS - 1
@cl:    lda cl_f,x                      ; x += drift
        clc
        adc cl_d0
        sta cl_f,x
        lda cl_xl,x
        adc cl_d1
        sta cl_xl,x
        lda cl_xh,x
        adc cl_d2
        sta cl_xh,x
        bmi @left                       ; x < 0: maybe off the left side
        cmp #>320                       ; x >= 320: back in at the left
        bcc @pos
        lda cl_xl,x
        cmp #<320
        bcc @pos
        sbc #<WRAP_W
        sta cl_xl,x
        lda cl_xh,x
        sbc #>WRAP_W
        sta cl_xh,x
        jmp @pos
@left:  cmp #$FF                        ; x < -48: back in at the right
        bne @wrapr
        lda cl_xl,x
        cmp #<-48
        bcs @pos
@wrapr: lda cl_xl,x
        clc
        adc #<WRAP_W
        sta cl_xl,x
        lda cl_xh,x
        adc #>WRAP_W
        sta cl_xh,x
@pos:   lda cl_xl,x                     ; sprite X = x + 24; negative values
        clc                             ;   + 504 (the left border, PAL)
        adc #24
        sta cl_sx,x
        lda cl_xh,x
        adc #0
        bpl :+
        lda cl_sx,x                     ; (-24 .. -1) + 504
        clc
        adc #<504
        sta cl_sx,x
        lda #>504
:       lsr                             ; bit 8 -> C
        bcc :+
        lda bits+FIRST,x
        ora cl_msb
        sta cl_msb
:       dex
        jpl @cl
        rts

; ---------------------------------------------------------------------
; cloud_restore: the spr_line IRQ: the shared sprites show their tanks
; from here down (shadow position, colour, enable bit; no multicolor,
; expansion or priority)
cloud_restore:
        lda _full_text                  ; a text screen came up meanwhile
        beq :+
        rts
:       lda shared                      ; X bit 8 from the shadow
        eor #$FF
        and $D010
        sta cl_t
        lda spr_msb
        and shared
        ora cl_t
        sta $D010
        lda shared
        eor #$FF
        sta cl_t
        and $D01C
        sta $D01C
        lda cl_t
        and $D01D
        sta $D01D
        lda cl_t
        and $D01B
        sta $D01B
        lda cl_t                        ; enable: the tanks' own bits
        and $D015
        sta cl_u
        lda _spr_ena
        and shared
        ora cl_u
        sta $D015
        ldx #7
@s:     lda bits,x
        and shared
        beq @n
        txa
        clc
        adc #SPRBLOCK0
        sta SPRPTR,x
        lda _spr_col,x
        sta $D027,x
        txa
        asl
        tay
        lda spr_xl,x
        sta $D000,y
        lda spr_y,x
        sta $D001,y
@n:     dex
        cpx #FIRST
        bcs @s
        rts
