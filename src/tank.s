;
; tank.s - tanks as hardware sprites, placement, settling, driving
;          (assembly version of tank.c)
;
; Sprite i shows player i. The tank is drawn in the lower part of the
; 24 x 21 sprite (rows 10..20), centred horizontally; the turret line,
; the shield ring and the parachute are drawn into the sprite whenever one
; of them changes. Every routine does the same work in the same order as
; the C version (tools/bench.py checks the outcomes).
;
;   turret_pos          turret pivot / end / muzzle -> tur_x, tur_y
;   tank_position       move the sprite to the tank
;   tank_update_sprite  redraw the sprite shape
;   tanks_init_sprites, tanks_show
;   tanks_place         put the tanks on fresh terrain
;   settle_tanks        let the tanks fall or slide after terrain changes
;   fuel_move           drive one pixel with fuel
;
        .include "game.inc"
        .include "sfx.inc"
        .macpack longbranch

        .export _tur_x, _tur_y, _turret_pos, _tank_position, _tank_update_sprite
        .export _tanks_init_sprites, _tanks_show, _tanks_place
        .export _settle_tanks, _fuel_move

        .import popa, popax, pusha, pushax              ; cc65 runtime
        .importzp ptr1, ptr2, tmp1, tmp2

        .import _hw_wait_frame                          ; hw.s
        .import _sfx_play                               ; sid.s
        .import _icos, _isin, _bit_mask                 ; math.c
        .import _g, _tank_info, _tank_body, _player_colors, _circ_tab
        .import _rnd_n, mul8, udiv24                    ; fastmath.s
        .importzp ma, mb, d
        .import _spr_rows, _line_begin, _line_next      ; hot.s
        .importzp _sr_src, _sr_dst, _sr_h, _sr_ox, _pt_x, _pt_y
        .import _bm_top, _bm_put                        ; bitmap.s
        .importzp _bm_x, _bm_y, _bm_v
        .import solid_at, bx, by                        ; weapons.s
        .import _queue_death, _process_deaths, cap_power   ; shot.s
        .import _shield_absorb, _parachute_save, _stock, _item_row  ; items.s
        .import _spr_ena, _spr_col, spr_xl, spr_y, spr_msb  ; clouds.s

SPR_TANK_ROW = 10                       ; first sprite row of the tank body
SPRDATA     = $8800                     ; sprite i at SPRDATA + 64 i
SPRPTR      = $87F8
SPRBLOCK0   = 32
VIC_SPR_X   = $D000                     ; + 2 i
VIC_SPR_Y   = $D001
VIC_SPR_HIX = $D010
ITEM_PARACHUTE = 3
ITEM_HEAVY_SHIELD = 2
st_shield   = _stock + 128
st_str      = _stock + 136
st_para     = _stock + 152
st_items    = _stock + 312
st_fuel     = _stock + 112

; ===================================================================
        .segment "BSS"

_tur_x:     .res 2      ; turret_pos result
_tur_y:     .res 2
tp_len:     .res 1      ; turret_pos: length to the point
tp_sign:    .res 1      ;   mul_len: sign of the factor

pos_i:      .res 1      ; tank_position

us_i:       .res 1      ; tank_update_sprite: player, sprite x offset,
us_ox:      .res 1      ;   tank_info offset, sprite address
us_ti:      .res 1
spr:        .res 2

rg_cx:      .res 1      ; ring: centre, dotted, half axes, loop
rg_cy:      .res 1
rg_dot:     .res 1
rg_a:       .res 1
rg_b:       .res 1
rg_k:       .res 1
rg_kind:    .res 1
pl_dx:      .res 1      ; ring_plot: offsets
pl_dy:      .res 1

ch_x0:      .res 1      ; draw_chute: top-left, row, column, row bits
ch_y0:      .res 1
ch_r:       .res 1
ch_c:       .res 1
ch_bits:    .res 2

sh_ena:     .res 1      ; tanks_show: sprite enable bits
sh_i:       .res 1

tpl_slots:  .res MAX_PLAYERS    ; tanks_place: players not yet placed
tpl_n:      .res 1
tpl_i:      .res 1
tpl_x:      .res 2
tpl_c0:     .res 1
tpl_c1:     .res 1
tpl_y:      .res 1
tpl_c:      .res 1
tpl_p:      .res 1

so_i:       .res 1      ; settle_one_tank: player, animate, fuel,
so_anim:    .res 1      ;   base columns, direction, pixels moved,
so_fuel:    .res 1      ;   step counter, first / last solid column
so_bs:      .res 1
so_be:      .res 1
so_dir:     .res 1
so_fall:    .res 2
so_steps:   .res 2
so_st:      .res 1
so_en:      .res 1
so_k:       .res 1
so_ti:      .res 1

fd_i:       .res 1      ; fall_damage: player, pixels, shooter
fd_fall:    .res 2
fd_sh:      .res 2
fd_dmg:     .res 2

st_i:       .res 1      ; settle_tanks: loop, shooter
st_sh:      .res 2

fm_i:       .res 1      ; fuel_move: player, direction
fm_dir:     .res 1
fm_tx:      .res 2
fm_ty:      .res 2

; ===================================================================
        .segment "RODATA"

ti7:        .byte 0, 7, 14, 21, 28, 35          ; tank_info offset per tank
tb33_lo:    .lobytes _tank_body, _tank_body+33, _tank_body+66, _tank_body+99, _tank_body+132, _tank_body+165
tb33_hi:    .hibytes _tank_body, _tank_body+33, _tank_body+66, _tank_body+99, _tank_body+132, _tank_body+165
thick:      .byte 1, 3, 5                       ; shield ring sizes
dotted_lim: .word 1000, 2000, 3000              ; dotted below half strength
; parachute (scorchinc 14 x 10), bit 15 = left column
chute_lo:   .lobytes $0780, $1FE0, $3FF0, $7FF8, $FFFC, $4848, $2490, $14A0, $0B40, $0780
chute_hi:   .hibytes $0780, $1FE0, $3FF0, $7FF8, $FFFC, $4848, $2490, $14A0, $0B40, $0780

; ===================================================================
        .segment "CODE"

; ptr2 = &g.players[A], X = its tank_info offset; keeps A
player_ti:
        pha
        sta tmp1
        asl
        asl
        asl
        asl
        adc tmp1                        ; * 17 (C = 0)
        adc #<_g
        sta ptr2
        lda #>_g
        adc #0
        sta ptr2+1
        ldy #PL_TANK
        lda (ptr2),y
        tax
        lda ti7,x
        tax
        pla
        rts

; sprite x offset of the tank: (24 - w) / 2 (X = tank_info offset)
sprite_ox:
        lda #24
        sec
        sbc _tank_info+TI_W,x
        lsr
        rts

; -------------------------------------------------------------------
; void turret_pos(const Player *p, unsigned char q)
;
; Turret point q (0 pivot, 1 end, 2 muzzle) into tur_x / tur_y:
;     len = turret_len * q
;     tur_x = x + turret_x + (cos(angle) * len >> 8)
;     tur_y = y + turret_y - (sin(angle) * len >> 8)
; -------------------------------------------------------------------
_turret_pos:
        sta tmp2                        ; q
        jsr popax
        sta ptr2
        stx ptr2+1
tpos:   ldy #PL_TANK                    ; ptr2 = player, tmp2 = q
        lda (ptr2),y
        tax
        lda ti7,x
        tax
        lda _tank_info+TI_TURRET_LEN,x
        ldy tmp2                        ; * q (0..2)
        bne :+
        lda #0
:       cpy #2
        bne :+
        asl
:       sta tp_len
        ldy #PL_X                       ; tur_x = x + turret_x
        lda (ptr2),y
        clc
        adc _tank_info+TI_TURRET_X,x
        sta _tur_x
        iny
        lda (ptr2),y
        adc #0
        sta _tur_x+1
        iny                             ; tur_y = y + turret_y
        lda (ptr2),y
        clc
        adc _tank_info+TI_TURRET_Y,x
        sta _tur_y
        iny
        lda (ptr2),y
        adc #0
        sta _tur_y+1
        jsr angle_ax
        jsr _icos                       ; (C: changes ptr2)
        jsr mul_len
        clc
        adc _tur_x
        sta _tur_x
        txa
        adc _tur_x+1
        sta _tur_x+1
        lda tmp_p                       ; the player again
        sta ptr2
        lda tmp_p+1
        sta ptr2+1
        jsr angle_ax
        jsr _isin
        jsr mul_len
        sta tmp1
        stx tmp2
        lda _tur_y
        sec
        sbc tmp1
        sta _tur_y
        lda _tur_y+1
        sbc tmp2
        sta _tur_y+1
        rts

; A/X = the angle of player ptr2 (also kept in tmp_p)
angle_ax:
        lda ptr2
        sta tmp_p
        lda ptr2+1
        sta tmp_p+1
        ldy #PL_ANGLE+1
        lda (ptr2),y
        tax
        dey
        lda (ptr2),y
        rts

        .segment "BSS"
tmp_p:  .res 2
        .segment "CODE"

; A/X = v * tp_len >> 8 for v = A/X in -255..255 (arithmetic shift: a
; negative product rounds down, as the C int shift)
mul_len:
        stx tp_sign
        cpx #$80
        bcc :+
        eor #$FF                        ; |v|
        clc
        adc #1
:       ldx tp_len
        stx mb
        jsr mul8                        ; A = high byte, ma = low
        ldx #0
        bit tp_sign
        bpl @r
        ldy ma                          ; negative: -((p + 255) >> 8)
        beq :+
        clc
        adc #1
:       eor #$FF
        clc
        adc #1
        beq @r                          ; -0
        ldx #$FF
@r:     rts

; -------------------------------------------------------------------
; void tank_position(unsigned char i): move sprite i to the tank
; -------------------------------------------------------------------
_tank_position:
        sta pos_i
        jsr player_ti
        jsr sprite_ox                   ; sx = 24 + x - ox
        sta tmp1
        ldy #PL_X
        lda (ptr2),y
        clc
        adc #24
        tax
        iny
        lda (ptr2),y
        adc #0
        sta tmp2
        txa
        sec
        sbc tmp1
        tax
        lda tmp2
        sbc #0
        bpl :+
        lda #0                          ; < 0: 0
        tax
:       sta tmp2                        ; bit 8 of sx
        txa                             ; the shadow (clouds.s) ...
        ldx pos_i
        sta spr_xl,x
        lda bits,x
        lsr tmp2
        bcs :+
        eor #$FF                        ; clear the bit
        and spr_msb
        bcc @hix
:       ora spr_msb
@hix:   sta spr_msb
        ldy #PL_Y                       ; y: 50 + 16 + y - SPR_TANK_ROW
        lda (ptr2),y
        clc
        adc #50 + 16 - SPR_TANK_ROW
        sta spr_y,x
        cpx #5                          ; ... and sprites 0..4 directly;
        bcs @r                          ;   5..7 are shared with the clouds:
        txa                             ;   the raster IRQ under the clouds
        asl                             ;   sets them (cloud_restore)
        tay
        lda spr_xl,x
        sta VIC_SPR_X,y
        lda spr_y,x
        sta VIC_SPR_Y,y
        lda bits,x
        and spr_msb
        sta tmp2
        lda bits,x
        eor #$FF
        and VIC_SPR_HIX
        ora tmp2
        sta VIC_SPR_HIX
@r:     rts

bits:   .byte $01, $02, $04, $08, $10, $20, $40, $80

; set sprite pixel (X, Y) of the sprite at ptr1 when x <= 23, y <= 20
spr_set:
        cpx #24
        bcs @r
        cpy #21
        bcs @r
        tya                             ; byte y * 3 + x / 8
        sta tmp1
        asl
        adc tmp1
        sta tmp1
        txa
        lsr
        lsr
        lsr
        clc
        adc tmp1
        tay
        txa
        and #7
        tax
        lda _bit_mask,x
        ora (ptr1),y
        sta (ptr1),y
@r:     rts

; -------------------------------------------------------------------
; void tank_update_sprite(unsigned char i)
;
; Redraw sprite i: the tank body (shifted to the middle), the turret
; line from the pivot, the shield ring, the parachute; then move it.
; -------------------------------------------------------------------
_tank_update_sprite:
        sta us_i
        jsr player_ti
        stx us_ti
        jsr sprite_ox
        sta us_ox
        lda us_i                        ; spr = SPRDATA + 64 i
        lsr
        lsr
        tax                             ; (high byte part: i / 4)
        lda us_i
        ror
        ror
        ror
        and #$C0
        sta spr
        txa
        clc
        adc #>SPRDATA
        sta spr+1
        jsr spr_ptr1
        lda #0                          ; clear it
        ldy #62
:       sta (ptr1),y
        dey
        bpl :-
        lda spr                         ; body rows from row SPR_TANK_ROW
        clc
        adc #SPR_TANK_ROW * 3
        sta _sr_dst
        lda spr+1
        adc #0
        sta _sr_dst+1
        ldy #PL_TANK
        lda (ptr2),y
        tax
        lda tb33_lo,x
        sta _sr_src
        lda tb33_hi,x
        sta _sr_src+1
        ldx us_ti
        lda _tank_info+TI_H,x
        sta _sr_h
        lda us_ox
        sta _sr_ox
        jsr _spr_rows
        lda #1                          ; turret line: pivot to end
        sta tmp2
        lda us_i
        jsr player_ti
        jsr tpos
        lda us_i
        jsr player_ti
        lda us_ox                       ; from (ox + turret_x, 10 + turret_y)
        clc
        adc _tank_info+TI_TURRET_X,x
        ldx #0
        jsr pushax
        ldx us_ti
        lda _tank_info+TI_TURRET_Y,x
        clc
        adc #SPR_TANK_ROW
        ldx #0
        jsr pushax
        ldy #PL_X                       ; to (ox + tur_x - x, 10 + tur_y - y)
        lda _tur_x
        sec
        sbc (ptr2),y
        sta tmp1
        iny
        lda _tur_x+1
        sbc (ptr2),y
        tax
        lda tmp1
        clc
        adc us_ox
        bcc :+
        inx
:       jsr pushax
        lda us_i
        jsr player_ti
        ldy #PL_Y
        lda _tur_y
        sec
        sbc (ptr2),y
        sta tmp1
        iny
        lda _tur_y+1
        sbc (ptr2),y
        tax
        lda tmp1
        clc
        adc #SPR_TANK_ROW
        bcc :+
        inx
:       jsr _line_begin
@line:  jsr _line_next
        tax
        beq @shield
        lda _pt_x+1                     ; (off the sprite: not drawn)
        ora _pt_y+1
        bne @line
        jsr spr_ptr1
        ldx _pt_x
        ldy _pt_y
        jsr spr_set
        jmp @line
@shield:ldx us_i
        lda st_shield,x
        beq :+
        jsr draw_shield
:       lda us_i
        jsr player_ti
        ldy #PL_FALLING
        lda (ptr2),y
        cmp #2
        bne :+
        jsr draw_chute
:       lda us_i
        jmp _tank_position

spr_ptr1:
        lda spr
        sta ptr1
        lda spr+1
        sta ptr1+1
        rts

; shield: an ellipse around the tank (two for the heavy shield), dotted
; when less than half of its strength is left (scorchinc draw_shield,
; clipped to the 24 x 21 sprite)
draw_shield:
        sec
        sbc #1
        sta rg_kind                     ; 0 light, 1 medium, 2 heavy
        tay
        ldx us_ti
        lda _tank_info+TI_W,x           ; a = min((w + 5 + thick) / 2, 11)
        clc
        adc #5
        adc thick,y
        lsr
        cmp #12
        bcc :+
        lda #11
:       sta rg_a
        lda _tank_info+TI_H,x           ; b = (h + 5 + thick) / 2
        clc
        adc #5
        adc thick,y
        lsr
        sta rg_b
        lda _tank_info+TI_W,x           ; centre
        lsr
        clc
        adc us_ox
        sta rg_cx
        lda _tank_info+TI_H,x
        lsr
        clc
        adc #SPR_TANK_ROW
        sta rg_cy
        lda us_i                        ; dotted: strength * 2 < 1000 (kind + 1)
        asl
        tax
        lda st_str,x
        asl
        sta tmp1
        lda st_str+1,x
        rol
        sta tmp2
        lda rg_kind
        asl
        tay
        lda tmp1
        cmp dotted_lim,y
        lda tmp2
        sbc dotted_lim+1,y
        bvc :+
        eor #$80
:       asl                             ; C = N: dotted
        lda #0
        rol
        sta rg_dot
        jsr ring
        lda rg_kind
        cmp #ITEM_HEAVY_SHIELD
        bne @r
        dec rg_a
        dec rg_b
        jmp ring
@r:     rts

; ellipse with half axes rg_a, rg_b around (rg_cx, rg_cy), from the
; quarter circle table, walked along both axes so the steep parts have
; no gaps:
;     k = 0..a: (k, b * circ[k * 64 / a] >> 8)
;     k = 0..b: (a * circ[k * 64 / b] >> 8, k)
ring:   lda #0
        sta rg_k
@xa:    lda rg_a
        jsr ring_q                      ; A = b * circ[k * 64 / a] >> 8
        ldx rg_k
        jsr ring_plot
        lda rg_k
        inc rg_k
        cmp rg_a
        bcc @xa
        lda #0
        sta rg_k
@yb:    lda rg_b
        jsr ring_q
        ldx rg_k
        stx pl_dy
        sta pl_dx
        jsr plot4
        lda rg_k
        inc rg_k
        cmp rg_b
        bcc @yb
        rts

; ring_q: A = other axis * circ_tab[k * 64 / A] >> 8 (other axis: rg_b
; when A = rg_a, rg_a when A = rg_b)
ring_q: pha                             ; divisor
        lda rg_k                        ; d = k * 64
        lsr
        lsr
        sta d+1
        lda rg_k
        ror
        ror
        ror
        and #$C0
        sta d
        lda #0
        sta d+2
        pla
        pha
        jsr udiv24
        ldx d
        lda _circ_tab,x
        sta mb
        pla                             ; the other axis
        cmp rg_a
        bne :+
        lda rg_b
        jmp mul8
:       lda rg_a
        jmp mul8                        ; A = high byte

; ring_plot: X = dx, A = dy
ring_plot:
        stx pl_dx
        sta pl_dy
; plot4: the four mirror points of (pl_dx, pl_dy); dotted rings skip
; points with dx + dy odd
plot4:  lda rg_dot
        beq :+
        lda pl_dx
        clc
        adc pl_dy
        lsr
        bcs @r
:       jsr spr_ptr1
        lda rg_cx
        clc
        adc pl_dx
        tax
        lda rg_cy
        clc
        adc pl_dy
        tay
        jsr spr_set
        lda rg_cx
        sec
        sbc pl_dx
        tax
        lda rg_cy
        clc
        adc pl_dy
        tay
        jsr spr_set
        lda rg_cx
        clc
        adc pl_dx
        tax
        lda rg_cy
        sec
        sbc pl_dy
        tay
        jsr spr_set
        lda rg_cx
        sec
        sbc pl_dx
        tax
        lda rg_cy
        sec
        sbc pl_dy
        tay
        jmp spr_set
@r:     rts

; parachute above the turret pivot while falling: 14 x 10 pixels from
; x0 = ox + (w - 14) / 2, y0 = turret_y. (cc65 compiles that division as
; a shift, which rounds down: -1 / 2 = -1. This does the same.)
draw_chute:
        ldx us_ti
        lda _tank_info+TI_W,x
        sec
        sbc #14
        cmp #$80                        ; arithmetic shift right
        ror
        clc
        adc us_ox
        sta ch_x0
        lda _tank_info+TI_TURRET_Y,x
        sta ch_y0
        jsr spr_ptr1
        lda #0
        sta ch_r
@row:   ldx ch_r
        lda chute_lo,x
        sta ch_bits
        lda chute_hi,x
        sta ch_bits+1
        lda #0
        sta ch_c
@col:   asl ch_bits                     ; next bit, from bit 15
        rol ch_bits+1
        bcc :+
        lda ch_x0
        clc
        adc ch_c
        tax
        lda ch_y0
        clc
        adc ch_r
        tay
        jsr spr_set
:       inc ch_c
        lda ch_c
        cmp #14
        bcc @col
        inc ch_r
        lda ch_r
        cmp #10
        bcc @row
        rts

; -------------------------------------------------------------------
; void tanks_init_sprites(void)
; -------------------------------------------------------------------
_tanks_init_sprites:
        ldx #MAX_PLAYERS - 1
:       txa
        clc
        adc #SPRBLOCK0
        sta SPRPTR,x
        lda _player_colors,x
        sta VIC_SPR_COL,x
        sta _spr_col,x                  ; (shadow: clouds.s)
        dex
        bpl :-
        lda #0
        sta _spr_ena
        sta $D01C                       ; single colour sprites
        sta $D017                       ; no expansion
        sta $D01D
        sta $D01B                       ; sprites in front of the bitmap
        sta VIC_SPR_ENA
        rts

; -------------------------------------------------------------------
; void tanks_show(void): draw the live tanks, sprites on
; -------------------------------------------------------------------
_tanks_show:
        lda #0
        sta sh_ena
        sta sh_i
@p:     lda sh_i
        cmp _g+G_NPLAYERS
        bcs @r
        jsr player_ti
        ldy #PL_ALIVE
        lda (ptr2),y
        beq @next
        lda sh_i
        jsr _tank_update_sprite
        ldx sh_i
        lda bits,x
        ora sh_ena
        sta sh_ena
@next:  inc sh_i
        bne @p
@r:     lda sh_ena                      ; the shadow; sprites 0..4 now,
        sta _spr_ena                    ;   5..7 from the raster IRQ (they
        and #$1F                        ;   are clouds at the top)
        sta tmp1
        lda VIC_SPR_ENA
        and #$E0
        ora tmp1
        sta VIC_SPR_ENA
        rts

; -------------------------------------------------------------------
; void tanks_place(void)
;
; scorchinc place_tanks: shuffle the order and put each tank on the
; ground, at x = 320 * (i + 1) / (players + 1). After generation every
; column is sky above solid ground, so the tank rests on the lowest
; surface under it; higher ground under the tank is cut away (as the
; original's row scan does).
; -------------------------------------------------------------------
_tanks_place:
        ldx _g+G_NPLAYERS
        stx tpl_n
:       dex
        bmi :+
        txa
        sta tpl_slots,x
        jmp :-
:       lda #0
        sta tpl_i
@tank:  lda tpl_i
        cmp _g+G_NPLAYERS
        bcc :+
        rts
:       lda tpl_n                       ; a random player of those left
        jsr _rnd_n
        tax
        lda tpl_slots,x
        sta tpl_p
@rm:    inx                             ; remove it from the list
        cpx tpl_n
        bcs :+
        lda tpl_slots,x
        sta tpl_slots-1,x
        jmp @rm
:       dec tpl_n
        lda tpl_i                       ; x = 320 * (i + 1) / (players + 1)
        clc
        adc #1
        sta mb
        lda #<FIELD_W
        sta ma
        lda #>FIELD_W
        sta ma+1
        jsr mul16x8
        lda _g+G_NPLAYERS
        clc
        adc #1
        jsr udiv24
        lda d
        sta tpl_x
        lda d+1
        sta tpl_x+1
        lsr                             ; c0 = x / 2
        lda tpl_x
        ror
        sta tpl_c0
        lda tpl_p
        jsr player_ti                   ; ptr2 = the player, X = tank info
        lda tpl_x                       ; c1 = min((x + w - 1) / 2, 159)
        clc
        adc _tank_info+TI_W,x
        sta tmp1
        lda tpl_x+1
        adc #0
        sta tmp2
        lda tmp1
        bne :+
        dec tmp2
:       dec tmp1
        lsr tmp2
        lda tmp1
        ror
        ldy tmp2
        bne @c1max
        cmp #FIELD_COLS
        bcc :+
@c1max: lda #FIELD_COLS - 1
:       sta tpl_c1
        lda #0                          ; resting row: the lowest surface
        sta tpl_y
        lda tpl_c0
        sta tpl_c
@top:   lda tpl_c
        sta _bm_x
        jsr _bm_top
        cmp tpl_y
        bcc :+
        sta tpl_y
:       lda tpl_c
        inc tpl_c
        cmp tpl_c1
        bcc @top
        lda tpl_c0                      ; cut the ground above it
        sta tpl_c
@cut:   lda tpl_c
        sta _bm_x
        lda #PIX_SKY
        sta _bm_v
        jsr _bm_top
@cy:    cmp tpl_y
        bcs @cn
        sta _bm_y
        jsr _bm_put
        lda _bm_y
        clc
        adc #1
        bne @cy
@cn:    lda tpl_c
        inc tpl_c
        cmp tpl_c1
        bcc @cut
        lda tpl_p                       ; p->x = x, p->y = row - h
        jsr player_ti
        ldy #PL_X
        lda tpl_x
        sta (ptr2),y
        iny
        lda tpl_x+1
        sta (ptr2),y
        iny
        lda tpl_y
        sec
        sbc _tank_info+TI_H,x
        sta (ptr2),y
        iny
        lda #0
        sbc #0
        sta (ptr2),y
        inc tpl_i
        jmp @tank

; ma (16 bits) * mb (8 bits) -> d (24 bits)
mul16x8:
        lda ma+1
        pha
        lda ma
        jsr mul8                        ; low byte * mb: A = high, ma = low
        sta d+1
        lda ma
        sta d
        pla
        jsr mul8                        ; high byte * mb
        tax
        lda ma
        clc
        adc d+1
        sta d+1
        txa
        adc #0
        sta d+2
        rts

; -------------------------------------------------------------------
; settle_one_tank: so_i = player, so_anim, so_fuel -> so_fall
;
; scorchinc settle_one_tank: fall, or slide off edges (not when driving
; with fuel), at most 368 steps. With an armed parachute the tank falls
; under it (falling = 2 draws it).
; -------------------------------------------------------------------
settle_one:
        lda so_i
        jsr player_ti
        stx so_ti
        lda _tank_info+TI_LEFT_BASE,x   ; base columns: left_base ..
        sta so_bs
        lda _tank_info+TI_W,x           ; .. w - right_base (at least one)
        sec
        sbc _tank_info+TI_RIGHT_BASE,x
        cmp so_bs
        beq :+
        bcs :++
:       lda so_bs
        clc
        adc #1
:       sta so_be
        lda #0
        sta so_dir
        sta so_fall
        sta so_fall+1
        sta so_steps
        sta so_steps+1
        ldy #PL_FALLING
        sta (ptr2),y
@step:  lda so_steps+1              ; steps < FIELD_H * 2
        cmp #>(FIELD_ROWS * 2)
        bcc :+
        lda so_steps
        cmp #<(FIELD_ROWS * 2)
        jcs @done
:       lda #$FF                        ; solid base pixels below the tank
        sta so_st
        sta so_en
        lda so_bs
        sta so_k
@base:  lda so_k
        cmp so_be
        bcs @based
        lda so_i
        jsr player_ti
        ldy #PL_X                       ; (x + k, y + h)
        lda (ptr2),y
        clc
        adc so_k
        sta bx
        iny
        lda (ptr2),y
        adc #0
        sta bx+1
        iny
        lda (ptr2),y
        clc
        adc _tank_info+TI_H,x
        sta by
        iny
        lda (ptr2),y
        adc #0
        sta by+1
        jsr solid_at
        bcc :+
        lda so_st
        bpl :++
        lda so_k
        sta so_st
:       lda so_k
        bcc :++
:       lda so_k
        sta so_en
:       inc so_k
        jmp @base
@based: lda so_i
        jsr player_ti
        lda so_st
        bpl @ground
        ldy #PL_Y                       ; nothing below: fall, unless at the bottom
        lda (ptr2),y
        clc
        adc _tank_info+TI_H,x
        sta tmp1
        iny
        lda (ptr2),y
        adc #0
        bmi :+
        jne @done
        lda tmp1
        cmp #FIELD_ROWS - 1
        jcs @done
:       dey
        lda (ptr2),y
        clc
        adc #1
        sta (ptr2),y
        iny
        lda (ptr2),y
        adc #0
        sta (ptr2),y
        ldy #PL_FALLING                 ; parachute opens when armed
        lda (ptr2),y
        jne @moved
        lda so_anim
        jeq @moved
        ldx so_i
        lda st_para,x
        jeq @moved
        ldy _item_row,x
        lda st_items+ITEM_PARACHUTE,y
        jeq @moved
        lda #2
        ldy #PL_FALLING
        sta (ptr2),y
        lda so_i
        jsr _tank_update_sprite
        jmp @moved
@ground:lda so_fuel                     ; driving: no sliding
        jne @done
        lda so_st                       ; 2 st > w: slide left
        asl
        cmp _tank_info+TI_W,x
        beq @right
        bcc @right
        lda so_dir
        beq :+
        bpl @right
:       ldy #PL_X+1                     ; and x > 0
        lda (ptr2),y
        bmi @right
        dey
        ora (ptr2),y
        beq @right
        lda (ptr2),y
        sec
        sbc #1
        sta (ptr2),y
        iny
        lda (ptr2),y
        sbc #0
        sta (ptr2),y
        lda #$FF
        sta so_dir
        bne @moved
@right: lda so_en                       ; 2 en < w: slide right
        asl
        cmp _tank_info+TI_W,x
        bcs @done
        lda so_dir
        bmi @done
        ldy #PL_X                       ; and x + w < FIELD_W - 1
        lda (ptr2),y
        clc
        adc _tank_info+TI_W,x
        sta tmp1
        iny
        lda (ptr2),y
        adc #0
        sta tmp2
        lda tmp1
        cmp #<(FIELD_W - 1)
        lda tmp2
        sbc #>(FIELD_W - 1)
        bvc :+
        eor #$80
:       bpl @done
        dey
        lda (ptr2),y
        clc
        adc #1
        sta (ptr2),y
        iny
        lda (ptr2),y
        adc #0
        sta (ptr2),y
        lda #1
        sta so_dir
@moved: inc so_fall
        bne :+
        inc so_fall+1
:       lda so_i
        jsr player_ti
        ldy #PL_FALLING
        lda (ptr2),y
        bne :+
        lda #1
        sta (ptr2),y
:       lda so_anim
        beq @next
        lda so_i
        jsr _tank_position
        lda so_steps
        lsr
        bcs @next
        jsr _hw_wait_frame
@next:  inc so_steps
        bne :+
        inc so_steps+1
:       jmp @step
@done:  lda so_i
        jsr player_ti
        ldy #PL_FALLING
        lda (ptr2),y
        cmp #2
        bne :+
        lda #0                          ; fold the parachute
        sta (ptr2),y
        lda so_i
        jsr _tank_update_sprite
        lda so_i
        jsr player_ti
:       lda #0
        ldy #PL_FALLING
        sta (ptr2),y
        lda so_anim
        beq :+
        lda so_i
        jmp _tank_position
:       rts

; falling damage (none under a parachute after more than 5 pixels); the
; shield takes its share, nobody earns money.
; fd_i = player, so_fall = pixels, fd_sh = shooter
fall_damage:
        lda so_fall
        ora so_fall+1
        beq @r
        lda fd_i                        ; parachute_save(i, fall)
        jsr pusha
        lda so_fall
        ldx so_fall+1
        jsr _parachute_save
        tax
        bne @r
        lda fd_i                        ; limit -= shield_absorb(i, fall)
        jsr pusha
        lda so_fall
        ldx so_fall+1
        jsr _shield_absorb
        sta fd_dmg                      ; (player_ti changes tmp1)
        stx fd_dmg+1
        lda fd_i
        jsr player_ti
        ldy #PL_LIMIT
        lda (ptr2),y
        sec
        sbc fd_dmg
        sta (ptr2),y
        sta tmp1
        iny
        lda (ptr2),y
        sbc fd_dmg+1
        sta (ptr2),y
        sta tmp2
        jsr cap_power                   ; power = min(power, limit), >= 0
        lda tmp1                        ; limit < MIN_POWER: dies
        cmp #<MIN_POWER
        lda tmp2
        sbc #>MIN_POWER
        bvc :+
        eor #$80
:       bpl @r
        lda fd_i
        jsr pusha
        lda fd_sh
        ldx fd_sh+1
        jmp _queue_death
@r:     rts

; -------------------------------------------------------------------
; void settle_tanks(Player *shooter): every live tank falls or slides
; -------------------------------------------------------------------
_settle_tanks:
        sta st_sh
        stx st_sh+1
        lda #0
        sta st_i
@p:     lda st_i
        cmp _g+G_NPLAYERS
        bcs @r
        jsr player_ti
        ldy #PL_ALIVE
        lda (ptr2),y
        beq @next
        lda st_i
        sta so_i
        sta fd_i
        lda #1
        sta so_anim
        lda #0
        sta so_fuel
        jsr settle_one
        lda so_fall+1                   ; landing sound after more than 3 px
        bne :+
        lda so_fall
        cmp #4
        bcc :++
:       lda #SFX_LAND
        jsr _sfx_play
:       lda st_sh
        sta fd_sh
        lda st_sh+1
        sta fd_sh+1
        jsr fall_damage
@next:  inc st_i
        bne @p
@r:     rts

; -------------------------------------------------------------------
; unsigned char fuel_move(unsigned char i, signed char dir)
;
; Drive one logical pixel (climbing one-pixel steps), then fall;
; scorchinc game_use_item IT_FUEL. Returns 1 if the tank moved.
; -------------------------------------------------------------------
_fuel_move:
        sta fm_dir
        jsr popa
        sta fm_i
        jsr player_ti
        ldy #PL_Y                       ; ty = y + h - 1
        lda (ptr2),y
        clc
        adc _tank_info+TI_H,x
        sta fm_ty
        iny
        lda (ptr2),y
        adc #0
        sta fm_ty+1
        lda fm_ty
        bne :+
        dec fm_ty+1
:       dec fm_ty
        ldy #PL_X                       ; tx = dir > 0 ? x + w : x - 1
        lda fm_dir
        bmi @left
        lda (ptr2),y
        clc
        adc _tank_info+TI_W,x
        sta fm_tx
        iny
        lda (ptr2),y
        adc #0
        sta fm_tx+1
        jmp :+
@left:  lda (ptr2),y
        sec
        sbc #1
        sta fm_tx
        iny
        lda (ptr2),y
        sbc #0
        sta fm_tx+1
:       lda fm_i                        ; fuel left?
        asl
        tax
        lda st_fuel,x
        ora st_fuel+1,x
        beq @no
        lda fm_dir                      ; room ahead: (tx + dir, ty - 1) free?
        jsr sx_a
        clc
        adc fm_tx
        sta bx
        txa
        adc fm_tx+1
        sta bx+1
        lda fm_ty
        sec
        sbc #1
        sta by
        lda fm_ty+1
        sbc #0
        sta by+1
        jsr solid_at
        bcc :+
@no:    lda #0
        tax
        rts
:       lda fm_i                        ; --fuel
        asl
        tax
        lda st_fuel,x
        bne :+
        dec st_fuel+1,x
:       dec st_fuel,x
        lda #SFX_FUEL
        jsr _sfx_play
        lda fm_i
        jsr player_ti
        lda fm_dir                      ; base_x = dir > 0 ? tx - right_base
        bmi :+                          ;                 : tx + left_base
        lda fm_tx
        sec
        sbc _tank_info+TI_RIGHT_BASE,x
        sta bx
        lda fm_tx+1
        sbc #0
        jmp :++
:       lda fm_tx
        clc
        adc _tank_info+TI_LEFT_BASE,x
        sta bx
        lda fm_tx+1
        adc #0
:       sta bx+1
        mov16 by, fm_ty
        jsr solid_at                    ; ground under the front: climb
        bcc :+
        ldy #PL_Y
        lda (ptr2),y
        sec
        sbc #1
        sta (ptr2),y
        iny
        lda (ptr2),y
        sbc #0
        sta (ptr2),y
:       lda fm_dir                      ; x += dir, kept on the field
        jsr sx_a
        ldy #PL_X
        clc
        adc (ptr2),y
        sta (ptr2),y
        sta tmp1
        iny
        txa
        adc (ptr2),y
        sta (ptr2),y
        bpl :+
        lda #0                          ; < 0: 0
        sta (ptr2),y
        dey
        sta (ptr2),y
        beq @placed
:       sta tmp2                        ; > FIELD_W - w - 1: that
        ldx so_ti
        lda fm_i
        jsr player_ti
        lda #<(FIELD_W - 1)
        sec
        sbc _tank_info+TI_W,x
        sta ma
        lda #>(FIELD_W - 1)
        sbc #0
        sta ma+1
        lda ma
        cmp tmp1
        lda ma+1
        sbc tmp2
        bvc :+
        eor #$80
:       bpl @placed
        ldy #PL_X
        lda ma
        sta (ptr2),y
        iny
        lda ma+1
        sta (ptr2),y
@placed:lda fm_i
        jsr _tank_position
        lda fm_i                        ; fall (no sliding), damage, deaths
        sta so_i
        sta fd_i
        lda #1
        sta so_anim
        sta so_fuel
        jsr settle_one
        lda #0
        sta fd_sh
        sta fd_sh+1
        jsr fall_damage
        jsr _process_deaths
        lda #1
        ldx #0
        rts

; A, X = the signed byte A sign-extended
sx_a:   ldx #0
        cmp #$80
        bcc :+
        dex
:       rts
