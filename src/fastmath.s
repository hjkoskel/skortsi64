;
; fastmath.s - integer math in assembly for the shot physics and the AI
;
; cc65 does 32-bit ("long") math through general runtime routines that
; work on the C stack; these routines do only the widths that are needed
; (16 x 16 -> 32 multiply, 24 / 8 divide), on zero page variables.
;
;   umul16      p = ma * mb                       (internal)
;   udiv24      d = d / A, remainder in A         (internal)
;   isqrt32     unsigned int isqrt32(unsigned long v)
;   launch      void launch(int power, int angle)  -> ln_vx, ln_dy
;   land_x      int land_x(int power)              AI landing point
;   rnd         unsigned int rnd(void)             16-bit xorshift
;   rnd_n       unsigned char rnd_n(unsigned char n)  0 .. n-1
;   fill_ellipse  void fill_ellipse(int cx, int cy, int a, int b, unsigned char v)
;
; Conventions (cc65): the last argument of a C function arrives in A/X
; (a long in A/X + sreg), earlier ones on the C stack (popax). Results go
; back in A/X. Routines may change A, X, Y and the zero page below.
;

        .export _isqrt32, _launch, _ln_vx, _ln_dy
        .export _land_x, _lx_angle, _lx_x0, _lx_h
        .export _rnd, _rnd_n, _fill_ellipse
        .export mul8                            ; for weapons.s
        .exportzp ma, mb, p, d
        .export umul16, udiv24                  ; for shot.s
        .import _circ_tab                       ; data64.c: quarter circle
        .import _bm_lspan                       ; bitmap.s: logical span
        .importzp _bm_v, _bm_ly, _bm_lx1, _bm_lx2
        .import _rnd_state                      ; math.c, seeded by rnd_seed()

        .import _isin, _icos                    ; math.c
        .import _shot_wind                      ; shot.c, int
        .import popax, pushax                   ; cc65 runtime: C stack
        .importzp sreg                          ; cc65 runtime: high word of a long

G_TICK  = 40                                    ; gravity per tick (weapons.h)
NO_LAND = $8AD0                                 ; -30000, as in ai.c

        .segment "ZEROPAGE"

ma:     .res 2          ; umul16: multiplicand
mb:     .res 2          ; umul16: multiplier (destroyed)
p:      .res 4          ; umul16: 32-bit product
d:      .res 3          ; udiv24: dividend in, quotient out
dv:     .res 1          ; udiv24: divisor
sn:     .res 1          ; sign flag (bit 7) of the value being scaled
n:      .res 4          ; isqrt32: input (destroyed)
root:   .res 2          ; isqrt32: result
rem:    .res 3          ; isqrt32: remainder
t:      .res 3          ; isqrt32: trial value 2 * root + 1

        .segment "BSS"

_ln_vx:     .res 2      ; launch result: x speed per tick (1/256 px)
_ln_dy:     .res 2      ; launch result: first y step (1/256 px)
_lx_angle:  .res 2      ; land_x inputs, set by ai.c once per angle:
_lx_x0:     .res 2      ;   turret tip x
_lx_h:      .res 2      ;   turret tip y minus target y
pw:         .res 2      ; launch: power
ang:        .res 2      ; launch: angle
bb:         .res 2      ; land_x: b = dy - G/2
ecx:        .res 2      ; fill_ellipse: centre
ecy:        .res 2
ea:         .res 1      ; fill_ellipse: half width (halved when > 255)
ebig:       .res 1      ;   nonzero when it was halved
eb:         .res 1      ; fill_ellipse: half height
estep:      .res 2      ; fill_ellipse: table step per row (8.8 fixed point)
etf:        .res 2      ; fill_ellipse: table position (8.8)
edy:        .res 1      ; fill_ellipse: row offset from the centre

        .segment "CODE"

; ---------------------------------------------------------------------
; umul16: p = ma * mb, unsigned 16 x 16 -> 32 bits. Changes mb, X, Y.
;
; Shift-and-add: for each of the 16 multiplier bits (lowest first) the
; multiplicand is added to the top half of the product if the bit is 1,
; then the whole 33-bit product (carry + p) is shifted right one bit.
; After 16 rounds the low half has been shifted in from the top.
;
; Fast path: when the multiplier fits 8 bits (mb+1 = 0), only 8 rounds
; are needed; the product then sits one byte too high (p+1..p+3) and is
; moved down a byte. Callers put the smaller factor in mb.
; ---------------------------------------------------------------------
umul16:
        lda #0
        sta p+2
        sta p+3
        tay                             ; Y = 0: 16-bit multiplier
        ldx #16
        lda mb+1
        bne @loop
        iny                             ; Y = 1: 8-bit multiplier
        ldx #8
@loop:  lsr mb+1                        ; next multiplier bit into carry
        ror mb
        bcc @shift                      ; bit 0: nothing to add (carry = 0)
        lda p+2                         ; bit 1: top half += multiplicand
        clc
        adc ma
        sta p+2
        lda p+3
        adc ma+1
        sta p+3                         ; carry = bit 32 of the sum
@shift: ror p+3                         ; product >>= 1, carry in at the top
        ror p+2
        ror p+1
        ror p
        dex
        bne @loop
        dey
        bne @done                       ; 16 rounds: product is in place
        lda p+1                         ; 8 rounds: p = p >> 8
        sta p
        lda p+2
        sta p+1
        lda p+3
        sta p+2
        sty p+3                         ; Y = 0
@done:  rts

; ---------------------------------------------------------------------
; udiv24: d = d / A (24-bit / 8-bit), remainder returned in A.
;
; Long division, one quotient bit per round: shift the dividend left into
; the remainder (A); when the remainder reaches the divisor, subtract it
; and set the new low quotient bit (the bit freed by the shift).
; A zero top byte is skipped: the dividend moves up a byte and 16 rounds
; are enough (the leading zero bits would only give zero quotient bits).
; ---------------------------------------------------------------------
udiv24:
        sta dv
        ldx #24
        lda d+2
        bne @go
        lda d+1                         ; d <<= 8
        sta d+2
        lda d
        sta d+1
        lda #0
        sta d
        ldx #16
@go:    lda #0                          ; remainder
@loop:  asl d                           ; dividend << 1, top bit into A
        rol d+1
        rol d+2
        rol a
        bcs @sub                        ; 9-bit remainder: surely >= divisor
        cmp dv
        bcc @next                       ; remainder < divisor: quotient bit 0
@sub:   sbc dv                          ; carry is set here
        inc d                           ; quotient bit 1
@next:  dex
        bne @loop
        rts

; ---------------------------------------------------------------------
; unsigned int isqrt32(unsigned long v): floor(sqrt(v)).
;
; Digit-by-digit square root, two input bits per result bit:
;     rem = rem * 4 + top two bits of v;  v <<= 2
;     root = root * 2
;     if rem >= 2 * root + 1:  rem -= 2 * root + 1;  root += 1
; After 16 rounds root is the result. rem stays below 2^19 (3 bytes).
; In: A/X = low word, sreg = high word. Out: A/X.
; ---------------------------------------------------------------------
_isqrt32:
        sta n
        stx n+1
        lda sreg
        sta n+2
        lda sreg+1
        sta n+3
        lda #0
        sta root
        sta root+1
        sta rem
        sta rem+1
        sta rem+2
        ldy #16                         ; rounds (two input bits each)
@skip:  lda n+3                         ; skip zero top bytes: 4 rounds each,
        bne @loop                       ; they would leave root = rem = 0
        lda n+2
        sta n+3
        lda n+1
        sta n+2
        lda n
        sta n+1
        lda #0
        sta n
        tya
        sec
        sbc #4
        tay
        bne @skip
        beq @ret                        ; v = 0: root = 0
@loop:  ldx #2                          ; two bits from v into rem
@bits:  asl n
        rol n+1
        rol n+2
        rol n+3
        rol rem
        rol rem+1
        rol rem+2
        dex
        bne @bits
        asl root                        ; root *= 2
        rol root+1
        lda root                        ; t = 2 * root + 1 (17 bits)
        asl
        ora #1
        sta t
        lda root+1
        rol
        sta t+1
        lda #0
        rol
        sta t+2
        lda rem                         ; rem >= t ?  (compare = subtract,
        cmp t                           ;  keep only the carry)
        lda rem+1
        sbc t+1
        lda rem+2
        sbc t+2
        bcc @next
        lda rem                         ; rem -= t
        sbc t                           ; carry is set
        sta rem
        lda rem+1
        sbc t+1
        sta rem+1
        lda rem+2
        sbc t+2
        sta rem+2
        inc root                        ; root += 1 (bit 0 was 0)
@next:  dey
        bne @loop
@ret:   lda root
        ldx root+1
        rts

; ---------------------------------------------------------------------
; scale: A/X = trunc(pw * v / 100) for v = A/X, -255..255, pw >= 0.
; Like C's long division the result is rounded toward zero, so the
; magnitude is scaled and the sign put back afterwards.
; ---------------------------------------------------------------------
scale:
        stx sn                          ; bit 7 = sign of v
        cpx #$80
        bcc :+
        eor #$FF                        ; v < 0: |v| = -v (fits one byte)
        adc #0                          ; carry is set: +1
:       sta mb
        lda #0
        sta mb+1
        lda pw
        sta ma
        lda pw+1
        sta ma+1
        jsr umul16                      ; p = pw * |v|  (< 2^24)
        lda p
        sta d
        lda p+1
        sta d+1
        lda p+2
        sta d+2
        lda #100
        jsr udiv24                      ; d = p / 100
        lda d
        ldx d+1
        bit sn
        bpl :+
        jmp negax                       ; negative v: negate the result
:       rts

; A/X = -A/X
negax:
        eor #$FF
        clc
        adc #1
        pha
        txa
        eor #$FF
        adc #0
        tax
        pla
        rts

; ---------------------------------------------------------------------
; void launch(int power, int angle): launch velocity of a shot
;     ln_vx = power * cos(angle) / 100
;     ln_dy = -(power * sin(angle) / 100) + G_TICK / 2
; (the same as the C version it replaces, see C64PORTPLAN.md 5.2).
; In: A/X = angle, power on the C stack.
; ---------------------------------------------------------------------
_launch:
        sta ang
        stx ang+1
        jsr popax                       ; power
        sta pw
        stx pw+1
        lda ang
        ldx ang+1
        jsr _icos                       ; A/X = cos * 256
        jsr scale
        sta _ln_vx
        stx _ln_vx+1
        lda ang
        ldx ang+1
        jsr _isin                       ; A/X = sin * 256
        jsr scale
        jsr negax                       ; -(...)
        clc
        adc #G_TICK / 2
        sta _ln_dy
        txa
        adc #0
        sta _ln_dy+1
        rts

; ---------------------------------------------------------------------
; int land_x(int power): where a shot comes down at the target's height.
;
; The tick physics has a closed form: after k ticks the shot has fallen
; y(k) = y0 + k*dy + G*k*(k-1)/2 (in 1/256 px). Solving y(k) = target y
; for the falling root:
;     b    = dy - G/2
;     disc = b*b - 2*G*((y0 - ty) * 256)  =  b*b - h * 20480
;     k    = (sqrt(disc) - b) / G
;     x    = x0 + (k * (vx + wind)) >> 8
; Returns NO_LAND when the shot never gets down to that height.
; Inputs: A/X = power; lx_angle, lx_x0, lx_h (= y0 - ty) set by ai.c.
; ---------------------------------------------------------------------
_land_x:
        jsr pushax                      ; launch(power, lx_angle)
        lda _lx_angle
        ldx _lx_angle+1
        jsr _launch

        ; b = dy - G/2
        lda _ln_dy
        sec
        sbc #G_TICK / 2
        sta bb
        lda _ln_dy+1
        sbc #0
        sta bb+1

        ; p = |b| * |b| = b * b
        ldx bb+1
        lda bb
        cpx #$80
        bcc :+
        jsr negax
:       sta ma
        stx ma+1
        sta mb
        stx mb+1
        jsr umul16
        lda p                           ; keep b*b in n (isqrt input)
        sta n
        lda p+1
        sta n+1
        lda p+2
        sta n+2
        lda p+3
        sta n+3

        ; p = |h| * 20480  (2 * G * 256)
        ldx _lx_h+1
        lda _lx_h
        stx sn                          ; sign of h
        cpx #$80
        bcc :+
        jsr negax
:       sta mb                          ; |h| < 256: the 8-bit factor
        stx mb+1
        lda #<20480
        sta ma
        lda #>20480
        sta ma+1
        jsr umul16

        ; disc = b*b - h*20480: subtract if h >= 0, add if h < 0
        bit sn
        bmi @add
        lda n
        sec
        sbc p
        sta n
        lda n+1
        sbc p+1
        sta n+1
        lda n+2
        sbc p+2
        sta n+2
        lda n+3
        sbc p+3
        sta n+3
        bcs @sqrt                       ; no borrow: disc >= 0
        jmp @noland                     ; disc < 0
@add:   lda n                           ; (no overflow: both < 2^24)
        clc
        adc p
        sta n
        lda n+1
        adc p+1
        sta n+1
        lda n+2
        adc p+2
        sta n+2
        lda n+3
        adc p+3
        sta n+3

@sqrt:  lda n                           ; s = isqrt32(disc)
        ldx n+1
        ldy n+2
        sty sreg
        ldy n+3
        sty sreg+1
        jsr _isqrt32

        ; t = s - b; fewer than G means k <= 0: no landing
        sec
        sbc bb
        sta d
        txa
        sbc bb+1
        sta d+1
        bmi @noland                     ; t < 0
        bne @div                        ; t >= 256
        lda d
        cmp #G_TICK
        bcc @noland                     ; t < G
@div:   lda #0
        sta d+2
        lda #G_TICK
        jsr udiv24                      ; d = k = t / G (16 bits)

        ; p = k * |vx + wind|  (k, usually < 256, is the multiplier)
        lda d
        sta mb
        lda d+1
        sta mb+1
        lda _ln_vx
        clc
        adc _shot_wind
        tay
        lda _ln_vx+1
        adc _shot_wind+1
        tax
        tya
        stx sn                          ; sign of the speed
        cpx #$80
        bcc :+
        jsr negax
:       sta ma
        stx ma+1
        jsr umul16
        bit sn                          ; negative speed: negate the product
        bpl @pos
        sec                             ; p = 0 - p (only bytes 1..2 are
        lda #0                          ;  used, but the borrow comes up
        sbc p                           ;  from byte 0)
        lda #0
        sbc p+1
        sta p+1
        lda #0
        sbc p+2
        sta p+2

        ; x = x0 + (p >> 8): bytes 1..2 of p are the arithmetic shift
@pos:   lda p+1
        clc
        adc _lx_x0
        tay
        lda p+2
        adc _lx_x0+1
        tax
        tya
        rts

@noland:
        lda #<NO_LAND
        ldx #>NO_LAND
        rts

; ---------------------------------------------------------------------
; unsigned int rnd(void): 16-bit xorshift (7, 9, 8)
;     s ^= s << 7;  s ^= s >> 9;  s ^= s << 8
; Shifts by 7 and 9 are done as one-bit shifts plus moving whole bytes:
;     s << 7: high byte = s >> 1 (low byte),  low byte = bit 0 of s << 7
;     s >> 9: low byte = high byte >> 1
;     s << 8: high byte = low byte
; Out: A/X = new state.
; ---------------------------------------------------------------------
_rnd:
        lda _rnd_state+1                ; s ^= s << 7
        lsr                             ; C = bit 8
        lda _rnd_state
        ror                             ; A = bits 8..1, C = bit 0
        eor _rnd_state+1
        sta _rnd_state+1
        lda #0
        ror                             ; A = bit 0 in bit 7
        eor _rnd_state
        sta _rnd_state
        lda _rnd_state+1                ; s ^= s >> 9
        lsr
        eor _rnd_state
        sta _rnd_state
        eor _rnd_state+1                ; s ^= s << 8
        sta _rnd_state+1
        tax
        lda _rnd_state
        rts

; ---------------------------------------------------------------------
; mul8: A * mb, unsigned 8 x 8 -> 16 bits: high byte in A, low in ma.
; The multiplier bits come out of ma (lowest first); the partial product
; shifts right through A (high byte) and into ma (low byte).
; ---------------------------------------------------------------------
mul8:
        sta ma
        lda #0
        ldx #8
        lsr ma                          ; first multiplier bit
@loop:  bcc :+
        clc
        adc mb                          ; add the multiplicand
:       ror                             ; product >> 1 (carry from the add)
        ror ma                          ; low byte, next multiplier bit out
        dex
        bne @loop
        rts

; ---------------------------------------------------------------------
; unsigned char rnd_n(unsigned char n): random 0 .. n-1 (0 for n = 0),
;     ((rnd() & 255) * n) >> 8   = high byte of an 8 x 8 multiply
; ---------------------------------------------------------------------
_rnd_n:
        tax
        beq @zero                       ; n = 0: no random number used
        sta mb
        jsr _rnd                        ; A = low byte
        jsr mul8
        ldx #0
        rts
@zero:  lda #0
        rts

; ---------------------------------------------------------------------
; void fill_ellipse(int cx, int cy, int a, int b, unsigned char v)
;
; Fill an ellipse (half width a, half height b) with pixel value v, as
; spans of two rows (cy - dy and cy + dy) for dy = 0 .. b. The span half
; width comes from the quarter-circle table, stepped in 8.8 fixed point:
;     step = 16384 / b              (64 table entries over b rows)
;     q    = circ_tab[min(tf >> 8, 64)],  tf = dy * step
;     span = a * q >> 8   (a > 255: (a / 2) * q >> 7, up to 9 bits)
; In: A = v; b, a, cy, cx on the C stack. Needs b <= 255, a <= 511.
; ---------------------------------------------------------------------
_fill_ellipse:
        sta _bm_v
        jsr popax                       ; b
        sta eb
        jsr popax                       ; a
        stx ebig                        ; a > 255: use a / 2
        cpx #0
        beq :+
        sta ea
        txa
        lsr                             ; a >> 1 (9-bit value)
        lda ea
        ror
:       sta ea
        jsr popax                       ; cy
        sta ecy
        stx ecy+1
        jsr popax                       ; cx
        sta ecx
        stx ecx+1
        lda #0                          ; step = 16384 / b
        sta d
        sta d+2
        sta etf                         ; (tf = 0)
        sta etf+1
        sta edy                         ; (dy = 0)
        lda #>16384
        sta d+1
        lda eb
        jsr udiv24
        lda d
        sta estep
        lda d+1
        sta estep+1

@row:   ldx etf+1                       ; q = circ_tab[min(tf >> 8, 64)]
        cpx #65
        bcc :+
        ldx #64
:       lda _circ_tab,x
        sta mb
        lda ea
        jsr mul8                        ; A:ma = a * q
        ldx #0
        ldy ebig
        beq :+
        asl ma                          ; big: (A:ma) >> 7 = (A:ma << 1) >> 8
        rol
        bcc :+
        inx                             ; 9th bit
:       sta mb                          ; span = X:A (kept in mb, mb+1)
        stx mb+1
        lda ecx                         ; lx1 = cx - span
        sec
        sbc mb
        sta _bm_lx1
        lda ecx+1
        sbc mb+1
        sta _bm_lx1+1
        lda ecx                         ; lx2 = cx + span
        clc
        adc mb
        sta _bm_lx2
        lda ecx+1
        adc mb+1
        sta _bm_lx2+1
        lda ecy                         ; upper row: cy - dy
        sec
        sbc edy
        sta _bm_ly
        lda ecy+1
        sbc #0
        sta _bm_ly+1
        jsr _bm_lspan                   ; (keeps lx1, lx2, ly, v)
        lda edy
        beq @next                       ; dy = 0: one centre row only
        lda ecy                         ; lower row: cy + dy
        clc
        adc edy
        sta _bm_ly
        lda ecy+1
        adc #0
        sta _bm_ly+1
        jsr _bm_lspan
@next:  lda etf                         ; tf += step, dy += 1, until dy > b
        clc
        adc estep
        sta etf
        lda etf+1
        adc estep+1
        sta etf+1
        inc edy
        lda eb
        cmp edy
        bcc :+
        jmp @row                        ; dy <= b
:       rts
