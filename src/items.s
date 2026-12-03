;
; items.s - money, ammo and items (scorchinc rules), AI shopping
;           (assembly version of items.c)
;
; Shop rows: 0..17 are the weapons, 18..26 the items. Prices and cash are
; longs (prices fit 24 bits, so the price table has three byte columns).
; Interceptor drones are not in the game yet, so that item is not for
; sale.
;
; The player state lives in Stocks (game64.h), one array per field
; indexed by player, so C reads it as st_cash[i], AMMO(i, w) and so on;
; text.c checks the offsets below at compile time.
;
; Every routine keeps the C version's rules and order of random numbers,
; so the AI buys exactly what it bought before (tools/bench.py checks).
;
; Conventions (cc65): a C function's last argument arrives in A/X (a long
; in A/X/sreg), the others on the C stack; results come back in A/X.
;
        .include "game.inc"
        .include "sfx.inc"
        .macpack longbranch             ; jne, jeq ...: branch, or branch + jmp when far
        .linecont +                     ; (long tables below)

        .export _stock, _ammo_row, _item_row
        .export _row_name, _row_price, _row_bundle, _row_max
        .export _row_qty, _row_add, _row_for_sale
        .export _stock_new_game, _stock_new_round, _record_gain, _record_kill
        .export _shield_absorb, _use_item, _can_auto_defend, _auto_defend_ai
        .export _parachute_save, _tracer_shot
        .export _weapon_usable, _next_weapon, _use_ammo, _ai_pick_weapon, _ai_shop
        .export gain, gv, pl_index                      ; for shot.s
        .export qty, bundle, add, price_lo, price_md, price_hi   ; for ui.s

        .import popa, popax, pusheax, tosumuleax, tosudiveax   ; cc65 runtime
        .importzp sreg, ptr1, tmp1, tmp2, tmp3, tmp4
        .import _g, _weapons, _rnd_n, _tank_update_sprite
        .import _sfx_play                               ; sid.s
        .import _dr_on, drone_launch                    ; drone.s
        .export _ai_defend

NUM_ITEMS   = 9
SHOP_ROWS   = NUM_WEAPONS + NUM_ITEMS   ; 27
UNLIMITED   = 99
UNLIMITED_DRONES = 10                   ; interceptors per round in unlimited games
MAX_FUEL    = 1000
NO_ROW      = $FF

ITEM_SHIELD = 0                         ; 0..2: light, medium, heavy shield
ITEM_HEAVY_SHIELD = 2
ITEM_PARACHUTE = 3
ITEM_BATTERY = 4
ITEM_TRACER = 5
ITEM_AUTODEFENSE = 6
ITEM_INTERCEPTOR = 7
ROW_FUEL    = NUM_WEAPONS + 8

AI_SHOOTER  = 1

; Stocks (game64.h)
ST_CASH     = 0                         ; long[8]
ST_EARNED   = 32                        ; long[8], this round
ST_GAIN     = 64                        ; long[8], this game
ST_KILLS    = 96                        ; unsigned int[8]
ST_FUEL     = 112                       ; unsigned int[8]
ST_SHIELD   = 128                       ; unsigned char[8]: item + 1, 0 = none
ST_STR      = 136                       ; int[8]: shield strength left
ST_PARA     = 152                       ; unsigned char[8]: parachute armed
ST_TRACER   = 160                       ; unsigned char[8]: tracer on
ST_AMMO     = 168                       ; unsigned char[8 * 18]
ST_ITEMS    = 312                       ; unsigned char[8 * 9]
ST_SIZE     = 384

st_cash     = _stock + ST_CASH
st_earned   = _stock + ST_EARNED
st_kills    = _stock + ST_KILLS
st_fuel     = _stock + ST_FUEL
st_shield   = _stock + ST_SHIELD
st_str      = _stock + ST_STR
st_para     = _stock + ST_PARA
st_tracer   = _stock + ST_TRACER
st_ammo     = _stock + ST_AMMO
st_items    = _stock + ST_ITEMS

; shop row flags
F_SALE      = $01                       ; in the shop
F_AI        = $02                       ; the AI may buy it (not laser, plasma)
F_DEF       = $04                       ; defensive (AI Killer's extras)
F_WEAPON    = $08

; ===================================================================
        .segment "BSS"

_stock:     .res ST_SIZE
gv:         .res 4      ; gain: amount
sa_i:       .res 1      ; shield_absorb: player, damage, absorbed
sa_dmg:     .res 2
sa_abs:     .res 2
ui_i:       .res 1      ; use_item: player, item
ui_it:      .res 1
ui_n:       .res 1      ;   item slot
ad_i:       .res 1      ; auto_defend_ai: player, item row, shield
ad_row:     .res 1
ad_k:       .res 1
pk_fav:     .res 2      ; ai_pick_weapon: favourites, ammo row, tries, weapon
pk_row:     .res 1
pk_k:       .res 1
pk_w:       .res 1
sh_i:       .res 1      ; ai_shop: player, AI type - 1, defensive buys,
sh_type:    .res 1      ;   purchases left, rows found, row loop,
sh_def:     .res 1      ;   Killer's choices
sh_guard:   .res 1
sh_n:       .res 1
sh_r:       .res 1
sh_lethal:  .res 1
sh_dr:      .res 1
sh_rows:    .res SHOP_ROWS
br_mask:    .res 1      ; best_row: row filter, best so far
br_best:    .res 1

; ===================================================================
        .segment "CODE9"                ; runs at $9000, see src/hicopy.s

_ammo_row:  .byte 0, 18, 36, 54, 72, 90, 108, 126   ; i * NUM_WEAPONS
_item_row:  .byte 0, 9, 18, 27, 36, 45, 54, 63      ; i * NUM_ITEMS

; scorchinc prices: weapons, then items
.define PRICES 0, 20000, 40000, 5000, 7000, 13000, 20000, 2000, 4000, 6000, \
               30000, 50000, 10000, 20000, 35000, 90000, 25000, 30000, \
               20000, 27000, 35000, 2000, 4500, 100, 5000, 18000, 10000
price_lo:   .lobytes PRICES
price_md:   .hibytes PRICES
price_hi:   .bankbytes PRICES

; AI purchase desirability per row: scorchinc's ai_purchase_power,
; computed from its weapon and item tables (blast radius x spread, plus a
; price share; fixed values for items)
.define BUY_POWER 1220, 8986, 15533, 7736, 2535, 4743, 8498, 3094, 4969, 7088, \
                  11316, 24006, 17913, 35826, 8376, 24188, 20883, 15244, \
                  14833, 20800, 26833, 6500, 9000, 2500, 11500, 17000, 5000
bp_lo:      .lobytes BUY_POWER
bp_hi:      .hibytes BUY_POWER

rowflags:   .byte 0                                     ; missile: free
            .repeat 15
            .byte F_SALE | F_AI | F_WEAPON              ; baby nuke .. death head
            .endrep
            .byte F_SALE | F_WEAPON, F_SALE | F_WEAPON  ; laser, plasma
            .byte F_SALE | F_AI | F_DEF                 ; shield
            .byte F_SALE | F_AI | F_DEF                 ; medium shield
            .byte F_SALE | F_AI | F_DEF                 ; heavy shield
            .byte F_SALE | F_AI | F_DEF                 ; parachute
            .byte F_SALE | F_AI                         ; battery
            .byte F_SALE | F_AI                         ; tracer
            .byte F_SALE | F_AI | F_DEF                 ; auto defense
            .byte F_SALE | F_AI | F_DEF                 ; interceptor
            .byte F_SALE | F_AI                         ; fuel

n_shield:   .asciiz "shield"
n_medium:   .asciiz "medium shield"
n_heavy:    .asciiz "heavy shield"
n_para:     .asciiz "parachute"
n_battery:  .asciiz "battery"
n_tracer:   .asciiz "tracer"
n_auto:     .asciiz "auto defense"
n_drone:    .asciiz "interceptor"
n_fuel:     .asciiz "fuel"
.define ITEM_NAMES n_shield, n_medium, n_heavy, n_para, n_battery, n_tracer, \
                   n_auto, n_drone, n_fuel
name_lo:    .lobytes ITEM_NAMES
name_hi:    .hibytes ITEM_NAMES

strength_lo:.lobytes 1000, 2000, 3000           ; shields: strength (power units)
strength_hi:.hibytes 1000, 2000, 3000
permille_lo:.lobytes 900, 950, 990              ;   and their share of the damage
permille_hi:.hibytes 900, 950, 990
bounty_lo:  .lobytes 40000, 10000, 20000, 30000 ; kill: human, AI types 1..3
bounty_hi:  .hibytes 40000, 10000, 20000, 30000

; -------------------------------------------------------------------
; shop rows
; -------------------------------------------------------------------

; const char *row_name(unsigned char r)
_row_name:
        cmp #NUM_WEAPONS
        bcs @item
        sta tmp1
        asl
        asl
        adc tmp1                        ; r * 5 (C = 0)
        tay
        lda _weapons,y
        ldx _weapons+1,y
        rts
@item:  tay
        lda name_lo-NUM_WEAPONS,y
        ldx name_hi-NUM_WEAPONS,y
        rts

; long row_price(unsigned char r)
_row_price:
        tay
        lda #0
        sta sreg+1
        lda price_hi,y
        sta sreg
        ldx price_md,y
        lda price_lo,y
        rts

; unsigned char row_bundle(unsigned char r): 100 fuel units, else 1
_row_bundle:
        ldx #0
bundle: cmp #ROW_FUEL
        lda #1
        bcc :+
        lda #100
:       rts

; unsigned int row_max(unsigned char r): 1000 fuel units, else 99
_row_max:
        cmp #ROW_FUEL
        beq @fuel
        lda #99
        ldx #0
        rts
@fuel:  lda #<MAX_FUEL
        ldx #>MAX_FUEL
        rts

; unsigned char row_for_sale(unsigned char r)
_row_for_sale:
        tay
        lda rowflags,y
        and #F_SALE
        ldx #0
        rts

; unsigned int row_qty(unsigned char i, unsigned char r)
_row_qty:
        sta tmp1
        jsr popa
        tax
; qty: X = player, tmp1 = row -> A/X (keeps tmp1)
qty:    lda tmp1
        cmp #NUM_WEAPONS
        bcs @nw
        adc _ammo_row,x                 ; C = 0
        tay
        lda st_ammo,y
        ldx #0
        rts
@nw:    cmp #ROW_FUEL
        bne @it
        txa
        asl
        tay
        lda st_fuel,y
        ldx st_fuel+1,y
        rts
@it:    adc _item_row,x                 ; C = 0 (r < ROW_FUEL)
        tay
        lda st_items-NUM_WEAPONS,y
        ldx #0
        rts

; void row_add(unsigned char i, unsigned char r, int n)
_row_add:
        sta tmp2
        stx tmp3
        jsr popa
        sta tmp1
        jsr popa
        tax
; add: X = player, tmp1 = row, tmp3:tmp2 = n (keeps tmp1)
add:    lda tmp1
        cmp #NUM_WEAPONS
        bcs @nw
        adc _ammo_row,x
        tay
        lda st_ammo,y
        clc
        adc tmp2
        sta st_ammo,y
        rts
@nw:    cmp #ROW_FUEL
        bne @it
        txa
        asl
        tay
        lda st_fuel,y
        clc
        adc tmp2
        sta st_fuel,y
        lda st_fuel+1,y
        adc tmp3
        sta st_fuel+1,y
        rts
@it:    adc _item_row,x
        tay
        lda st_items-NUM_WEAPONS,y
        clc
        adc tmp2
        sta st_items-NUM_WEAPONS,y
        rts

; -------------------------------------------------------------------
; game and round start
; -------------------------------------------------------------------

; void stock_new_game(void): all zero, starting cash, unlimited missiles
_stock_new_game:
        lda #0
        ldx #ST_SIZE / 2
:       sta _stock-1,x
        sta _stock+ST_SIZE/2-1,x
        dex
        bne :-
        ldx _g+G_NPLAYERS
        beq @r
@p:     dex
        txa
        asl
        asl
        tay
        jsr set_cash
        ldy _ammo_row,x
        lda #UNLIMITED
        sta st_ammo,y
        txa
        bne @p
@r:     rts

; cash of the player at Y = 4 * i := g.initial_cash
set_cash:
        lda _g+G_CASH
        sta st_cash,y
        lda _g+G_CASH+1
        sta st_cash+1,y
        lda _g+G_CASH+2
        sta st_cash+2,y
        lda _g+G_CASH+3
        sta st_cash+3,y
        rts

; void stock_new_round(void): shields and drones end with the round
; (parachute and tracer stay armed); unlimited games refill everything
; (99 of each, 10 interceptors) and top the cash up to the starting cash
_stock_new_round:
        lda #0
        ldx #4 * MAX_PLAYERS - 1
:       sta st_earned,x
        dex
        bpl :-
        ldx #MAX_PLAYERS - 1
:       sta st_shield,x
        sta _dr_on,x                    ; drones end with the round too
        dex
        bpl :-
        lda _g+G_UNLIMITED
        beq @r
        lda #UNLIMITED                  ; ammo and items (adjacent)
        ldx #ST_SIZE - ST_AMMO
:       sta st_ammo-1,x
        dex
        bne :-
        ldx #MAX_PLAYERS - 1            ; but only UNLIMITED_DRONES drones:
:       ldy _item_row,x                 ;   with unlimited drones every shot
        lda #UNLIMITED_DRONES           ;   could be shot down, and a round
        sta st_items+ITEM_INTERCEPTOR,y ;   might never end
        dex
        bpl :-
        ldx _g+G_NPLAYERS
        beq @r
@p:     dex
        txa
        asl
        tay
        lda #<MAX_FUEL
        sta st_fuel,y
        lda #>MAX_FUEL
        sta st_fuel+1,y
        tya
        asl
        tay                             ; 4 * i
        lda st_cash,y                   ; cash < initial_cash (signed)?
        cmp _g+G_CASH
        lda st_cash+1,y
        sbc _g+G_CASH+1
        lda st_cash+2,y
        sbc _g+G_CASH+2
        lda st_cash+3,y
        sbc _g+G_CASH+3
        bvc :+
        eor #$80
:       bpl :+
        jsr set_cash
:       txa
        bne @p
@r:     rts

; -------------------------------------------------------------------
; money
; -------------------------------------------------------------------

; void record_gain(unsigned char i, long gain): cash, earned and gain
_record_gain:
        sta gv
        stx gv+1
        lda sreg
        sta gv+2
        lda sreg+1
        sta gv+3
        jsr popa
; gain: A = player, gv = amount
gain:   asl
        asl
        tax                             ; X = 4 * i in st_cash
        lda #3
        sta tmp1                        ; three arrays, 32 bytes apart
@arr:   ldy #0
        clc
@b:     lda st_cash,x
        adc gv,y
        sta st_cash,x
        inx
        iny
        tya
        and #3                          ; (and keeps C)
        bne @b
        txa
        clc
        adc #4 * MAX_PLAYERS - 4
        tax
        dec tmp1
        bne @arr
        rts

; void record_kill(Player *shooter, Player *victim)
; bounty: $40000 for a human, $10000 / 20000 / 30000 for the AI types;
; a suicide costs $10000
_record_kill:
        sta tmp3                        ; victim (low byte)
        stx tmp4
        jsr popax                       ; shooter
        sta ptr1
        stx ptr1+1
        ora ptr1+1
        beq @r                          ; no shooter
        lda ptr1
        jsr pl_index
        sta tmp2                        ; shooter's index
        lda ptr1
        cmp tmp3
        bne @kill
        lda ptr1+1
        cmp tmp4
        bne @kill
        lda #<-10000                    ; suicide
        sta gv
        lda #>-10000
        sta gv+1
        lda #$FF
        sta gv+2
        sta gv+3
        lda tmp2
        jmp gain
@kill:  lda tmp3                        ; victim->ai
        sta ptr1
        lda tmp4
        sta ptr1+1
        ldy #PL_AI
        lda (ptr1),y
        tax
        lda bounty_lo,x
        sta gv
        lda bounty_hi,x
        sta gv+1
        lda #0
        sta gv+2
        sta gv+3
        lda tmp2
        jsr gain
        ldx tmp2                        ; ++shooter->kills, ++st_kills[i]
        jsr pl_ptr
        ldy #PL_KILLS
        lda (ptr1),y
        clc
        adc #1
        sta (ptr1),y
        lda tmp2
        asl
        tax
        inc st_kills,x
        bne @r
        inc st_kills+1,x
@r:     rts

; A = low byte of &g.players[i] -> A = i (the players are 17 bytes)
pl_index:
        sec
        sbc #<_g                        ; (mod 256: the offset is < 256)
        ldx #$FF
        sec                             ; (no borrow from a page crossing)
@d:     inx
        sbc #PL_SIZE
        bcs @d
        txa
        rts

; ptr1 = &g.players[X]; keeps X
pl_ptr: txa
        asl
        asl
        asl
        asl
        stx tmp1
        adc tmp1                        ; * 17 (C = 0)
        adc #<_g
        sta ptr1
        lda #>_g
        adc #0
        sta ptr1+1
        rts

; -------------------------------------------------------------------
; items
; -------------------------------------------------------------------

; switch on shield A (0..2) for player X and redraw the tank
set_shield:
        sta tmp2
        clc
        adc #1
        sta st_shield,x
        txa
        pha
        asl
        tax
        ldy tmp2
        lda strength_lo,y
        sta st_str,x
        lda strength_hi,y
        sta st_str+1,x
        lda #SFX_SHIELD
        jsr _sfx_play
        pla
        jmp _tank_update_sprite

; int shield_absorb(unsigned char i, int dmg): returns the damage left.
; The shield takes its share of the damage while its strength lasts; it
; breaks below 200.
_shield_absorb:
        sta sa_dmg
        stx sa_dmg+1
        jsr popa
        sta sa_i
        tax
        lda st_shield,x
        bne :+
        lda sa_dmg                      ; no shield
        ldx sa_dmg+1
        rts
:       lda #0                          ; absorbed = dmg * permille / 1000
        sta sreg
        sta sreg+1
        lda sa_dmg
        ldx sa_dmg+1
        jsr pusheax
        ldx sa_i
        ldy st_shield,x
        lda #0
        sta sreg
        sta sreg+1
        ldx permille_hi-1,y
        lda permille_lo-1,y
        jsr tosumuleax
        jsr pusheax
        lda #0
        sta sreg
        sta sreg+1
        lda #<1000
        ldx #>1000
        jsr tosudiveax
        sta sa_abs
        stx sa_abs+1
        lda sa_i
        asl
        tax
        lda st_str,x                    ; at most the strength left
        cmp sa_abs
        lda st_str+1,x
        sbc sa_abs+1
        bcs :+
        lda st_str,x
        sta sa_abs
        lda st_str+1,x
        sta sa_abs+1
:       lda st_str,x                    ; strength -= absorbed
        sec
        sbc sa_abs
        sta st_str,x
        lda st_str+1,x
        sbc sa_abs+1
        sta st_str+1,x
        bne @ok
        lda st_str,x
        cmp #200
        bcs @ok
        lda #0                          ; broken
        sta st_str,x
        ldx sa_i
        sta st_shield,x
@ok:    lda sa_i                        ; weaker ring, or none
        jsr _tank_update_sprite
        lda sa_dmg
        sec
        sbc sa_abs
        pha
        lda sa_dmg+1
        sbc sa_abs+1
        tax
        pla
        rts

; unsigned char use_item(unsigned char i, unsigned char it): use or
; toggle an item from the inventory; 1 if something happened
_use_item:
        sta ui_it
        jsr popa
        sta ui_i
        tay                             ; Y = player
        lda _item_row,y
        clc
        adc ui_it
        tax                             ; X = item slot
        lda ui_it
        cmp #ITEM_PARACHUTE
        bcc @shield
        beq @toggle
        cmp #ITEM_BATTERY
        beq @batt
        cmp #ITEM_INTERCEPTOR
        beq @drone
        cmp #ITEM_TRACER
        jne @no
        tya                             ; tracer flags follow the parachute
        adc #MAX_PLAYERS - 1            ;   flags (C = 1)
        tay
        jmp @toggle
@drone: lda st_items,x                  ; drone: one in stock, none up
        jeq @no
        stx ui_n
        lda ui_i
        jsr drone_launch                ; (plays its sound)
        jcc @no
        ldx ui_n
        dec st_items,x
        lda #1
        ldx #0
        rts
@toggle:lda st_items,x                  ; needs one, or switches off
        ora st_para,y
        jeq @no
        lda st_para,y
        eor #1
        sta st_para,y
        jpl @yes
@shield:lda st_items,x
        jeq @no
        dec st_items,x
        ldx ui_i
        lda ui_it
        jsr set_shield
        jmp @yes
@batt:  lda st_items,x                  ; battery: +100 power and health
        jeq @no
        stx ui_n
        ldx ui_i
        jsr pl_ptr
        ldy #PL_LIMIT                   ; full health: refused
        lda (ptr1),y
        cmp #<MAX_POWER
        iny
        lda (ptr1),y
        sbc #>MAX_POWER
        bvc :+
        eor #$80
:       bpl @no
        ldx ui_n
        dec st_items,x
        ldy #PL_LIMIT                   ; limit = min(limit + 100, 1000)
        lda (ptr1),y
        clc
        adc #100
        sta tmp1
        iny
        lda (ptr1),y
        adc #0
        sta tmp2
        lda #<MAX_POWER
        cmp tmp1
        lda #>MAX_POWER
        sbc tmp2
        bvc :+
        eor #$80
:       bpl :+
        lda #<MAX_POWER
        sta tmp1
        lda #>MAX_POWER
        sta tmp2
:       lda tmp2
        sta (ptr1),y
        dey
        lda tmp1
        sta (ptr1),y
        ldy #PL_POWER                   ; power = min(power + 100, limit)
        lda (ptr1),y
        clc
        adc #100
        sta tmp3
        iny
        lda (ptr1),y
        adc #0
        sta tmp4
        lda tmp1
        cmp tmp3
        lda tmp2
        sbc tmp4
        bvc :+
        eor #$80
:       bpl :+
        lda tmp1
        sta tmp3
        lda tmp2
        sta tmp4
:       lda tmp4
        sta (ptr1),y
        dey
        lda tmp3
        sta (ptr1),y
@yes:   lda #SFX_ITEM                   ; (shields: SFX_SHIELD in set_shield)
        ldx ui_it
        cpx #ITEM_PARACHUTE
        bcc :+
        jsr _sfx_play
:       lda #1
        ldx #0
        rts
@no:    lda #0
        tax
        rts

; unsigned char can_auto_defend(unsigned char i): the auto defense item
; and something defensive to switch on
_can_auto_defend:
        tax
        ldy _item_row,x
; can_def: Y = the player's item row -> A = 0 / 1, Z flag set from it
can_def:ldx #0
        lda st_items+ITEM_AUTODEFENSE,y
        beq @r
        lda st_items+0,y
        ora st_items+1,y
        ora st_items+2,y
        ora st_items+3,y
        ora st_items+4,y
        ora st_items+5,y
        ora st_items+ITEM_INTERCEPTOR,y
        beq @r
        lda #1
@r:     rts

; void auto_defend_ai(unsigned char i): AI auto defense at round start:
; the best shield, parachute and tracer
_auto_defend_ai:
        sta ad_i
        tax
        ldy _item_row,x
        sty ad_row
        jsr can_def
        beq @r
        ldx ad_row
        dec st_items+ITEM_AUTODEFENSE,x
        jsr ad_drone                    ; the drone first
        lda #ITEM_HEAVY_SHIELD          ; heavy, medium, light
        sta ad_k
@sh:    lda ad_row
        clc
        adc ad_k
        tax
        lda st_items,x
        beq @nsh
        dec st_items,x
        ldx ad_i
        lda ad_k
        jsr set_shield
        jmp @para
@nsh:   dec ad_k
        bpl @sh
@para:  ldy ad_row
        ldx ad_i
        lda st_items+ITEM_PARACHUTE,y
        beq :+
        lda #1
        sta st_para,x
:       lda st_items+ITEM_TRACER,y
        beq @r
        lda #1
        sta st_tracer,x
@r:     rts

; launch player ad_i's drone if it has one in stock and none up
ad_drone:
        ldx ad_i
        lda _dr_on,x
        bne @r
        lda ad_row
        clc
        adc #ITEM_INTERCEPTOR
        tax
        lda st_items,x
        beq @r
        stx ad_k
        lda ad_i
        jsr drone_launch
        bcc @r
        ldx ad_k
        dec st_items,x
@r:     rts

; void ai_defend(unsigned char i): at the start of an AI turn the AI
; launches its drone and switches on its best shield if none is up
; (scorchinc prepare_ai_defenses)
_ai_defend:
        sta ad_i
        tax
        ldy _item_row,x
        sty ad_row
        jsr ad_drone
        ldx ad_i
        lda st_shield,x
        bne @r
        lda #ITEM_HEAVY_SHIELD
        sta ad_k
@sh:    lda ad_row
        clc
        adc ad_k
        tax
        lda st_items,x
        beq @nsh
        dec st_items,x
        ldx ad_i
        lda ad_k
        jmp set_shield
@nsh:   dec ad_k
        bpl @sh
@r:     rts

; unsigned char parachute_save(unsigned char i, unsigned int fall):
; 1 = no fall damage (falls over 5 pixels use up a parachute)
_parachute_save:
        sta tmp1
        stx tmp2
        jsr popa
        tay                             ; Y = player = parachute flag
        lda tmp2
        bne :+
        lda tmp1
        cmp #6
        bcc no
:       ldx _item_row,y
        lda #ITEM_PARACHUTE
        bne use_one

; unsigned char tracer_shot(unsigned char i): 1 = draw a trail this shot
_tracer_shot:
        tax
        clc
        adc #MAX_PLAYERS                ; the tracer flag (after the parachutes)
        tay
        lda _item_row,x
        tax
        lda #ITEM_TRACER
; use one of item A of the player whose item row is X, if flag st_para[Y]
; is on; the flag goes off with the last one
use_one:
        stx tmp1
        clc
        adc tmp1
        tax                             ; X = item slot
        lda st_para,y
        beq no
        lda st_items,x
        beq no
        dec st_items,x
        bne yes
        lda #0
        sta st_para,y
yes:    lda #1
        ldx #0
        rts
no:     lda #0
        tax
        rts

; -------------------------------------------------------------------
; weapons
; -------------------------------------------------------------------

; unsigned char weapon_usable(unsigned char i, unsigned char w)
_weapon_usable:
        sta tmp1
        jsr popa
        tax
        lda _ammo_row,x
        clc
        adc tmp1
        tax
        lda st_ammo,x
        beq no
        bne yes

; unsigned char next_weapon(unsigned char i, unsigned char w): the next
; one with ammo (missiles always have it)
_next_weapon:
        sta tmp1                        ; w
        jsr popa
        tax
        lda _ammo_row,x
        sta tmp2
        ldy #NUM_WEAPONS
@l:     inc tmp1
        lda tmp1
        cmp #NUM_WEAPONS
        bcc :+
        lda #0
        sta tmp1
:       clc
        adc tmp2
        tax
        lda st_ammo,x
        bne @f
        dey
        bne @l
        lda #0
        tax
        rts
@f:     lda tmp1
        ldx #0
        rts

; void use_ammo(unsigned char i): one shot of the selected weapon; when
; it runs out, back to missiles
_use_ammo:
        tax
        jsr pl_ptr
        ldy #PL_WEAPON
        lda (ptr1),y
        beq @r                          ; missiles are unlimited
        clc
        adc _ammo_row,x
        tax
        lda st_ammo,x
        beq @r
        dec st_ammo,x
        bne @r
        lda #0
        sta (ptr1),y
@r:     rts

; unsigned char ai_pick_weapon(unsigned char i, const unsigned char *fav):
; a random favourite it has ammo for (6 tries), else the strongest weapon
; it owns (not laser or plasma: the AI aims ballistic shots only)
_ai_pick_weapon:
        sta pk_fav
        stx pk_fav+1
        jsr popa
        tax
        lda _ammo_row,x
        sta pk_row
        lda #6
        sta pk_k
@fav:   lda #6
        jsr _rnd_n
        tay
        lda pk_fav
        sta ptr1
        lda pk_fav+1
        sta ptr1+1
        lda (ptr1),y
        sta pk_w
        clc
        adc pk_row
        tax
        lda st_ammo,x
        bne @got
        dec pk_k
        bne @fav
        lda #0                          ; best = missile
        sta pk_w
        ldy #1
@b:     tya
        clc
        adc pk_row
        tax
        lda st_ammo,x
        beq @bn
        ldx pk_w                        ; buy_power[y] > buy_power[best]?
        lda bp_lo,x
        cmp bp_lo,y
        lda bp_hi,x
        sbc bp_hi,y
        bcs @bn
        sty pk_w
@bn:    iny
        cpy #16                         ; not laser (16), plasma (17)
        bcc @b
@got:   lda pk_w
        ldx #0
        rts

; -------------------------------------------------------------------
; AI shopping (scorchinc buy_ai_inventory)
; -------------------------------------------------------------------

; can player sh_i buy row Y? the AI may buy it, the cash covers the price
; and a bundle fits under the maximum: C = 1 yes. Keeps Y.
affordable:
        lda rowflags,y
        and #F_AI
        beq @no
        lda sh_i
        asl
        asl
        tax
        lda st_cash,x                   ; cash >= price (signed)
        cmp price_lo,y
        lda st_cash+1,x
        sbc price_md,y
        lda st_cash+2,x
        sbc price_hi,y
        lda st_cash+3,x
        sbc #0
        bvc :+
        eor #$80
:       bmi @no
        sty tmp1                        ; qty + bundle <= max
        ldx sh_i
        jsr qty
        sta tmp2
        stx tmp3
        ldy tmp1
        tya
        jsr bundle
        clc
        adc tmp2
        sta tmp2
        bcc :+
        inc tmp3
:       cpy #ROW_FUEL
        beq @fuel
        lda tmp3
        bne @no
        lda #99
        cmp tmp2
        rts
@fuel:  lda #<MAX_FUEL
        cmp tmp2
        lda #>MAX_FUEL
        sbc tmp3
        rts
@no:    clc
        rts

; buy row A for player sh_i: a bundle, cash -= price
buy:    sta tmp1
        jsr bundle
        sta tmp2
        lda #0
        sta tmp3
        ldx sh_i
        jsr add
        lda sh_i
        asl
        asl
        tax
        ldy tmp1
        lda st_cash,x
        sec
        sbc price_lo,y
        sta st_cash,x
        lda st_cash+1,x
        sbc price_md,y
        sta st_cash+1,x
        lda st_cash+2,x
        sbc price_hi,y
        sta st_cash+2,x
        lda st_cash+3,x
        sbc #0
        sta st_cash+3,x
        rts

; best affordable row with a flag of A (F_AI any, F_WEAPON, F_DEF) by
; desirability, ties to the dearer one -> A, NO_ROW when none
best_row:
        sta br_mask
        lda #NO_ROW
        sta br_best
        ldy #0
@r:     lda rowflags,y
        and br_mask
        beq @next
        jsr affordable
        bcc @next
        ldx br_best
        cpx #NO_ROW
        beq @take
        lda bp_lo,x                     ; buy_power[best] - buy_power[r]
        sec
        sbc bp_lo,y
        sta tmp4
        lda bp_hi,x
        sbc bp_hi,y
        bcc @take                       ; r more desirable
        ora tmp4
        bne @next                       ; best more desirable
        lda price_lo,x                  ; equal: price[best] < price[r]?
        cmp price_lo,y
        lda price_md,x
        sbc price_md,y
        lda price_hi,x
        sbc price_hi,y
        bcs @next
@take:  sty br_best
@next:  iny
        cpy #SHOP_ROWS
        bcc @r
        lda br_best
        rts

; void ai_shop(unsigned char i): Shooter buys at random, Cyborg the most
; desirable thing it can afford, Killer mostly the most desirable weapon
; plus up to two defensive items; at most 250 purchases
_ai_shop:
        sta sh_i
        lda _g+G_UNLIMITED
        jne @r
        ldx sh_i
        jsr pl_ptr
        ldy #PL_AI
        lda (ptr1),y
        sec
        sbc #AI_SHOOTER
        sta sh_type                     ; 0 Shooter, 1 Cyborg, else Killer
        lda #0
        sta sh_def
        lda #250
        sta sh_guard
@round: lda #0                          ; the rows it can buy
        sta sh_n
        sta sh_r
@cl:    ldy sh_r
        jsr affordable
        bcc :+
        ldx sh_n
        tya
        sta sh_rows,x
        inc sh_n
:       inc sh_r
        lda sh_r
        cmp #SHOP_ROWS
        bcc @cl
        lda sh_n
        beq @r
        lda sh_type
        bne @smart
        lda sh_n                        ; Shooter: any of them
        jsr _rnd_n
        tax
        lda sh_rows,x
        jmp @buy
@smart: cmp #1
        bne @killer
        lda #F_AI                       ; Cyborg: the best
        jsr best_row
        jmp @buy
@killer:lda #F_WEAPON
        jsr best_row
        sta sh_lethal
        lda #F_DEF
        jsr best_row
        sta sh_dr
        lda sh_def                      ; defensive: up to 2, 28% of the time
        cmp #2
        bcs @lethal
        lda sh_dr
        cmp #NO_ROW
        beq @lethal
        lda sh_lethal
        cmp #NO_ROW
        beq @def
        lda #100
        jsr _rnd_n
        cmp #28
        bcs @lethal
@def:   inc sh_def
        lda sh_dr
        jmp @buy
@lethal:lda sh_lethal
        cmp #NO_ROW
        bne @buy
        lda #F_AI
        jsr best_row
@buy:   jsr buy
        dec sh_guard
        jne @round
@r:     rts
