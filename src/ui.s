;
; ui.s - text-mode screens: statistics and round end, shop, inventory,
;        auto defense, system menu, help (assembly version of ui.c,
;        scorchinc ui.c)
;
; All screens are full-screen text (40 x 25, ROM font). The shop, the
; inventory and the system menu share one scrolling list: 20 rows on
; screen, and a cursor move without scrolling redraws only the two rows
; that change.
;
; Text goes out through textout.s (put_at and the number formatter).
; Fixed texts are inline after the call, which keeps each one small:
;     jsr print
;     .byte row, column, colour
;     .asciiz "text"
; Other output goes to the position and colour in at_row, at_col,
; at_color (set inline with "jsr at / .byte row, column, colour").
;
        .include "game.inc"
        .include "sfx.inc"
        .macpack longbranch

        .export _stats_screen, _round_end_screen, _shop_all
        .export _inventory_screen, _auto_defense_phase
        .export _help_screen, _system_menu

        .import popa, pusha                             ; cc65 runtime
        .importzp ptr1, ptr2, ptr3, ptr4, tmp1, tmp2, tmp3

        .import _hw_wait_frame                          ; hw.s
        .import _text_screen, _wait_release, _read_input   ; main.c
        .import _g, _player_colors, _ai_names           ; C data
        .import put_at, cell_addr, int_to_v, num_core, num_buf, num_v   ; textout.s
        .import _sfx_play                               ; sid.s
        .import _stock, _item_row, _ammo_row            ; items.s
        .import _row_name, _row_for_sale, _use_item, _can_auto_defend
        .import _auto_defend_ai, _ai_shop
        .import qty, bundle, add, price_lo, price_md, price_hi
        .import _dr_on                                  ; drone.s

COL_GREY    = 12
COL_LGREY   = 15

IN_LEFT     = 1                         ; input codes (hw.h)
IN_RIGHT    = 2
IN_UP       = 3
IN_DOWN     = 4
IN_FIRE     = 5
IN_STOP     = 7
IN_PLUS     = 8
IN_MINUS    = 9
IN_ITEMS    = 10

SYS_CONTINUE = 0                        ; system_menu results (game64.h)
SYS_MASS_KILL = 1
SYS_QUIT    = 2

ROW_FUEL    = NUM_WEAPONS + 8
SHOP_ROWS   = 27
ITEM_PARACHUTE = 3
ITEM_BATTERY = 4
ITEM_TRACER = 5
ITEM_AUTODEFENSE = 6
ITEM_INTERCEPTOR = 7
ITEM_FUEL   = 8
POW_INT     = 5                         ; num_core: start for ints (textout.s)

LIST_ROW0   = 3                         ; scrolling list: first screen row,
LIST_ROWS   = 20                        ;   rows on screen

st_cash     = _stock + 0
st_earned   = _stock + 32
st_gain     = _stock + 64
st_kills    = _stock + 96
st_fuel     = _stock + 112
st_shield   = _stock + 128
st_para     = _stock + 152
st_tracer   = _stock + 160
st_ammo     = _stock + 168
st_items    = _stock + 312

; jsr print + the inline text
.macro  PRINT   row, col, color, text
        jsr print
        .byte row, col, color
        .asciiz text
.endmacro
; jsr at + the inline position
.macro  AT      row, col, color
        jsr at
        .byte row, col, color
.endmacro

; ===================================================================
        .segment "BSS"

at_row:     .res 1      ; output position and colour
at_col:     .res 1
at_color:   .res 1
pn_i:       .res 1      ; player_name
ttl_i:      .res 1      ; title: player
list_n:     .res 1      ; scrolling list: entries, first shown, selected,
list_top:   .res 1      ;   entry drawing routine
list_sel:   .res 1
list_fn:    .res 2
lr_k:       .res 1      ; list_row: entry, screen row
lr_row:     .res 1
lm_old:     .res 1      ; list_move: selection before
lp_k:       .res 1      ; list_draw loop
in_code:    .res 1      ; the last input
order:      .res MAX_PLAYERS    ; stats_table: players in order
so_i:       .res 1
so_j:       .res 1
re_win:     .res 1      ; round_end_screen: winner, all AI, shop chosen,
re_demo:    .res 1      ;   shopping possible, last round, frames
re_shop:    .res 1
re_can:     .res 1
re_last:    .res 1
re_t:       .res 1
shop_rows:  .res SHOP_ROWS      ; shop: rows for sale, the order per row
shop_ord:   .res SHOP_ROWS * 2  ;   (unsigned int)
shopper:    .res 1
left:       .res 4      ;   cash left (long)
sh_r:       .res 1
sh_n:       .res 1
sa_i:       .res 1      ; shop_all
inv_rows:   .res SHOP_ROWS  ; inventory: rows shown, player, defense
inv_player: .res 1
inv_def:    .res 1
ib_k:       .res 1
ad_i:       .res 1      ; auto_defense_phase

; ===================================================================
        .segment "RODATA"

pl17:       .byte 0, 17, 34, 51, 68, 85, 102, 119   ; player offsets
s_gt:       .asciiz ">"
s_dollar:   .asciiz "$"
s_x:        .asciiz "x"
s_plus:     .asciiz "+"
s_space:    .asciiz " "
s_inf:      .asciiz "inf"
s_select:   .asciiz "select"
s_selected: .asciiz "selected"
s_on:       .asciiz "on"
s_off:      .asciiz "off"
s_install:  .asciiz "install"
s_drive:    .asciiz "drive"
s_activate: .asciiz "activate"
s_online:   .asciiz "online"
s_launch:   .asciiz "launch"
s_shop:     .asciiz "shop:"
s_inv:      .asciiz "inventory:"
s_autodef:  .asciiz "auto defense:"
s_sys0:     .asciiz "back to the game"
s_sys1:     .asciiz "statistics"
s_sys2:     .asciiz "keys"
s_sys3:     .asciiz "mass kill"
s_sys4:     .asciiz "quit game"
sys_lo:     .lobytes s_sys0, s_sys1, s_sys2, s_sys3, s_sys4
sys_hi:     .hibytes s_sys0, s_sys1, s_sys2, s_sys3, s_sys4

; help text: lines from row 4, ended by $FF
help_text:
        .asciiz "crsr left/right   turn the turret"
        .asciiz "crsr up/down      power +-10"
        .asciiz "+ / -             power +-100"
        .asciiz "space, return     fire"
        .asciiz "w, f1             next weapon"
        .asciiz "i                 inventory and items"
        .asciiz "s                 statistics"
        .asciiz "run/stop          system menu"
        .asciiz "m                 music on/off"
        .asciiz ""
        .asciiz "joystick 2: turn, power, fire"
        .asciiz "shift + crsr: the other direction"
        .asciiz ""
        .asciiz "menus: crsr moves, fire selects,"
        .asciiz "left/right change values"
        .byte $FF

; ===================================================================
        .segment "CODE"

; -------------------------------------------------------------------
; output helpers
; -------------------------------------------------------------------

; print: the inline row, column, colour and text after the jsr
print:  pla                             ; ptr3 = return address (last byte
        sta ptr3                        ;   of the jsr)
        pla
        sta ptr3+1
        ldy #1
        lda (ptr3),y
        sta at_row
        iny
        lda (ptr3),y
        sta at_col
        iny
        lda (ptr3),y
        sta at_color
        lda ptr3                        ; the text
        clc
        adc #4
        sta ptr3
        bcc :+
        inc ptr3+1
:       jsr put_p3                      ; (keeps ptr3)
        ldy #0                          ; return after the terminator
:       lda (ptr3),y
        beq :+
        iny
        bne :-
:       tya
        clc
        adc ptr3                        ; (rts adds 1)
        tax
        lda ptr3+1
        adc #0
        pha
        txa
        pha
        rts

; at: at_row, at_col, at_color from the inline bytes after the jsr
at:     pla
        sta ptr4
        pla
        sta ptr4+1
        ldy #1
        lda (ptr4),y
        sta at_row
        iny
        lda (ptr4),y
        sta at_col
        iny
        lda (ptr4),y
        sta at_color
        lda ptr4                        ; return after them
        clc
        adc #3
        tax
        lda ptr4+1
        adc #0
        pha
        txa
        pha
        rts

; string A/X (put_p3: at ptr3) at at_row, at_col in at_color
put_s:  sta ptr3
        stx ptr3+1
put_p3: lda at_color
        sta tmp1
        lda #0                          ; not reversed
        sta tmp2
        lda at_row
        ldx at_col
        jmp put_at

; the int A/X as a number
put_n:  jsr int_to_v
        ldy #POW_INT
        jsr num_core
put_buf:lda #<num_buf
        ldx #>num_buf
        jmp put_s

; "$" and the long num_v
money:  lda #<s_dollar
        ldx #>s_dollar
        jsr put_s
        inc at_col
        ldy #0
        jsr num_core
        jmp put_buf

; num_v = the long at A/X
long_at:sta ptr1
        stx ptr1+1
        ldy #3
:       lda (ptr1),y
        sta num_v,y
        dey
        bpl :-
        rts

; num_v = price of row A (3 bytes)
price_v:tay
        lda price_lo,y
        sta num_v
        lda price_md,y
        sta num_v+1
        lda price_hi,y
        sta num_v+2
        lda #0
        sta num_v+3
        rts

; Y spaces at at_row, at_col in at_color
fill:   sty tmp3
        lda at_row
        ldx at_col
        jsr cell_addr                   ; ptr1 screen, ptr2 colour RAM
        ldy tmp3
:       dey
        bmi :+
        lda #$20
        sta (ptr1),y
        lda at_color
        sta (ptr2),y
        jmp :-
:       rts

; the player's name ("player 2" / "cyborg") of player A at at_row, at_col
; in the player's colour (txt_player)
player_name:
        sta pn_i
        tax
        lda _player_colors,x
        sta at_color
        lda pl17,x
        tax
        lda _g+PL_AI,x
        pha
        asl
        tax
        ldy _ai_names+1,x
        lda _ai_names,x
        sty tmp3
        ldx tmp3
        jsr put_s
        pla
        bne :+
        lda at_col                      ; human: the number, 7 columns on
        clc
        adc #7
        sta at_col
        ldx pn_i
        inx
        txa
        ldx #0
        jmp put_n
:       rts

; title line: text A/X in yellow, then the name of player ttl_i
title:  pha
        txa
        pha
        jsr _text_screen
        AT 0, 1, COL_YELLOW
        pla
        tax
        pla
        jsr put_s
        ldy #0                          ; name after the text + 1 space
:       lda (ptr3),y
        beq :+
        iny
        bne :-
:       iny
        iny
        sty at_col
        lda ttl_i
        jmp player_name

; wait for an input -> A
menu_input:
        jsr _hw_wait_frame
        jsr _read_input
        tax
        beq menu_input
        sta in_code
        rts

; -------------------------------------------------------------------
; the scrolling list: entries 0 .. list_n - 1, LIST_ROWS on screen from
; LIST_ROW0; list_fn draws entry A at at_row in at_color
; -------------------------------------------------------------------
list_row:
        sta lr_k
        sec
        sbc list_top
        bcc @r                          ; above the shown part
        cmp #LIST_ROWS
        bcs @r                          ; below
        adc #LIST_ROW0
        sta lr_row
        sta at_row                      ; clear the row
        lda #0
        sta at_col
        lda #COL_LBLUE
        sta at_color
        ldy #40
        jsr fill
        lda lr_k
        cmp list_n
        bcs @r
        cmp list_sel                    ; the selected one in white
        bne :+
        ldx #COL_WHITE
        stx at_color
:       jsr call_fn
        lda lr_k
        cmp list_sel
        bne @r
        lda lr_row
        sta at_row
        lda #0
        sta at_col
        lda #COL_YELLOW
        sta at_color
        lda #<s_gt
        ldx #>s_gt
        jmp put_s
@r:     rts

call_fn:jmp (list_fn)

list_draw:
        lda #0
        sta lp_k
:       lda list_top
        clc
        adc lp_k
        jsr list_row
        inc lp_k
        lda lp_k
        cmp #LIST_ROWS
        bcc :-
        rts

; A = number of entries: show the list from its first entry
list_start:
        sta list_n
        lda #0
        sta list_top
        sta list_sel
        jmp list_draw

; cursor up / down (in_code): C = 1 if the input was a cursor move
list_move:
        lda list_sel
        sta lm_old
        lda in_code
        cmp #IN_UP
        bne @down
        lda list_sel
        beq @moved
        dec list_sel
        jmp @moved
@down:  cmp #IN_DOWN
        bne @no
        ldx list_sel
        inx
        cpx list_n
        bcs @moved
        stx list_sel
@moved: lda #SFX_MENU_MOVE
        jsr _sfx_play
        lda list_sel                    ; above the shown part: scroll up
        cmp list_top
        bcs :+
        sta list_top
        jsr list_draw
        sec
        rts
:       sbc list_top                    ; below: scroll down
        cmp #LIST_ROWS
        bcc @two
        lda list_sel
        sbc #LIST_ROWS - 1
        sta list_top
        jsr list_draw
        sec
        rts
@two:   lda lm_old                      ; else redraw the two rows
        jsr list_row
        lda list_sel
        jsr list_row
        sec
        rts
@no:    clc
        rts

; -------------------------------------------------------------------
; statistics
; -------------------------------------------------------------------

; the table from row 4: players by money earned this round, then kills
stats_table:
        ldx _g+G_NPLAYERS               ; order = 0, 1, ..
:       dex
        bmi :+
        txa
        sta order,x
        jmp :-
:       lda #1                          ; insertion sort
        sta so_i
@si:    lda so_i
        cmp _g+G_NPLAYERS
        jcs @sorted
        sta so_j
@sj:    ldx so_j
        beq @snext
        lda order,x                     ; b = order[j], a = order[j - 1]
        asl
        asl
        tay                             ; Y = 4 b
        lda order-1,x
        asl
        asl
        tax                             ; X = 4 a
        lda st_earned,y                 ; earned[b] < earned[a]: in place
        cmp st_earned,x
        lda st_earned+1,y
        sbc st_earned+1,x
        lda st_earned+2,y
        sbc st_earned+2,x
        lda st_earned+3,y
        sbc st_earned+3,x
        bvc :+
        eor #$80
:       bmi @snext
        lda st_earned,y                 ; equal and kills[b] <= kills[a]: too
        cmp st_earned,x
        bne @swap
        lda st_earned+1,y
        cmp st_earned+1,x
        bne @swap
        lda st_earned+2,y
        cmp st_earned+2,x
        bne @swap
        lda st_earned+3,y
        cmp st_earned+3,x
        bne @swap
        ldx so_j
        lda order,x
        tay
        lda pl17,y
        tay
        lda order-1,x
        tax
        lda pl17,x
        tax
        lda _g+PL_KILLS,x
        cmp _g+PL_KILLS,y
        bcs @snext
@swap:  ldx so_j
        lda order,x
        ldy order-1,x
        sta order-1,x
        tya
        sta order,x
        dec so_j
        jmp @sj
@snext: inc so_i
        jmp @si
@sorted:PRINT 4, 12, COL_LGREY, "round"
        PRINT 4, 27, COL_LGREY, "game"
        PRINT 5, 0, COL_WHITE, " player   kills gain    kills  gain"
        lda #0
        sta so_i
@row:   lda so_i
        cmp _g+G_NPLAYERS
        bcc :+
        rts
:       clc
        adc #7
        sta at_row
        lda #1
        sta at_col
        ldx so_i
        lda order,x
        sta so_j                        ; so_j = player
        jsr player_name
        ldx so_j                        ; colour: grey when dead
        lda pl17,x
        tax
        ldy #COL_LBLUE
        lda _g+PL_ALIVE,x
        bne :+
        ldy #COL_GREY
:       sty at_color
        lda #10                         ; kills this game (Player.kills)
        sta at_col
        lda _g+PL_KILLS,x
        ldx #0
        jsr put_n
        lda #16                         ; earned this round
        sta at_col
        lda so_j
        asl
        asl
        adc #<st_earned
        ldx #>st_earned
        bcc :+
        inx
:       jsr long_at
        ldy #0
        jsr num_core
        jsr put_buf
        lda #24                         ; kills (st_kills)
        sta at_col
        lda so_j
        asl
        tax
        lda st_kills,x
        pha
        lda st_kills+1,x
        tax
        pla
        jsr put_n
        lda #31                         ; gain this game
        sta at_col
        lda so_j
        asl
        asl
        adc #<st_gain
        ldx #>st_gain
        bcc :+
        inx
:       jsr long_at
        ldy #0
        jsr num_core
        jsr put_buf
        inc so_i
        jmp @row

; void stats_screen(void)
_stats_screen:
        jsr _text_screen
        PRINT 1, 1, COL_YELLOW, "statistics"
        jsr stats_table
        PRINT 24, 1, COL_LGREY, "fire: back"
back:   jsr _wait_release
:       jsr menu_input
        cmp #IN_FIRE
        bne :-
        lda #SFX_MENU_SELECT
        jmp _sfx_play

; unsigned char round_end_screen(void): 1 if the players want to go
; shopping. The winner gets a win; an all-AI demo goes on by itself.
_round_end_screen:
        lda #$FF
        sta re_win
        lda #1
        sta re_demo
        lda #0
        sta re_shop
        sta re_t
        ldx #0                          ; last = round >= rounds
        lda _g+G_ROUND
        cmp _g+G_ROUNDS
        bcc :+
        inx
:       stx re_last
        ldx #0
        ldy #0
@p:     cpy _g+G_NPLAYERS
        bcs @pd
        lda _g+PL_ALIVE,x
        beq :+
        sty re_win
:       lda _g+PL_AI,x
        bne :+
        lda #0
        sta re_demo
:       txa
        clc
        adc #PL_SIZE
        tax
        iny
        bne @p
@pd:    ldx re_win
        bmi :+
        lda pl17,x
        tax
        inc _g+PL_WINS,x
        lda #SFX_WIN
        jsr _sfx_play
:       lda #0                          ; can_shop = !last && !demo && !unlimited
        ldx re_last
        bne :+
        ldx re_demo
        bne :+
        ldx _g+G_UNLIMITED
        bne :+
        lda #1
:       sta re_can
        jsr _text_screen
        lda re_last
        beq :+
        PRINT 1, 1, COL_YELLOW, "game over"
        jmp :++
:       PRINT 1, 1, COL_YELLOW, "round over"
:       lda re_win
        bmi :+
        AT 1, 12, 0
        lda re_win
        jsr player_name
        PRINT 1, 21, COL_WHITE, "wins!"
        jmp :++
:       PRINT 1, 12, COL_WHITE, "everyone is gone."
:       jsr stats_table
        jsr _wait_release
@loop:  lda re_can
        beq @fire
        AT 22, 3, COL_WHITE             ; "next round" / "go shopping"
        ldx re_shop
        beq :+
        lda #COL_LBLUE
        sta at_color
:       jsr print_next
        AT 22, 20, COL_LBLUE
        ldx re_shop
        beq :+
        lda #COL_WHITE
        sta at_color
:       jsr print_shopping
        AT 22, 1, COL_YELLOW            ; the cursor
        jsr cursor_shop0
        AT 22, 18, COL_YELLOW
        jsr cursor_shop1
        jmp @input
@fire:  AT 22, 1, COL_WHITE
        lda re_last
        beq :+
        lda #<s_newgame
        ldx #>s_newgame
        bne :++
:       lda #<s_nextround
        ldx #>s_nextround
:       jsr put_s
@input: jsr _hw_wait_frame
        jsr _read_input
        cmp #IN_FIRE
        beq @fired
        cmp #IN_LEFT                    ; any direction toggles
        bcc :+
        cmp #IN_DOWN + 1
        bcs :+
        lda re_shop
        eor re_can
        sta re_shop
        lda #SFX_MENU_MOVE
        jsr _sfx_play
:       lda re_demo
        beq :+
        lda re_t
        cmp #251
        bcs @done                       ; t > 250
:       inc re_t
        bne :+
        dec re_t                        ; (no wrap: only the demo uses it)
:       jmp @loop
@fired: lda #SFX_MENU_SELECT
        jsr _sfx_play
@done:  lda re_shop
        ldx #0
        rts

print_next:
        lda #<s_next
        ldx #>s_next
        jmp put_s
print_shopping:
        lda #<s_goshop
        ldx #>s_goshop
        jmp put_s
cursor_shop0:                           ; ">" before "next round" unless shopping
        ldx re_shop
        jmp cursor
cursor_shop1:                           ; ">" before "go shopping" when shopping
        lda re_shop
        eor #1
        tax
cursor: lda #<s_gt
        ldy #>s_gt
        cpx #0
        beq :+
        lda #<s_space
        ldy #>s_space
:       sty tmp3
        ldx tmp3
        jmp put_s

        .segment "RODATA"
s_next:     .asciiz "next round"
s_goshop:   .asciiz "go shopping"
s_newgame:  .asciiz "fire: new game"
s_nextround:.asciiz "fire: next round"
        .segment "CODE"

; -------------------------------------------------------------------
; shop
; -------------------------------------------------------------------

; can the shopper order one more bundle of row A? cash left covers the
; price and the total stays within the maximum: C = 1 yes. Keeps A.
can_add:
        pha
        tay
        lda left                        ; left >= price (signed long)
        cmp price_lo,y
        lda left+1
        sbc price_md,y
        lda left+2
        sbc price_hi,y
        lda left+3
        sbc #0
        bvc :+
        eor #$80
:       bmi @no
        pla
        pha
        sta tmp1                        ; qty + order + bundle <= max
        ldx shopper
        jsr qty                         ; A/X (keeps tmp1)
        sta tmp2
        stx tmp3
        lda tmp1
        asl
        tay
        lda shop_ord,y
        clc
        adc tmp2
        sta tmp2
        lda shop_ord+1,y
        adc tmp3
        sta tmp3
        lda tmp1
        jsr bundle
        clc
        adc tmp2
        sta tmp2
        bcc :+
        inc tmp3
:       lda tmp1
        cmp #ROW_FUEL
        beq @fuel
        lda tmp3
        bne @no
        lda #99
        cmp tmp2
        pla
        rts
@fuel:  lda #<1000
        cmp tmp2
        lda #>1000
        sbc tmp3
        pla
        rts
@no:    pla
        clc
        rts

; list entry A of the shop: name, bundle, price, owned, order; rows the
; shopper cannot order are grey
shop_row:
        tax
        lda shop_rows,x
        sta sh_r
        lda at_color
        cmp #COL_LBLUE
        bne @c
        lda sh_r
        asl
        tax
        lda shop_ord,x
        ora shop_ord+1,x
        bne @c
        lda sh_r
        jsr can_add
        bcs @c
        lda #COL_GREY
        sta at_color
@c:     lda #1
        sta at_col
        lda sh_r
        jsr _row_name
        jsr put_s
        lda sh_r                        ; bundles: "x100"
        jsr bundle
        cmp #2
        bcc :+
        lda #6
        sta at_col
        lda #<s_x
        ldx #>s_x
        jsr put_s
        lda #7
        sta at_col
        lda sh_r
        jsr bundle
        ldx #0
        jsr put_n
:       lda #16                         ; price
        sta at_col
        lda sh_r
        jsr price_v
        jsr money
        lda #24                         ; owned
        sta at_col
        lda sh_r
        sta tmp1
        ldx shopper
        jsr qty
        jsr put_n
        lda sh_r                        ; ordered
        asl
        tax
        lda shop_ord,x
        ora shop_ord+1,x
        beq @r
        lda #30
        sta at_col
        lda #COL_YELLOW
        sta at_color
        lda #<s_plus
        ldx #>s_plus
        jsr put_s
        lda #31
        sta at_col
        lda sh_r
        asl
        tax
        lda shop_ord,x
        pha
        lda shop_ord+1,x
        tax
        pla
        jmp put_n
@r:     rts

; cash left line
shop_cash:
        AT 1, 1, COL_LBLUE
        ldy #39
        jsr fill
        PRINT 1, 1, COL_LBLUE, "cash left"
        AT 1, 11, COL_WHITE
        ldx #3
:       lda left,x
        sta num_v,x
        dex
        bpl :-
        jmp money

; shop for player A
shop_session:
        sta shopper
        lda #0
        sta sh_n
        sta sh_r
@fs:    lda sh_r                        ; the rows for sale
        jsr _row_for_sale
        tax
        beq :+
        ldx sh_n
        lda sh_r
        sta shop_rows,x
        inc sh_n
:       inc sh_r
        lda sh_r
        cmp #SHOP_ROWS
        bcc @fs
        lda #0                          ; nothing ordered
        ldx #SHOP_ROWS * 2 - 1
:       sta shop_ord,x
        dex
        bpl :-
        lda shopper                     ; left = cash
        asl
        asl
        tax
        ldy #0
:       lda st_cash,x
        sta left,y
        inx
        iny
        cpy #4
        bne :-
        lda shopper
        sta ttl_i
        lda #<s_shop
        ldx #>s_shop
        jsr title
        jsr shop_cash
        PRINT 2, 1, COL_WHITE, "item           price   owned order"
        PRINT 24, 1, COL_LGREY, "crsr/+-: order  fire: buy  stop: skip"
        lda #<shop_row
        sta list_fn
        lda #>shop_row
        sta list_fn+1
        lda sh_n
        jsr list_start
        jsr _wait_release
@in:    jsr menu_input
        jsr list_move
        bcs @in
        ldx list_sel
        lda shop_rows,x
        sta sh_r
        lda in_code
        cmp #IN_RIGHT
        beq @add
        cmp #IN_PLUS
        beq @add
        cmp #IN_LEFT
        beq @sub
        cmp #IN_MINUS
        beq @sub
        cmp #IN_FIRE
        jeq @buy
        cmp #IN_STOP
        bne @in
        lda #SFX_MENU_BACK
        jmp _sfx_play
@err:   lda #SFX_ERROR
        jsr _sfx_play
        jmp @in
@add:   lda sh_r                        ; one bundle more
        jsr can_add
        bcc @err
        jsr bundle
        sta tmp2
        lda sh_r
        asl
        tax
        lda shop_ord,x
        clc
        adc tmp2
        sta shop_ord,x
        bcc :+
        inc shop_ord+1,x
:       ldy sh_r                        ; left -= price
        lda left
        sec
        sbc price_lo,y
        sta left
        lda left+1
        sbc price_md,y
        sta left+1
        lda left+2
        sbc price_hi,y
        sta left+2
        lda left+3
        sbc #0
        sta left+3
        lda #SFX_BUY
        jsr _sfx_play
        jmp @changed
@sub:   lda sh_r                        ; one bundle less
        asl
        tax
        lda shop_ord,x
        ora shop_ord+1,x
        jeq @err
        lda sh_r
        jsr bundle
        sta tmp2
        lda sh_r
        asl
        tax
        lda shop_ord,x
        sec
        sbc tmp2
        sta shop_ord,x
        bcs :+
        dec shop_ord+1,x
:       ldy sh_r                        ; left += price
        lda left
        clc
        adc price_lo,y
        sta left
        lda left+1
        adc price_md,y
        sta left+1
        lda left+2
        adc price_hi,y
        sta left+2
        lda left+3
        adc #0
        sta left+3
        lda #SFX_MENU_BACK
        jsr _sfx_play
@changed:
        jsr shop_cash
        jsr list_draw                   ; what is affordable changed
        jmp @in
@buy:   lda #0                          ; add the order, pay
        sta sh_r
@br:    lda sh_r
        asl
        tax
        lda shop_ord,x
        sta tmp2
        lda shop_ord+1,x
        sta tmp3
        ora tmp2
        beq :+
        lda sh_r
        sta tmp1
        ldx shopper
        jsr add
:       inc sh_r
        lda sh_r
        cmp #SHOP_ROWS
        bcc @br
        lda shopper
        asl
        asl
        tax
        ldy #0
:       lda left,y
        sta st_cash,x
        inx
        iny
        cpy #4
        bne :-
        lda #SFX_MENU_SELECT
        jmp _sfx_play

; void shop_all(unsigned char humans): before a round (not in unlimited
; games or without money): the humans if they want to, then the AI
_shop_all:
        tax
        lda _g+G_UNLIMITED
        bne @r
        lda _g+G_CASH
        ora _g+G_CASH+1
        ora _g+G_CASH+2
        ora _g+G_CASH+3
        beq @r
        txa
        beq @ai
        lda #0
        sta sa_i
@h:     lda sa_i
        cmp _g+G_NPLAYERS
        bcs @ai
        tax
        lda pl17,x
        tax
        lda _g+PL_AI,x
        bne :+
        lda sa_i
        jsr shop_session
:       inc sa_i
        bne @h
@ai:    jsr _text_screen
        PRINT 12, 8, COL_LBLUE, "the ai players go shopping"
        lda #0
        sta sa_i
@a:     lda sa_i
        cmp _g+G_NPLAYERS
        bcs @r
        tax
        lda pl17,x
        tax
        lda _g+PL_AI,x
        beq :+
        lda sa_i
        jsr _ai_shop
:       inc sa_i
        bne @a
@r:     rts

; -------------------------------------------------------------------
; inventory
; -------------------------------------------------------------------

; the rows to show: weapons with ammo (not in auto defense), items owned
; or switched on, fuel (not in auto defense); not the auto defense item
; and the drones
inv_build:
        ldy #0                          ; Y = rows so far
        lda inv_def
        bne @items
        ldx inv_player
        lda _ammo_row,x
        tax
        lda #0
        sta ib_k
@w:     lda st_ammo,x
        beq :+
        lda ib_k
        sta inv_rows,y
        iny
:       inx
        inc ib_k
        lda ib_k
        cmp #NUM_WEAPONS
        bcc @w
@items: lda #0
        sta ib_k
@it:    lda ib_k
        cmp #ITEM_AUTODEFENSE
        beq @next
        ldx inv_player
        cmp #ITEM_FUEL
        bne @own
        lda inv_def
        bne @next
        txa
        asl
        tax
        lda st_fuel,x
        ora st_fuel+1,x
        beq @next
        bne @add
@own:   lda _item_row,x                 ; owned
        clc
        adc ib_k
        tax
        lda st_items,x
        bne @add
        ldx inv_player                  ; or a parachute / tracer switched on
        lda ib_k
        cmp #ITEM_PARACHUTE
        bne :+
        lda st_para,x
        bne @add
:       cmp #ITEM_TRACER
        bne @next
        lda st_tracer,x
        beq @next
@add:   lda ib_k
        clc
        adc #NUM_WEAPONS
        sta inv_rows,y
        iny
@next:  inc ib_k
        lda ib_k
        cmp #NUM_ITEMS_
        bcc @it
        sty list_n
        cpy list_sel                    ; keep the selection in the list
        beq :+
        bcs @r
:       dey
        bpl :+
        ldy #0
:       sty list_sel
@r:     rts
NUM_ITEMS_ = 9

; list entry A of the inventory: name, count, action
inv_row:
        tax
        lda inv_rows,x
        sta sh_r
        lda #1
        sta at_col
        lda sh_r
        jsr _row_name
        jsr put_s
        lda #17
        sta at_col
        lda sh_r
        bne :+
        lda #<s_inf                     ; missiles: unlimited
        ldx #>s_inf
        jsr put_s
        jmp @act
:       sta tmp1
        ldx inv_player
        jsr qty
        jsr put_n
@act:   lda #25                         ; the action, highlighted when selected
        sta at_col
        ldx #COL_CYAN
        lda at_color
        cmp #COL_WHITE
        bne :+
        ldx #COL_YELLOW
:       stx at_color
        ldx inv_player
        lda sh_r
        cmp #NUM_WEAPONS
        bcs @item
        ldy pl17,x                      ; weapon: "selected" / "select"
        cmp _g+PL_WEAPON,y
        beq :+
        lda #<s_select
        ldx #>s_select
        jmp put_s
:       lda #<s_selected
        ldx #>s_selected
        jmp put_s
@item:  sbc #NUM_WEAPONS                ; C = 1
        cmp #ITEM_INTERCEPTOR           ; drone: "online" / "launch"
        bne :+
        lda _dr_on,x
        beq @launch
        lda #<s_online
        ldx #>s_online
        jmp put_s
@launch:lda #<s_launch
        ldx #>s_launch
        jmp put_s
:       cmp #ITEM_PARACHUTE
        bne :+
        lda st_para,x
        jmp @onoff
:       cmp #ITEM_TRACER
        bne :+
        lda st_tracer,x
@onoff: beq @off
@on:    lda #<s_on
        ldx #>s_on
        jmp put_s
@off:   lda #<s_off
        ldx #>s_off
        jmp put_s
:       cmp #ITEM_BATTERY
        bne :+
        lda #<s_install
        ldx #>s_install
        jmp put_s
:       cmp #ITEM_FUEL
        bne :+
        lda #<s_drive
        ldx #>s_drive
        jmp put_s
:       clc                             ; shields: "on" when this one is active
        adc #1
        cmp st_shield,x
        beq @on
        lda #<s_activate
        ldx #>s_activate
        jmp put_s

; unsigned char inventory_screen(unsigned char i, unsigned char defense):
; in game (defense = 0) or the auto defense at round start (1); returns 1
; if the player chose to drive with fuel
_inventory_screen:
        sta inv_def
        jsr popa
        sta inv_player
inventory:
        sta ttl_i
        lda inv_def
        beq :+
        lda #<s_autodef
        ldx #>s_autodef
        bne :++
:       lda #<s_inv
        ldx #>s_inv
:       jsr title
        PRINT 1, 1, COL_LBLUE, "cash"
        AT 1, 6, COL_WHITE
        lda inv_player
        asl
        asl
        adc #<st_cash
        ldx #>st_cash
        bcc :+
        inx
:       jsr long_at
        jsr money
        lda inv_def
        beq :+
        PRINT 24, 1, COL_LGREY, "fire: use  stop: done"
        jmp :++
:       PRINT 24, 1, COL_LGREY, "fire: use/select  stop/i: back"
:       lda #<inv_row
        sta list_fn
        lda #>inv_row
        sta list_fn+1
        lda #0
        sta list_sel
        jsr inv_build
        lda list_n
        jsr list_start
        jsr _wait_release
@in:    jsr menu_input
        jsr list_move
        bcs @in
        lda in_code
        cmp #IN_STOP
        beq @back
        cmp #IN_ITEMS
        beq @back
        cmp #IN_FIRE
        bne @in
        lda list_n
        beq @in
        ldx list_sel
        lda inv_rows,x
        cmp #NUM_WEAPONS
        bcs @item
        ldx inv_player                  ; select a weapon
        ldy pl17,x
        sta _g+PL_WEAPON,y
        lda #SFX_WEAPON
        jsr _sfx_play
        jmp @redraw
@item:  cmp #ROW_FUEL
        bne :+
        lda #1                          ; drive
        ldx #0
        rts
:       sec                             ; use_item(i, item)
        sbc #NUM_WEAPONS
        pha
        lda inv_player
        jsr pusha
        pla
        jsr _use_item                   ; (it plays its own sound)
        tax
        bne @redraw
        lda #SFX_ERROR
        jsr _sfx_play
@redraw:jsr inv_build
        jsr list_draw
        jmp @in
@back:  lda #SFX_MENU_BACK
        jsr _sfx_play
        lda #0
        tax
        rts

; void auto_defense_phase(void): at round start the AI players switch on
; their best defence; humans with the item get the defensive part of the
; inventory
_auto_defense_phase:
        lda #0
        sta ad_i
@p:     lda ad_i
        cmp _g+G_NPLAYERS
        bcs @r
        jsr _can_auto_defend
        tax
        beq @next
        ldx ad_i
        lda pl17,x
        tay
        lda _g+PL_AI,y
        beq @human
        txa
        jsr _auto_defend_ai
        jmp @next
@human: lda _item_row,x                 ; uses up the item
        clc
        adc #ITEM_AUTODEFENSE
        tay
        lda st_items,y
        sec
        sbc #1
        sta st_items,y
        lda #1
        sta inv_def
        stx inv_player
        txa
        jsr inventory
@next:  inc ad_i
        bne @p
@r:     rts

; -------------------------------------------------------------------
; help and system menu
; -------------------------------------------------------------------

; void help_screen(void)
_help_screen:
        jsr _text_screen
        PRINT 1, 1, COL_YELLOW, "keys"
        AT 4, 2, COL_LBLUE
        lda #<help_text
        sta ptr3
        lda #>help_text
        sta ptr3+1
@line:  jsr put_p3
        ldy #0                          ; next line
:       lda (ptr3),y
        beq :+
        iny
        bne :-
:       iny
        tya
        clc
        adc ptr3
        sta ptr3
        bcc :+
        inc ptr3+1
:       inc at_row
        ldy #0
        lda (ptr3),y
        cmp #$FF
        bne @line
        PRINT 24, 1, COL_LGREY, "fire: back"
        jmp back

; list entry A of the system menu
sys_row:
        tax
        lda #2
        sta at_col
        lda sys_lo,x
        pha
        lda sys_hi,x
        tax
        pla
        jmp put_s

; unsigned char system_menu(void): SYS_CONTINUE, SYS_MASS_KILL or SYS_QUIT
_system_menu:
        jsr sys_title
        lda #<sys_row
        sta list_fn
        lda #>sys_row
        sta list_fn+1
        lda #5
        jsr list_start
        jsr _wait_release
@in:    jsr menu_input
        jsr list_move
        bcs @in
        lda in_code
        cmp #IN_STOP
        beq @stop
        cmp #IN_FIRE
        bne @in
        lda #SFX_MENU_SELECT
        jsr _sfx_play
        lda list_sel
        cmp #1
        bne :+
        jsr _stats_screen
        jmp @again
:       cmp #2
        bne :+
        jsr _help_screen
        jmp @again
:       cmp #3
        bne :+
        lda #SYS_MASS_KILL
        ldx #0
        rts
:       cmp #4
        bne @cont
        lda #SYS_QUIT
        ldx #0
        rts
@stop:  lda #SFX_MENU_BACK
        jsr _sfx_play
@cont:  lda #SYS_CONTINUE
        ldx #0
        rts
@again: jsr sys_title
        jsr list_draw
        jmp @in

sys_title:
        jsr _text_screen
        PRINT 1, 1, COL_YELLOW, "system menu"
        rts
