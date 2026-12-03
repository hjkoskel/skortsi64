;
; shot.s - firing, walls, explosions, damage, deaths, sound effects
;          (assembly version of shot.c)
;
; Physics (C64PORTPLAN.md 5.2): positions in 1/256 logical pixels, one
; "tick" per frame = 0.2 time units of Skortsi (two of its 0.1 steps):
;     per tick: x += vx + wind;  y += dy;  dy += G
; The tick itself (proj_move, proj_step) is in hot.s; this file has the
; parts around it. Every routine does the same work in the same order as
; the C version, random numbers included (tools/bench.py checks).
;
;   fire_shot        one shot of the active player, through to its effect
;   proj_wall        wall bounce / wrap / stop, called by proj_step
;   explode_many     fireballs grow together, then craters, damage, settle
;   damage_players   blast damage to every tank (round_damage per tank)
;   apply_damage     shield, health, money, death
;   queue_death, process_deaths   tank deaths (a death explodes too)
;   update_tanks_top, tank_center
;
        .include "game.inc"
        .include "sfx.inc"
        .macpack longbranch

        .export _weapons, _shot_wind, _shot_wall, _hit_x, _hit_y
        .export _explode_fast, _tanks_top, _span_b
        .export _update_tanks_top, _queue_death, _apply_damage, _tank_center
        .export _damage_players, _explode_many, _process_deaths
        .export _proj_wall, _fire_shot
        .export cap_power                       ; for tank.s

        .import popa, popax, pusha, pushax, incsp4      ; cc65 runtime
        .importzp sp, sreg, ptr1, ptr2, tmp1, tmp2, tmp3, tmp4

        .import _hw_wait_frame                          ; hw.s
        .import _sfx_play                               ; sid.s
        .import _settle_tanks, _turret_pos, _tur_y      ; tank.c
        .import _tur_x
        .import _set_message, _g                        ; text.c
        .import _isqrt32, _launch, _ln_vx, _ln_dy, _rnd_n   ; fastmath.s
        .import umul16, udiv24, mul8
        .import _tank_info
        .importzp ma, mb, p, d
        .import _proj_step, _dot_show, _dot_erase       ; hot.s
        .import _dot_px, _dot_py, _dot_pc, _line_begin, _line_next
        .import _disc_fill, _color_box, _pm_x, _pm_y
        .importzp _pt_x, _pt_y
        .import _bm_get, _bm_put                        ; bitmap.s
        .importzp _bm_x, _bm_y, _bm_v
        .import pinit, pi_x, pi_y, pi_vx, pi_dy    ; weapons.s
        .import center, cx, cy, _drop_range
        .import _sand_bomb, _roller, _digger, _funky, _napalm
        .import _fire_mirv, _fire_laser, _fire_plasma
        .import _shield_absorb, _record_kill, _use_ammo, _tracer_shot   ; items.s
        .import gain, gv, pl_index
        .import _spr_ena                                ; clouds.s
        .import drone_tick, drones_show, drones_blast, intercept_fx   ; drone.s
        .import dt_x, dt_y, dt_sh, bl_x, bl_y

WIND_TICK   = 20                        ; 0.4 * 0.2 * 256 per wind unit
MAX_TICKS   = 900
MAX_PARTS   = 12                        ; most impacts at once (weapons.s)


; ===================================================================
        .segment "BSS"

_shot_wind:     .res 2  ; wind per tick, 1/256 px (fastmath.s, hot.s)
_shot_wall:     .res 1  ; wall type of this shot
_hit_x:         .res 2  ; impact point, set by proj_step / proj_wall
_hit_y:         .res 2
_explode_fast:  .res 1  ; short explosions for cluster weapons
_tanks_top:     .res 2  ; highest turret row of any tank (hot.s)
_span_b:        .res 64 ; circle half widths for disc_fill (hot.s)

pr:         .res P_SIZE ; fire_shot: the projectile
fs_p:       .res 2      ; fire_shot: the player, the weapon
fs_w:       .res 2
fs_kind:    .res 1
fs_st:      .res 1      ;   last proj_step result
fs_trace:   .res 1      ;   tracer trail this shot

nx:         .res 2      ; proj_wall: new position
ny:         .res 2
pw_wall:    .res 1      ;   wall type
pw_pr:      .res 2      ;   the Proj
s_neg:      .res 1      ; scale256: sign

deaths:     .res 1      ; death queue: players and their shooters
dq:         .res MAX_PLAYERS
ds:         .res MAX_PLAYERS
dhead:      .res 1

ad_i:       .res 1      ; apply_damage: player, damage, shooter
ad_dmg:     .res 2
ad_sh:      .res 2
qd_i:       .res 1      ; queue_death: player

dp_x:       .res 2      ; damage_players: blast centre, radius, shooter,
dp_y:       .res 2      ;   immune player, scale, loop
dp_r:       .res 1
dp_sh:      .res 2
dp_imm:     .res 2
dp_scale:   .res 1
dp_i:       .res 1

rd_lx:      .res 2      ; round_damage: tank box left, right, top, bottom
rd_rx:      .res 2
rd_uy:      .res 2
rd_ly:      .res 2
rd_splash:  .res 1      ; 1.02 * r
rd_dx:      .res 2
rd_dy:      .res 2

ex_n:       .res 1      ; explode_many: impacts, radius, step, frame
ex_r:       .res 1
ex_rad:     .res 1
ex_step:    .res 1
ex_frame:   .res 1
ex_k:       .res 1
ex_sh:      .res 2
ex_x:       .res MAX_PARTS * 2      ; a copy of the impact points
ex_y:       .res MAX_PARTS * 2
ex_minx:    .res 2
ex_maxx:    .res 2
ex_maxy:    .res 2

cs_rr:      .res 2      ; circle_spans: r^2, h^2, d^2, d, h
cs_hh:      .res 2
cs_dd:      .res 2
cs_d:       .res 1
cs_h:       .res 1

; ===================================================================
        .segment "RODATA"

; the weapons: name, kind, blast radius, parameter (weapons.h)
.macro  WEAPON  name, kind, radius, param
        .addr name
        .byte kind, radius, param
.endmacro
_weapons:
        WEAPON  w_missile,   0,           5,  0
        WEAPON  w_babynuke,  0,          30,  0
        WEAPON  w_nuke,      0,          50,  0
        WEAPON  w_sand,      WK_SAND,    30,  0
        WEAPON  w_babyroll,  WK_ROLLER,   8,  0
        WEAPON  w_roller,    WK_ROLLER,  15,  0
        WEAPON  w_heavyroll, WK_ROLLER,  28,  0
        WEAPON  w_babydig,   WK_DIGGER,  12,  4     ; param: walker steps / 20
        WEAPON  w_digger,    WK_DIGGER,  19, 12
        WEAPON  w_heavydig,  WK_DIGGER,  27, 19
        WEAPON  w_funky,     WK_FUNKY,   19,  6     ; param: particles
        WEAPON  w_funkynuke, WK_FUNKY,   31, 10
        WEAPON  w_napalm,    WK_NAPALM,  31, 28     ; param: napalm cells
        WEAPON  w_hotnapalm, WK_NAPALM,  63, 84
        WEAPON  w_mirv,      WK_MIRV,    13,  5     ; param: warheads
        WEAPON  w_deathhead, WK_MIRV,    28,  9
        WEAPON  w_laser,     WK_LASER,   12,  0
        WEAPON  w_plasma,    WK_PLASMA,  36,  0
w_missile:  .asciiz "missile"
w_babynuke: .asciiz "baby nuke"
w_nuke:     .asciiz "nuke"
w_sand:     .asciiz "sand bomb"
w_babyroll: .asciiz "baby roller"
w_roller:   .asciiz "roller"
w_heavyroll:.asciiz "heavy roller"
w_babydig:  .asciiz "baby digger"
w_digger:   .asciiz "digger"
w_heavydig: .asciiz "heavy digger"
w_funky:    .asciiz "funky bomb"
w_funkynuke:.asciiz "funky nuke"
w_napalm:   .asciiz "napalm"
w_hotnapalm:.asciiz "hot napalm"
w_mirv:     .asciiz "mirv"
w_deathhead:.asciiz "death head"
w_laser:    .asciiz "laser"
w_plasma:   .asciiz "plasma blast"

msg_turn:   .asciiz "turn complete."
msg_left:   .asciiz "missile left the field."
msg_icpt:   .asciiz "missile intercepted."

boom_colors:.byte COL_YELLOW, COL_WHITE, COL_YELLOW, COL_LRED, COL_ORANGE, COL_RED
fade_colors:.byte COL_LRED, COL_RED, COL_BROWN
death_radius:.byte 10, 30, 50
bit_tab:    .byte $01, $02, $04, $08, $10, $20, $40, $80

; ===================================================================
        .segment "CODE"

; sound effects: sid.s
sfx_bounce:
        lda #SFX_BOUNCE
        jmp _sfx_play
sfx_die:
        lda #SFX_TANK_DIE
        jmp _sfx_play

; -------------------------------------------------------------------
; void update_tanks_top(void): the highest turret row of any live tank
; (y - 12), FIELD_ROWS without tanks; hot.s skips tank tests above it
; -------------------------------------------------------------------
_update_tanks_top:
        lda #FIELD_ROWS
        sta _tanks_top
        lda #0
        sta _tanks_top+1
        tax                             ; X = player offset
        ldy _g+G_NPLAYERS
        beq @r
@p:     lda _g+PL_ALIVE,x
        beq @next
        lda _g+PL_Y,x                   ; tmp2:tmp1 = y - 12
        sec
        sbc #12
        sta tmp1
        lda _g+PL_Y+1,x
        sbc #0
        sta tmp2
        lda tmp1                        ; < tanks_top (signed)?
        cmp _tanks_top
        lda tmp2
        sbc _tanks_top+1
        bvc :+
        eor #$80
:       bpl @next
        lda tmp1
        sta _tanks_top
        lda tmp2
        sta _tanks_top+1
@next:  txa
        clc
        adc #PL_SIZE
        tax
        dey
        bne @p
@r:     rts

; -------------------------------------------------------------------
; void tank_center(const Player *p, int *x, int *y)
; -------------------------------------------------------------------
_tank_center:
        sta tmp3                        ; y pointer
        stx tmp4
        jsr popax                       ; x pointer
        sta ptr1
        stx ptr1+1
        jsr popax                       ; p
        sta ptr2
        stx ptr2+1
        jsr center
        ldy #0
        lda cx
        sta (ptr1),y
        lda cy
        sta (tmp3),y
        iny
        lda cx+1
        sta (ptr1),y
        lda cy+1
        sta (tmp3),y
        rts

; ptr2 = &g.players[A]; keeps A
pl_ptr2:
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
        pla
        rts

; -------------------------------------------------------------------
; void queue_death(unsigned char i, Player *shooter)
;
; Tank deaths can kill other tanks: they are queued and exploded by
; process_deaths, not recursively. The shooter gets the bounty now.
; -------------------------------------------------------------------
_queue_death:
        sta ad_sh
        stx ad_sh+1
        jsr popa
qdeath: sta qd_i                        ; i (ad_sh = shooter)
        jsr pl_ptr2
        ldy #PL_ALIVE
        lda (ptr2),y
        beq @r
        lda #0
        sta (ptr2),y
        lda ad_sh                       ; record_kill(shooter, p)
        ldx ad_sh+1
        jsr pushax
        lda ptr2
        ldx ptr2+1
        jsr _record_kill
        ldx deaths
        lda qd_i
        sta dq,x
        lda #$FF                        ; no shooter: $FF
        ldy ad_sh+1
        beq :+
        lda ad_sh
        jsr pl_index
:       ldx deaths
        sta ds,x
        inc deaths
@r:     rts

; -------------------------------------------------------------------
; void apply_damage(unsigned char i, int dmg, Player *shooter)
;
; Damage after the shield's share; the shooter earns $10 per point dealt
; to others. Below MIN_POWER health the tank dies.
; -------------------------------------------------------------------
_apply_damage:
        sta ad_sh
        stx ad_sh+1
        jsr popax
        sta ad_dmg
        stx ad_dmg+1
        jsr popa
        sta ad_i
        ldx ad_dmg+1                    ; dmg <= 0: nothing
        jmi @r
        bne :+
        lda ad_dmg
        jeq @r
:       lda ad_i
        jsr pl_ptr2
        ldy #PL_ALIVE
        lda (ptr2),y
        jeq @r
        lda ad_i                        ; dmg = shield_absorb(i, dmg)
        jsr pusha
        lda ad_dmg
        ldx ad_dmg+1
        jsr _shield_absorb
        sta ad_dmg
        stx ad_dmg+1
        lda ad_i
        jsr pl_ptr2
        ldy #PL_LIMIT                   ; power_limit -= dmg
        lda (ptr2),y
        sec
        sbc ad_dmg
        sta (ptr2),y
        sta tmp1
        iny
        lda (ptr2),y
        sbc ad_dmg+1
        sta (ptr2),y
        sta tmp2
        jsr cap_power
        lda ad_sh+1                     ; money for hitting someone else
        beq @death
        cmp ptr2+1
        bne @pay
        lda ad_sh
        cmp ptr2
        beq @death
@pay:   lda ad_dmg                      ; gv = 10 * dmg (sign-extended)
        sta gv
        lda ad_dmg+1
        sta gv+1
        and #$80
        beq :+
        lda #$FF
:       sta gv+2
        sta gv+3
        jsr gv_x2                       ; 2 dmg
        ldx #3
:       lda gv,x
        pha
        dex
        bpl :-
        jsr gv_x2                       ; 8 dmg
        jsr gv_x2
        ldx #0
        ldy #4
        clc
:       pla                             ; + 2 dmg
        adc gv,x
        sta gv,x
        inx
        dey
        bne :-
        lda ad_sh
        jsr pl_index
        jsr gain
@death: lda ad_i                        ; dead below MIN_POWER?
        jsr pl_ptr2
        ldy #PL_LIMIT
        lda (ptr2),y
        cmp #<MIN_POWER
        iny
        lda (ptr2),y
        sbc #>MIN_POWER
        bvc :+
        eor #$80
:       bpl @r
        lda ad_i
        jmp qdeath
@r:     rts

gv_x2:  asl gv
        rol gv+1
        rol gv+2
        rol gv+3
        rts

; power = min(power, limit), and not below 0 (ptr2 = player,
; tmp2:tmp1 = limit)
cap_power:
        ldy #PL_POWER
        lda tmp1                        ; limit < power ?
        cmp (ptr2),y
        iny
        lda tmp2
        sbc (ptr2),y
        bvc :+
        eor #$80
:       bpl @r
        lda tmp2                        ; power = limit < 0 ? 0 : limit
        bpl :+
        lda #0
        sta tmp1
:       sta (ptr2),y
        dey
        lda tmp1
        sta (ptr2),y
@r:     rts

; -------------------------------------------------------------------
; void damage_players(int x, int y, unsigned char radius, Player *shooter,
;                     const Player *immune, unsigned char scale10)
;
; Blast damage to every live tank except immune, times scale10 / 10.
; -------------------------------------------------------------------
_damage_players:
        sta dp_scale
        jsr popax
        sta dp_imm
        stx dp_imm+1
        jsr popax
        sta dp_sh
        stx dp_sh+1
        jsr popa
        sta dp_r
        jsr popax
        sta dp_y
        stx dp_y+1
        jsr popax
        sta dp_x
        stx dp_x+1
dmg_all:
        lda #0
        sta dp_i
@p:     lda dp_i
        cmp _g+G_NPLAYERS
        bcs @r
        jsr pl_ptr2
        ldy #PL_ALIVE
        lda (ptr2),y
        beq @next
        lda ptr2
        cmp dp_imm
        bne :+
        lda ptr2+1
        cmp dp_imm+1
        beq @next
:       lda dp_i
        jsr pusha                       ; apply_damage(i, ...
        jsr round_damage                ; A/X = damage (>= 0)
        ldy dp_scale
        cpy #10
        beq @apply
        sta ma                          ; * scale10 / 10
        stx ma+1
        sty mb
        lda #0
        sta mb+1
        jsr umul16                      ; p = damage * scale (< 65536)
        lda p
        sta d
        lda p+1
        sta d+1
        lda #0
        sta d+2
        lda #10
        jsr udiv24
        lda d
        ldx d+1
@apply: jsr pushax
        lda dp_sh
        ldx dp_sh+1
        jsr _apply_damage
@next:  inc dp_i
        jmp @p
@r:     rts

; round_damage: damage to the tank at ptr2 from a blast of radius dp_r at
; (dp_x, dp_y) -> A/X (scorchinc round_damage): its health on a direct
; hit, else by the distance to the nearest corner of the tank's box (the
; corner on the blast's side: a single square root)
round_damage:
        lda dp_r                        ; splash = r + r / 50 (1.02 r)
        ldx #0
        sec
:       sbc #50
        bcc :+
        inx
        bcs :-
:       txa
        clc
        adc dp_r
        sta rd_splash
        ldy #PL_TANK
        lda (ptr2),y
        tax
        lda ti7,x
        tax                             ; X = tank_info offset
        ldy #PL_X                       ; lx = x, rx = x + w
        lda (ptr2),y
        sta rd_lx
        clc
        adc _tank_info+TI_W,x
        sta rd_rx
        iny
        lda (ptr2),y
        sta rd_lx+1
        adc #0
        sta rd_rx+1
        iny                             ; ly = y + h
        lda (ptr2),y
        clc
        adc _tank_info+TI_H,x
        sta rd_ly
        iny
        lda (ptr2),y
        adc #0
        sta rd_ly+1
        lda ptr2                        ; uy = turret end y
        ldx ptr2+1
        jsr pushax
        lda #1
        jsr _turret_pos
        mov16 rd_uy, _tur_y
        lda dp_i                        ; (turret_pos changed ptr2)
        jsr pl_ptr2
        slt16 dp_x, rd_lx               ; inside the box: full damage
        bmi @out
        slt16 rd_rx, dp_x
        bmi @out
        slt16 dp_y, rd_uy
        bmi @out
        slt16 rd_ly, dp_y
        bmi @out
        ldy #PL_LIMIT+1
        lda (ptr2),y
        tax
        dey
        lda (ptr2),y
        rts
@out:   ldx #0                          ; dx = nearer x edge - x
        jsr edge_dist
        ldx #4                          ; dy = nearer y edge - y
        jsr edge_dist
        lda rd_dx+1                     ; far (>= splash): nothing
        ora rd_dy+1
        bne @zero
        lda rd_dx
        cmp rd_splash
        bcs @zero
        lda rd_dy
        cmp rd_splash
        bcs @zero
        sta mb                          ; d = isqrt(dx^2 + dy^2)
        jsr mul8
        sta tmp2
        lda ma
        sta tmp1
        lda rd_dx
        sta mb
        jsr mul8
        tax
        lda ma
        clc
        adc tmp1
        pha
        txa
        adc tmp2
        tax
        lda #0
        sta sreg
        sta sreg+1
        pla
        jsr _isqrt32
        cmp rd_splash                   ; (d < 2^8)
        bcs @zero
        sta mb                          ; 1000 - 1000 * d / splash
        lda #0
        sta mb+1
        lda #<1000
        sta ma
        lda #>1000
        sta ma+1
        jsr umul16
        lda p
        sta d
        lda p+1
        sta d+1
        lda #0
        sta d+2
        lda rd_splash
        jsr udiv24
        lda #<1000
        sec
        sbc d
        pha
        lda #>1000
        sbc d+1
        tax
        pla
        rts
@zero:  lda #0
        tax
        rts

; |nearer edge - blast| for X = 0 (x: rd_lx / rd_rx vs dp_x) or X = 4
; (y: rd_uy / rd_ly vs dp_y) -> rd_dx / rd_dy (X / 2). The nearer edge is
; the low one when the blast is left of / above the middle,
;     (low + high) / 2   (as cc65 compiles it: a shift, rounding down)
edge_dist:
        lda rd_lx,x                     ; tmp2:tmp1 = low + high
        clc
        adc rd_rx,x
        sta tmp1
        lda rd_lx+1,x
        adc rd_rx+1,x
        sta tmp2
        cmp #$80
        ror tmp2
        ror tmp1
        txa                             ; Y = blast offset (dp_x / dp_y)
        lsr
        tay
        lda dp_x,y                      ; blast < middle (signed)?
        cmp tmp1
        lda dp_x+1,y
        sbc tmp2
        bvc :+
        eor #$80
:       bmi :+
        inx                             ; no: the high edge
        inx
:       lda rd_lx,x                     ; edge - blast
        sec
        sbc dp_x,y
        sta tmp1
        lda rd_lx+1,x
        sbc dp_x+1,y
        bpl :+
        sta tmp2                        ; absolute value
        lda #0
        sec
        sbc tmp1
        sta tmp1
        lda #0
        sbc tmp2
:       sta rd_dx+1,y
        lda tmp1
        sta rd_dx,y
        rts

ti7:    .byte 0, 7, 14, 21, 28, 35      ; tank_info offset per tank

; -------------------------------------------------------------------
; circle_spans: span_b[d] = half width of a circle of radius A at row
; offset d = 0..r; additions only (h^2 and d^2 kept incrementally)
; -------------------------------------------------------------------
circle_spans:
        sta cs_h
        sta mb
        jsr mul8                        ; rr = r * r
        sta cs_rr+1
        sta cs_hh+1
        lda ma
        sta cs_rr
        sta cs_hh
        lda #0
        sta cs_dd
        sta cs_dd+1
        sta cs_d
@d:     lda cs_h                        ; while (h && hh + dd > rr)
        beq @set
        lda cs_hh
        clc
        adc cs_dd
        tax
        lda cs_hh+1
        adc cs_dd+1
        cmp cs_rr+1
        bne :+
        cpx cs_rr
:       bcc @set
        beq @set
        lda cs_h                        ; hh -= 2h - 1; --h
        asl
        sta tmp1
        lda #0
        rol
        sta tmp2
        lda cs_hh
        sec
        sbc tmp1
        sta cs_hh
        lda cs_hh+1
        sbc tmp2
        sta cs_hh+1
        inc cs_hh
        bne :+
        inc cs_hh+1
:       dec cs_h
        jmp @d
@set:   ldx cs_d
        lda cs_h
        sta _span_b,x
        cpx mb                          ; d == r: done
        beq @r
        txa                             ; dd += 2d + 1
        asl
        sec
        adc cs_dd
        sta cs_dd
        bcc :+
        inc cs_dd+1
:       inc cs_d
        jmp @d
@r:     rts

; -------------------------------------------------------------------
; void explode_many(const int *xs, const int *ys, unsigned char n,
;                   unsigned char radius, Player *shooter)
;
; Several impacts at once (MIRV, funky): the fireballs (PIX_FX discs with
; colour RAM cycling) grow together, fade, become craters; then damage,
; one terrain collapse and one settle for all (scorchinc explode_many).
; -------------------------------------------------------------------
_explode_many:
        sta ex_sh
        stx ex_sh+1
        jsr popa
        sta ex_rad
        jsr popa
        sta ex_n
        jsr popax                       ; ys
        sta ptr2
        stx ptr2+1
        jsr popax                       ; xs
        sta ptr1
        stx ptr1+1
        lda ex_n
        bne :+
        rts
:       asl                             ; copy the points
        tay
        dey
:       lda (ptr1),y
        sta ex_x,y
        lda (ptr2),y
        sta ex_y,y
        dey
        bpl :-
explode_v:
        lda ex_rad                      ; at most 60
        cmp #61
        bcc :+
        lda #60
        sta ex_rad
:       cmp #30                         ; big explosion from radius 30
        lda #SFX_EXPLODE
        bcc :+
        lda #SFX_BIG_EXPLODE
:       jsr _sfx_play
        lda ex_rad                      ; step: fast r/4 + 1, else r/8 (>= 1)
        ldx _explode_fast
        beq :+
        lsr
        lsr
        clc
        adc #1
        bne @st
:       lsr
        lsr
        lsr
        bne @st
        lda #1
@st:    sta ex_step
        sta ex_r
        lda #0
        sta ex_frame
@grow:  lda ex_r
        cmp ex_rad
        bcc :+
        lda ex_rad
        sta ex_r
:       jsr circle_spans
        lda #0
        sta ex_k
@gk:    lda ex_r
        jsr push_xyr
        lda #PIX_FX
        jsr _disc_fill
        lda ex_r
        jsr push_xyr
        ldx ex_frame
        lda boom_colors,x
        jsr _color_box
        inc ex_k
        lda ex_k
        cmp ex_n
        bcc @gk
        inc ex_frame                    ; colour cycle
        lda ex_frame
        cmp #6
        bcc :+
        lda #0
        sta ex_frame
:       jsr _hw_wait_frame
        lda ex_r
        cmp ex_rad
        bcs @fade
        adc ex_step
        sta ex_r
        jmp @grow
@fade:  lda #0                          ; fade (fast: last step only)
        ldx _explode_fast
        beq :+
        lda #2
:       sta ex_frame
@fi:    lda #0
        sta ex_k
@fk:    lda ex_rad
        jsr push_xyr
        ldx ex_frame
        lda fade_colors,x
        jsr _color_box
        inc ex_k
        lda ex_k
        cmp ex_n
        bcc @fk
        jsr _hw_wait_frame
        jsr _hw_wait_frame
        inc ex_frame
        lda ex_frame
        cmp #3
        bcc @fi
        mov16 ex_minx, ex_x             ; craters and damage
        mov16 ex_maxx, ex_x
        mov16 ex_maxy, ex_y
        lda #0
        sta ex_k
@ck:    lda ex_k                        ; drones in the blast are destroyed
        asl
        tax
        lda ex_x,x
        sta bl_x
        lda ex_x+1,x
        sta bl_x+1
        lda ex_y,x
        sta bl_y
        lda ex_y+1,x
        sta bl_y+1
        lda ex_rad
        ldx #$FF
        jsr drones_blast
        lda ex_rad
        jsr push_xyr
        lda #PIX_SKY
        jsr _disc_fill
        lda ex_rad
        jsr push_xyr
        lda #COL_ORANGE
        jsr _color_box
        lda ex_k                        ; damage_players(x, y, r, shooter, 0, 10)
        asl
        tax
        lda ex_x,x
        sta dp_x
        lda ex_x+1,x
        sta dp_x+1
        lda ex_y,x
        sta dp_y
        lda ex_y+1,x
        sta dp_y+1
        lda ex_rad
        sta dp_r
        mov16 dp_sh, ex_sh
        lda #0
        sta dp_imm
        sta dp_imm+1
        lda #10
        sta dp_scale
        jsr dmg_all
        slt16 dp_x, ex_minx
        bpl :+
        mov16 ex_minx, dp_x
:       slt16 ex_maxx, dp_x
        bpl :+
        mov16 ex_maxx, dp_x
:       slt16 ex_maxy, dp_y
        bpl :+
        mov16 ex_maxy, dp_y
:       inc ex_k
        lda ex_k
        cmp ex_n
        jcc @ck
        lda ex_minx                     ; drop_range(minx - r, maxx + r, maxy + r + 1)
        sec
        sbc ex_rad
        tay
        lda ex_minx+1
        sbc #0
        tax
        tya
        jsr pushax
        lda ex_maxx
        clc
        adc ex_rad
        tay
        lda ex_maxx+1
        adc #0
        tax
        tya
        jsr pushax
        lda ex_maxy
        sec                             ; + r + 1
        adc ex_rad
        tay
        lda ex_maxy+1
        adc #0
        tax
        tya
        jsr _drop_range
        lda ex_sh
        ldx ex_sh+1
        jsr _settle_tanks
        jmp drones_show

; push x[k], y[k] and A (radius) for disc_fill / color_box
push_xyr:
        pha
        lda ex_k
        asl
        tay
        lda ex_x,y
        ldx ex_x+1,y
        jsr pushax
        lda ex_k
        asl
        tay
        lda ex_y,y
        ldx ex_y+1,y
        jsr pushax
        pla
        jmp pusha

; -------------------------------------------------------------------
; void process_deaths(void): explode the queued tanks in order (deaths
; during these explosions join the queue)
; -------------------------------------------------------------------
_process_deaths:
        lda #0
        sta dhead
@next:  ldx dhead
        cpx deaths
        bcs @done
        inc dhead
        lda ds,x
        sta tmp4
        lda dq,x
        pha
        tay
        lda bit_tab,y                   ; sprite off (and in the shadow
        eor #$FF                        ;   that the raster IRQ uses)
        pha
        and _spr_ena
        sta _spr_ena
        pla
        and VIC_SPR_ENA
        sta VIC_SPR_ENA
        jsr sfx_die
        pla
        jsr pl_ptr2
        jsr center
        mov16 ex_x, cx
        mov16 ex_y, cy
        lda #0                          ; shooter (none: $FF)
        sta ex_sh
        sta ex_sh+1
        lda tmp4
        bmi :+
        jsr pl_ptr2
        mov16 ex_sh, ptr2
:       lda #3
        jsr _rnd_n
        tax
        lda death_radius,x
        sta ex_rad
        lda #1
        sta ex_n
        jsr explode_v
        jmp @next
@done:  lda #0
        sta deaths
        rts

; -------------------------------------------------------------------
; unsigned char proj_wall(Proj *pr)
;
; proj_step (hot.s) calls this when a shot leaves the field (sides or
; top) with walls on: wrap, bounce or stop at concrete (scorchinc
; resolve_wall). Works on the new position pm_x / pm_y; returns PS_FLY
; to go on with the (moved) point.
; -------------------------------------------------------------------
_proj_wall:
        sta ptr1
        stx ptr1+1
        mov16 nx, _pm_x
        mov16 ny, _pm_y
        lda _shot_wall
        sta pw_wall
        cmp #WALL_WRAP
        bne @bounce
        jsr x_out                       ; wrap: px += / -= 320 << 8
        jcc @fly
        ldy #1
        lda nx+1                        ; (+ $014000 or - $014000)
        bmi @wplus
        lda (ptr1),y
        sec
        sbc #$40
        sta (ptr1),y
        iny
        lda (ptr1),y
        sbc #$01
        sta (ptr1),y
        iny
        lda (ptr1),y
        sbc #0
        sta (ptr1),y
        jmp @wnew
@wplus: lda (ptr1),y
        clc
        adc #$40
        sta (ptr1),y
        iny
        lda (ptr1),y
        adc #$01
        sta (ptr1),y
        iny
        lda (ptr1),y
        adc #0
        sta (ptr1),y
@wnew:  ldy #1                          ; nx = px >> 8
        lda (ptr1),y
        sta nx
        iny
        lda (ptr1),y
        sta nx+1
        jmp @prev
@bounce:ldy #P_EVENTS                   ; more than 64 bounces: gone
        lda (ptr1),y
        clc
        adc #1
        sta (ptr1),y
        cmp #65
        bcc :+
        lda #PS_GONE
        ldx #0
        rts
:       lda pw_wall
        cmp #WALL_CONCRETE
        bne @soft
        lda nx+1                        ; hit_x = nx clamped to 0..319
        bpl :+
        lda #0
        sta _hit_x
        sta _hit_x+1
        beq @hy
:       jsr x_out
        bcc :+
        lda #<(FIELD_W - 1)
        sta _hit_x
        lda #>(FIELD_W - 1)
        sta _hit_x+1
        bne @hy
:       mov16 _hit_x, nx
@hy:    lda ny+1                        ; hit_y = max(ny, 0)
        bpl :+
        lda #0
        sta _hit_y
        sta _hit_y+1
        beq @hit
:       mov16 _hit_y, ny
@hit:   lda #PS_HIT
        ldx #0
        rts
@soft:  mov16 pw_pr, ptr1
        jsr sfx_bounce                  ; (changes ptr1)
        mov16 ptr1, pw_pr
        jsr x_out                       ; side wall
        bcc @top
        lda tmp1                        ; nx = 0 or 319 (tmp1: was negative)
        bpl :+
        lda #0
        sta nx
        sta nx+1
        beq @px
:       lda #<(FIELD_W - 1)
        sta nx
        lda #>(FIELD_W - 1)
        sta nx+1
@px:    ldy #0                          ; px = nx << 8
        tya
        sta (ptr1),y
        iny
        lda nx
        sta (ptr1),y
        iny
        lda nx+1
        sta (ptr1),y
        iny
        lda #0
        sta (ptr1),y
        ldy #P_VX                       ; vx = -vx
        jsr negate
        lda pw_wall
        cmp #WALL_PADDED
        bne :+
        ldy #P_VX                       ; padded: vx * 141/256, dy * 192/256
        lda #141
        jsr scale256
        ldy #P_VX+2
        lda #192
        jsr scale256
        jmp @top
:       cmp #WALL_SPRING
        bne @top
        ldy #P_VX                       ; spring: vx * 302/256
        lda #<302
        ldx #>302
        jsr scale256x
@top:   lda ny+1                        ; top wall
        bpl @prev
        lda #0
        sta ny
        sta ny+1
        ldy #4                          ; py = 0
        sta (ptr1),y
        iny
        sta (ptr1),y
        iny
        sta (ptr1),y
        iny
        sta (ptr1),y
        ldy #P_VX+2                     ; dy = -dy
        jsr negate
        lda pw_wall
        cmp #WALL_PADDED
        bne :+
        ldy #P_VX+2                     ; padded: dy * 141/256, vx * 192/256
        lda #141
        jsr scale256
        ldy #P_VX
        lda #192
        jsr scale256
        jmp @prev
:       cmp #WALL_SPRING
        bne @prev
        ldy #P_VX+2                     ; spring: dy * 302/256
        lda #<302
        ldx #>302
        jsr scale256x
@prev:  ldy #P_X+4                      ; prev_x = nx, prev_y = ny
        lda nx
        sta (ptr1),y
        iny
        lda nx+1
        sta (ptr1),y
        iny
        lda ny
        sta (ptr1),y
        iny
        lda ny+1
        sta (ptr1),y
@fly:   mov16 _pm_x, nx
        mov16 _pm_y, ny
        lda #PS_FLY
        ldx #0
        rts

; C = 1 when nx is off the field (< 0 or >= 320); tmp1 = $80 when < 0
x_out:  lda #0
        sta tmp1
        lda nx+1
        bmi @neg
        beq @in
        cmp #1
        bne @out
        lda nx
        cmp #<FIELD_W
        rts
@in:    clc
        rts
@neg:   lda #$80
        sta tmp1
@out:   sec
        rts

; negate the int at (ptr1),y
negate: lda #0
        sec
        sbc (ptr1),y
        sta (ptr1),y
        iny
        lda #0
        sbc (ptr1),y
        sta (ptr1),y
        rts

; int at (ptr1),y = its value * A/X / 256, rounded toward zero
; (C: (long)v * num / 256)
scale256:
        ldx #0
scale256x:
        sta mb
        stx mb+1
        sty tmp3
        lda (ptr1),y                    ; ma = |v|, s_neg = sign
        sta ma
        iny
        lda (ptr1),y
        sta ma+1
        sta s_neg
        bpl :+
        lda #0
        sec
        sbc ma
        sta ma
        lda #0
        sbc ma+1
        sta ma+1
:       jsr umul16                      ; p = |v| * num
        ldy tmp3
        lda p+1                         ; / 256
        ldx p+2
        bit s_neg
        bpl :+
        eor #$FF                        ; negative again
        clc
        adc #1
        pha
        txa
        eor #$FF
        adc #0
        tax
        pla
:       sta (ptr1),y
        iny
        txa
        sta (ptr1),y
        rts

; -------------------------------------------------------------------
; void fire_shot(void): the active player fires the selected weapon
; -------------------------------------------------------------------
_fire_shot:
        jsr drones_show                 ; (repaint drones an effect covered)
        lda _g+G_WALL_MODE              ; this shot's wall
        cmp #WALL_ERRATIC
        bne :+
        lda #5                          ; erratic: a random real wall
        jsr _rnd_n
        clc
        adc #WALL_CONCRETE
        bne @wall
:       cmp #WALL_RANDOM
        bne @wall
        lda _g+G_ACTIVE_WALL            ; random: the round's wall
@wall:  sta _shot_wall
        sta _g+G_ACTIVE_WALL
        lda _g+G_WIND                   ; shot_wind = wind * 20
        sta tmp1
        ldx #0
        cmp #$80
        bcc :+
        dex
:       stx tmp2
        asl tmp1                        ; * 4
        rol tmp2
        asl tmp1
        rol tmp2
        lda tmp1
        ldx tmp2
        asl tmp1                        ; * 16
        rol tmp2
        asl tmp1
        rol tmp2
        clc
        adc tmp1
        sta _shot_wind
        txa
        adc tmp2
        sta _shot_wind+1
        lda _g+G_ACTIVE                 ; p, w (before use_ammo, which
        jsr pl_ptr2                     ;   may switch back to missiles)
        mov16 fs_p, ptr2
        ldy #PL_WEAPON
        lda (ptr2),y
        sta tmp1
        asl
        asl
        adc tmp1                        ; * 5
        adc #<_weapons
        sta fs_w
        lda #>_weapons
        adc #0
        sta fs_w+1
        mov16 ptr1, fs_w
        ldy #2                          ; kind
        lda (ptr1),y
        sta fs_kind
        lda #<msg_turn
        ldx #>msg_turn
        jsr _set_message
        lda _g+G_ACTIVE
        jsr _use_ammo
        lda fs_kind
        cmp #WK_LASER
        bne :+
        lda fs_p
        ldx fs_p+1
        jsr _fire_laser
        jmp _process_deaths
:       cmp #WK_PLASMA
        bne :+
        pushv fs_p
        lda fs_w
        ldx fs_w+1
        jsr _fire_plasma
        jmp _process_deaths
:       lda #SFX_FIRE
        jsr _sfx_play
        lda _g+G_ACTIVE
        jsr _tracer_shot
        sta fs_trace
        pushv fs_p                      ; from the muzzle
        lda #2
        jsr _turret_pos
        mov16 pi_x, _tur_x
        mov16 pi_y, _tur_y
        mov16 ptr2, fs_p                ; launch(power, angle)
        ldy #PL_POWER+1
        lda (ptr2),y
        tax
        dey
        lda (ptr2),y
        jsr pushax
        ldy #PL_ANGLE+1
        lda (ptr2),y
        tax
        dey
        lda (ptr2),y
        jsr _launch
        mov16 pi_vx, _ln_vx
        mov16 pi_dy, _ln_dy
        lda #<pr
        sta ptr1
        lda #>pr
        sta ptr1+1
        jsr pinit
        jsr _update_tanks_top
        lda #PS_FLY
        sta fs_st
@fly:   lda pr+P_TICKS                  ; while (ticks < MAX_TICKS)
        cmp #<MAX_TICKS
        lda pr+P_TICKS+1
        sbc #>MAX_TICKS
        jcs @end
        lda #0                          ; the dot is solid: off before the test
        jsr _dot_erase
        lda #<pr
        ldx #>pr
        jsr pushax
        lda #PH_LINE
        jsr _proj_step
        sta fs_st
        cmp #PS_FLY
        jne @end
        mov16 dt_x, pr+P_X              ; enemy drones near the shot?
        mov16 dt_y, pr+P_Y
        lda _g+G_ACTIVE
        sta dt_sh
        jsr drone_tick
        bcc :+
        lda #0
        jsr _dot_erase
        jsr intercept_fx                ; shot down
        lda #<msg_icpt
        ldx #>msg_icpt
        jmp _set_message
:       lda fs_trace
        beq :+
        jsr trail
:       lda fs_kind                     ; MIRV: split after the top
        cmp #WK_MIRV
        bne @draw
        lda pr+P_TICKS+1
        bne :+
        lda pr+P_TICKS
        cmp #3
        bcc @draw
:       lda pr+P_VX+3                   ; dy > 0
        bmi @draw
        ora pr+P_VX+2
        beq @draw
        pushv fs_p
        pushv fs_w
        lda #<pr
        ldx #>pr
        jsr _fire_mirv
        jmp _process_deaths
@draw:  mov16 _dot_px, pr+P_X
        mov16 _dot_py, pr+P_Y
        lda #COL_WHITE
        sta _dot_pc
        lda #0
        jsr _dot_show
        jsr _hw_wait_frame
        jmp @fly
@end:   lda #0
        jsr _dot_erase
        lda fs_st
        cmp #PS_HIT
        beq :+
        lda #<msg_left
        ldx #>msg_left
        jmp _set_message
:       pushv _hit_x                    ; the effect
        pushv _hit_y
        lda fs_kind
        cmp #WK_SAND
        bne :+
        lda fs_p
        ldx fs_p+1
        jsr _sand_bomb
        jmp _process_deaths
:       cmp #WK_ROLLER
        bne :+
        pushv pr+P_VX
        pushv fs_w
        lda fs_p
        ldx fs_p+1
        jsr _roller
        jmp _process_deaths
:       cmp #WK_DIGGER
        bne :+
        pushv fs_w
        lda fs_p
        ldx fs_p+1
        jsr _digger
        jmp _process_deaths
:       cmp #WK_FUNKY
        bne :+
        pushv fs_w
        lda fs_p
        ldx fs_p+1
        jsr _funky
        jmp _process_deaths
:       cmp #WK_NAPALM
        bne :+
        pushv fs_w
        lda fs_p
        ldx fs_p+1
        jsr _napalm
        jmp _process_deaths
:       jsr incsp4                      ; explode(hit_x, hit_y, radius, p)
                                        ;   (the pushed point is not needed)
        mov16 ex_x, _hit_x
        mov16 ex_y, _hit_y
        mov16 ex_sh, fs_p
        mov16 ptr1, fs_w
        ldy #W_RADIUS
        lda (ptr1),y
        sta ex_rad
        lda #1
        sta ex_n
        jsr explode_v
        jmp _process_deaths

; tracer: the step's path as trail pixels (they behave like sky)
trail:  pushv pr+P_X+4                  ; line_begin(prev_x, prev_y, x, y)
        pushv pr+P_X+6
        pushv pr+P_X
        lda pr+P_Y
        ldx pr+P_Y+1
        jsr _line_begin
@pt:    jsr _line_next
        tax
        beq @r
        lda _pt_x+1                     ; on the field?
        beq :+
        cmp #1
        bne @pt
        lda _pt_x
        cmp #<FIELD_W
        bcs @pt
:       lda _pt_y+1
        bne @pt
        lda _pt_y
        cmp #FIELD_ROWS
        bcs @pt
        sta _bm_y
        lda _pt_x+1
        lsr
        lda _pt_x
        ror
        sta _bm_x
        jsr _bm_get                     ; only over sky
        cmp #PIX_SKY
        bne @pt
        lda #PIX_TRAIL
        sta _bm_v
        jsr _bm_put
        jmp @pt
@r:     rts
