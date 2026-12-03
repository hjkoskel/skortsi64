;
; textout.s - text output to the screen RAM ($8400) and colour RAM ($D800)
;
; (Not "text.s": cl65 compiles text.c through a temporary text.s.)
;
; Assembly versions of the C text routines (called from text.c, main.c and
; the HUD). The C versions printed one character per loop pass through a
; helper call and made each digit with a 16-bit divide; a full HUD redraw
; took 3 frames.
;
;   void txt_put(row, col, const char *s, color)      PETSCII string
;   void txt_put_rev(row, col, const char *s, color)  the same, reversed
;   void txt_fill(row, col, n, color)                 n spaces
;   void txt_num(row, col, int v, color)              signed decimal number
;   void txt_long(row, col, long v, color)            the same for a long
;   void hud_draw(void)                               the 2-row game HUD
;   void hud_power(void), hud_angle(void)             one HUD number only
;
; cc65 calling convention (fastcall): the last argument (color) arrives in
; A, the others are on the C stack, last pushed at (sp),0: unsigned char
; arguments take 1 byte, pointers and ints 2 (low byte first). The callee
; removes them (incsp3 / incsp4 / incsp6).
;
; Text is clipped at the right edge of the screen row it starts on, like
; the C version (txt_fill is not clipped: the HUD fills both rows at once).
;
        .export _txt_put, _txt_put_rev, _txt_fill, _txt_num, _txt_long
        .export _hud_draw, _hud_power, _hud_angle
        .export put_at, cell_addr, int_to_v, num_core, num_buf, num_v   ; for ui.s
        .importzp sp, ptr1, ptr2, ptr3, tmp1, tmp2, tmp3, tmp4
        .import incsp3, incsp4, incsp6
        .import _g, _weapons, _player_colors, _ai_names   ; C data

SCREEN = $8400
CRAM   = $D800

; C colours (hw.h)
COL_WHITE  = 1
COL_YELLOW = 7
COL_LBLUE  = 14

; C struct layout, checked at compile time in text.c
PL_SIZE     = 17                ; sizeof(Player)
PL_ANGLE    = 8                 ; int
PL_POWER    = 10                ; int
PL_LIMIT    = 12                ; int power_limit
PL_WEAPON   = 14
PL_AI       = 16
G_ACTIVE    = 137               ; offsetof(Game, active)
G_WIND      = 138               ; signed char
G_ROUNDS    = 142
G_ROUND     = 143
G_MESSAGE   = 146               ; char[41]
WEAPON_SIZE = 5                 ; sizeof(Weapon), name pointer first

        .segment "BSS"

num_buf: .res 12                ; number text: "-2147483648" + terminator
num_v:   .res 4                 ; num_core: the value (32-bit, signed)
num_t:   .res 3                 ; num_core: trial subtraction
hud_p:   .res 1                 ; hud_draw: active player * PL_SIZE

        .segment "HICODE"       ; runs at $E000 (see src/hicopy.s)

; ---------------------------------------------------------------------
; cell_addr: ptr1 = SCREEN + row * 40 + col, ptr2 = the same in colour RAM.
; In: A = row (0..24), X = col. Uses Y and tmp4.
;   row * 40 = row * 8 + row * 32; row * 8 fits a byte (row < 32).
cell_addr:
        asl
        asl
        asl                     ; A = row * 8, carry clear
        sta tmp4                ; keep row * 8
        ldy #0
        sty ptr1+1
        asl                     ; row * 16 ...
        rol ptr1+1
        asl                     ; ... row * 32 (high byte in ptr1+1)
        rol ptr1+1              ; carry clear again (ptr1+1 < $80)
        adc tmp4                ; + row * 8
        bcc :+
        inc ptr1+1
        clc
:       stx tmp4
        adc tmp4                ; + col
        sta ptr1
        sta ptr2
        lda ptr1+1
        adc #>SCREEN            ; carry from the low byte; no carry out
        sta ptr1+1
        adc #>CRAM - >SCREEN    ; colour RAM: same offset, page $D8
        sta ptr2+1
        rts

; ---------------------------------------------------------------------
; void txt_put_rev(row, col, s, color)
_txt_put_rev:
        ldx #$80                ; reverse: screen code bit 7
        bne put                 ; always

; void txt_put(row, col, s, color)
_txt_put:
        ldx #0

; put: A = color, X = $00 or $80 (reverse), arguments on the C stack:
; (sp),0-1 = s, (sp),2 = col, (sp),3 = row
put:
        sta tmp1                ; tmp1 = colour
        stx tmp2                ; tmp2 = reverse bit
        ldy #0
        lda (sp),y
        sta ptr3
        iny
        lda (sp),y
        sta ptr3+1              ; ptr3 = s
        iny
        lda (sp),y
        tax                     ; X = col
        iny
        lda (sp),y              ; A = row
        jsr put_at
        jmp incsp4

; put_at: the string at ptr3 at row A, col X, colour tmp1, reverse tmp2,
; clipped at the end of the row
put_at:
        pha
        stx tmp3
        lda #40
        sec
        sbc tmp3                ; characters left on the row: 40 - col,
        bcs :+                  ; none when col > 40
        lda #0
:       sta tmp3
        pla
        jsr cell_addr

; put_core: write the string at ptr3 to ptr1 (screen) / ptr2 (colour RAM),
; at most tmp3 characters, colour tmp1, reverse bit tmp2
put_core:
        ldy #0
@loop:  cpy tmp3
        bcs @done               ; right edge of the row
        lda (ptr3),y
        beq @done               ; end of the string

        ; PETSCII -> screen code: $40-$5F (lower case letters) and $C0-$DF
        ; (upper case) become $00-$1F, $20-$3F (digits, punctuation) stay,
        ; anything else becomes a space
        cmp #$20
        bcc @space
        cmp #$40
        bcc @code               ; $20-$3F
        cmp #$60
        bcc @letter             ; $40-$5F
        cmp #$C0
        bcc @space
        cmp #$E0
        bcs @space
@letter:
        and #$1F
        bpl @code               ; always
@space: lda #$20
@code:  ora tmp2                ; reverse
        sta (ptr1),y
        lda tmp1
        sta (ptr2),y
        iny
        bne @loop               ; always (strings are shorter than 256)
@done:  rts

; ---------------------------------------------------------------------
; void txt_fill(row, col, n, color): n spaces in the colour
; (sp),0 = n, (sp),1 = col, (sp),2 = row
_txt_fill:
        sta tmp1
        ldy #1
        lda (sp),y
        tax                     ; X = col
        iny
        lda (sp),y              ; A = row
        jsr cell_addr
        ldy #0
        lda (sp),y
        tay                     ; Y = n
        beq @done
@loop:  dey
        lda #$20
        sta (ptr1),y
        lda tmp1
        sta (ptr2),y
        tya
        bne @loop
@done:  jmp incsp3

; ---------------------------------------------------------------------
; void txt_num(row, col, int v, color)
; (sp),0-1 = v, (sp),2 = col, (sp),3 = row: the same layout as txt_put,
; so the number is written to num_buf, its address replaces v on the
; stack, and txt_put prints it.
_txt_num:
        pha                     ; colour
        ldy #1
        lda (sp),y
        tax
        dey
        lda (sp),y
        jsr int_to_v
        ldy #POW_INT
        jsr num_core
        ldy #0                  ; s = num_buf for txt_put
        lda #<num_buf
        sta (sp),y
        iny
        lda #>num_buf
        sta (sp),y
        pla                     ; colour
        ldx #0                  ; not reversed
        jmp put

; void txt_long(row, col, long v, color)
; (sp),0-3 = v, (sp),4 = col, (sp),5 = row
_txt_long:
        pha                     ; colour (num_core uses tmp1)
        ldy #3
:       lda (sp),y
        sta num_v,y
        dey
        bpl :-
        ldy #0
        jsr num_core
        lda #<num_buf
        sta ptr3
        lda #>num_buf
        sta ptr3+1
        pla
        sta tmp1
        lda #0
        sta tmp2                ; not reversed
        ldy #4
        lda (sp),y
        tax                     ; col
        iny
        lda (sp),y              ; row
        jsr put_at
        jmp incsp6

; int_to_v: num_v = the int X:A, sign-extended
int_to_v:
        sta num_v
        stx num_v+1
        txa
        and #$80                ; sign bit ...
        beq :+
        lda #$FF                ; ... to $FF or $00
:       sta num_v+2
        sta num_v+3
        rts

; num_core: the signed 32-bit number num_v as text in num_buf.
; In: Y = first power of ten to try (0 for longs, POW_INT for ints).
; Digits by repeated subtraction of each power (at most 9 times),
; leading zeros skipped; what is left is the ones digit.
; Uses A, X, Y, tmp1, tmp2.
pow0:   .byte <1000000000, <100000000, <10000000, <1000000, <100000
        .byte <10000, <1000, <100, <10
pow1:   .byte >1000000000, >100000000, >10000000, >1000000, >100000
        .byte >10000, >1000, >100, >10
pow2:   .byte ^1000000000, ^100000000, ^10000000, ^1000000, ^100000
        .byte ^10000, ^1000, ^100, ^10
pow3:   .byte 1000000000 >> 24, 100000000 >> 24, 10000000 >> 24, 1000000 >> 24, 100000 >> 24
        .byte 0, 0, 0, 0
POW_INT = 5                     ; ints are < 100000: start at 10000
POWERS  = 9

num_core:
        ldx #0                  ; X = next position in num_buf
        stx tmp2                ; tmp2 = 0 while no digit is written
        lda num_v+3             ; v >= 0?
        bpl @pow
        lda #'-'
        sta num_buf
        inx
        sec                     ; v = -v
        lda #0
        sbc num_v
        sta num_v
        lda #0
        sbc num_v+1
        sta num_v+1
        lda #0
        sbc num_v+2
        sta num_v+2
        lda #0
        sbc num_v+3
        sta num_v+3

@pow:   lda #'0'
        sta tmp1                ; tmp1 = digit character
@sub:   sec                     ; v - power, kept only if it does not borrow
        lda num_v
        sbc pow0,y
        sta num_t
        lda num_v+1
        sbc pow1,y
        sta num_t+1
        lda num_v+2
        sbc pow2,y
        sta num_t+2
        lda num_v+3
        sbc pow3,y
        bcc @digit
        sta num_v+3
        lda num_t
        sta num_v
        lda num_t+1
        sta num_v+1
        lda num_t+2
        sta num_v+2
        inc tmp1
        bne @sub                ; always
@digit: lda tmp1
        cmp #'0'
        bne @store
        lda tmp2                ; a leading zero: skip it
        beq @next
        lda tmp1
@store: sta num_buf,x
        inx
        sta tmp2                ; digits started
@next:  iny
        cpy #POWERS
        bne @pow
        lda num_v               ; ones, 0..9
        ora #'0'
        sta num_buf,x
        lda #0
        sta num_buf+1,x         ; terminator
        rts

; =====================================================================
; The game HUD: text rows 0 and 1, 80 cells, so a cell is one byte
; "pos" = row * 40 + col, and ptr1 / ptr2 are $8400 + pos / $D800 + pos.
;
;   row 0: name [n]  weapon      p power /limit a angle
;   row 1: message                       <w   r round/rounds
;          (player name in the player's colour, numbers for human players)

; hud_at: X = pos; ptr1 / ptr2 at the cell, tmp3 = cells to the row's end
hud_at:
        stx ptr1
        stx ptr2
        lda #>SCREEN
        sta ptr1+1
        lda #>CRAM
        sta ptr2+1
        stx tmp3
        lda #40                 ; end of row 0 ...
        cpx #40
        bcc :+
        lda #80                 ; ... or of row 1
:       sec
        sbc tmp3
        sta tmp3
        rts

; hud_str: the string at ptr3 at pos X in colour A
hud_str:
        sta tmp1
        lda #0
        sta tmp2                ; not reversed
        jsr hud_at
        jmp put_core

; hud_num: the number in num_v at pos X in colour A
hud_num:
        pha
        txa
        pha
        ldy #POW_INT
        jsr num_core
        lda #<num_buf
        sta ptr3
        lda #>num_buf
        sta ptr3+1
        pla
        tax
        pla
        jmp hud_str

; hud_int: the int at _g + Y (a Player field: Y = hud_p + offset) at pos X
; in colour A
hud_int:
        pha
        txa
        pha
        lda _g,y
        ldx _g+1,y
        jsr int_to_v
        pla
        tax
        pla
        jmp hud_num

; hud_byte: the unsigned byte A at pos X in colour COL_LBLUE / Y
hud_byte:
        sta num_v
        lda #0
        sta num_v+1
        sta num_v+2
        sta num_v+3
        tya
        jmp hud_num

; one character as a screen code, straight into the cell
.macro  hud_char pos, code, color
        lda #code
        sta SCREEN+pos
        lda #color
        sta CRAM+pos
.endmacro

; set Y to the current player's field
.macro  player_field off
        lda hud_p
        clc
        adc #off
        tay
.endmacro

_hud_draw:
        ldx #79                 ; both rows: spaces in light blue
@clear: lda #$20
        sta SCREEN,x
        lda #COL_LBLUE
        sta CRAM,x
        dex
        bpl @clear

        lda _g+G_ACTIVE         ; hud_p = active * 17 (< 128)
        asl
        asl
        asl
        asl
        adc _g+G_ACTIVE         ; carry clear: active * 16 < 128
        sta hud_p

        ; name in the player's colour: ai_names[ai], then the player
        ; number (active + 1) for a human player
        tax
        lda _g+PL_AI,x
        asl
        tay
        lda _ai_names,y
        sta ptr3
        lda _ai_names+1,y
        sta ptr3+1
        ldy _g+G_ACTIVE
        lda _player_colors,y
        ldx #0
        jsr hud_str
        ldx hud_p
        lda _g+PL_AI,x
        bne @weapon
        ldx _g+G_ACTIVE
        ldy _player_colors,x
        inx
        txa
        ldx #7
        jsr hud_byte

@weapon:                        ; weapons[weapon].name at col 9
        ldx hud_p
        lda _g+PL_WEAPON,x
        asl
        asl
        adc _g+PL_WEAPON,x      ; * 5 (carry clear: weapon * 4 < 128)
        tay
        lda _weapons,y
        sta ptr3
        lda _weapons+1,y
        sta ptr3+1
        lda #COL_WHITE
        ldx #9
        jsr hud_str

        hud_char 21, $10, COL_LBLUE     ; "p"
        player_field PL_POWER
        lda #COL_WHITE
        ldx #22
        jsr hud_int
        hud_char 27, $2F, COL_LBLUE     ; "/"
        player_field PL_LIMIT
        lda #COL_LBLUE
        ldx #28
        jsr hud_int
        hud_char 33, $01, COL_LBLUE     ; "a"
        player_field PL_ANGLE
        lda #COL_WHITE
        ldx #34
        jsr hud_int

        lda #<(_g+G_MESSAGE)    ; message: row 1
        sta ptr3
        lda #>(_g+G_MESSAGE)
        sta ptr3+1
        lda #COL_WHITE
        ldx #40
        jsr hud_str

        lda _g+G_WIND           ; wind: arrow and strength, none at 0
        beq @round
        bpl @east
        eor #$FF                ; -wind
        clc
        adc #1
        ldx #$3C                ; "<"
        bne @wind               ; always
@east:  ldx #$3E                ; ">"
@wind:  stx SCREEN+69
        ldy #COL_YELLOW
        sty CRAM+69
        ldx #70
        jsr hud_byte

@round: hud_char 73, $12, COL_LBLUE     ; "r"
        lda _g+G_ROUND
        ldy #COL_LBLUE
        ldx #74
        jsr hud_byte
        hud_char 76, $2F, COL_LBLUE     ; "/"
        lda _g+G_ROUNDS
        ldy #COL_LBLUE
        ldx #77
        jmp hud_byte

; hud_power / hud_angle: only that number, for keys held down
_hud_power:
        ldx #22                 ; cols 22-26
        ldy #5
        lda #PL_POWER
        bne hud_field           ; always

_hud_angle:
        ldx #34                 ; cols 34-36
        ldy #3
        lda #PL_ANGLE

; hud_field: clear Y cells at pos X, then print the current player's int
; field A there in white
hud_field:
        sta tmp1
        lda _g+G_ACTIVE         ; Y = active * 17 + field
        asl
        asl
        asl
        asl
        adc _g+G_ACTIVE
        adc tmp1                ; carry clear: < 256
        pha
        txa
        pha
@clr:   lda #$20                ; Y spaces from X on (row 0)
        sta SCREEN,x
        lda #COL_WHITE
        sta CRAM,x
        inx
        dey
        bne @clr
        pla
        tax
        pla
        tay
        lda #COL_WHITE
        jmp hud_int
