;
; hw.s - skortsi64 hardware layer
;
; Memory / video setup (see C64PORTPLAN.md section 4):
;   VIC-II bank 2 ($8000-$BFFF), screen RAM $8400, bitmap $A000,
;   character ROM seen by the VIC-II at $9000, sprites at $8800.
;   BASIC and KERNAL ROM are switched out ($01 = $35, done by the start-up
;   constructor in hicopy.s), so $A000-$BFFF and $E000-$FFF9 are RAM and
;   this file owns the hardware IRQ and NMI vectors at $FFFA-$FFFF.
;
; Raster interrupt chain (PAL, all lines < 256). Each step has its own
; handler; a handler sets the next raster line and points the IRQ vector
; at the next handler, so no state dispatch is needed:
;   split_irq  line SPLIT_LINE : switch from text (HUD rows 0-1) to
;                                multicolor bitmap, first sky colour band
;   band_irq   at a row boundary where the sky colour changes ($D021);
;                                rows with the same colour as the row above
;                                need no interrupt
;   bottom_irq line BOTTOM_LINE: back to text mode for the next frame's HUD,
;                                frame counter, keyboard scan
; With full_text set, the whole screen stays in text mode (menus) and only
; bottom_irq runs.
;
; The handlers save A and X (bottom_irq also Y) into the operands of the
; "lda #" / "ldx #" / "ldy #" instructions they return through
; (self-modifying code): 4 cycles per register instead of the stack.
; Interrupts never nest, so one save slot is enough.
;
; Timing: a split or band IRQ fires at the start of raster line 66 + 8 * n,
; the last pixel line of a character row. Only the $D021 (sky colour)
; write is visible, so it is placed in the right border / horizontal
; blank between that line and the first line of the next row: 56 cycles
; after the IRQ, a window of about 23 cycles that also absorbs the 0-7
; cycle IRQ entry jitter. The other split writes are invisible on that
; line (see split_irq). Measured in VICE; keep the cycle counts in the
; comments right when changing these handlers. With 10 or 18 cycles less
; delay the writes showed at x = 336 / 272-296 of the 384 pixel VICE
; screenshot, so with the delay they land at x = 416-440 of the invisible
; window 352-536 (8 cycles of margin before, 12 after for the jitter).
;

        .export _hw_init, _hw_wait_frame, _hw_joy, _hw_key, hw_rti
        .export _frame_count, _band_count, _sky_band, _hud_bg, _full_text, _screen_off
        .export key_buf         ; for tools/vice_drive.py (found in skortsi64.lbl)
        .export _key_held, _hw_pal
        .import sid_frame, cloud_frame, cloud_restore, spr_line
        .import music_frame, music_silence
        .export _music_on

SPLIT_LINE  = 66            ; text row 2 starts on raster line 67
BOTTOM_LINE = 251           ; below the display window
D018_TEXT   = $14           ; screen $8400, character ROM image at $9000
D018_BITMAP = $18           ; screen $8400 (cell colours), bitmap $A000
IRQ_VECTOR  = $FFFE         ; hardware vectors, RAM with the KERNAL out
NMI_VECTOR  = $FFFA
HUD_BITMAP  = $A000         ; bitmap behind the HUD rows (640 bytes)

; game input codes returned by hw_key (the IN_* enum in hw.h)
IN_LEFT   = 1
IN_RIGHT  = 2
IN_UP     = 3
IN_DOWN   = 4
IN_FIRE   = 5
IN_WEAPON = 6
IN_STOP   = 7
IN_PLUS   = 8
IN_MINUS  = 9
IN_ITEMS  = 10
IN_STATS  = 11
IN_MUSIC  = 12                  ; handled in scan_keys (never in key_buf)

REPEAT_DELAY = 12           ; frames before a held key repeats
REPEAT_RATE  = 2            ; frames between repeats (25 per second, as the
                            ; joystick in main.c: 1 degree or 10 power each)

; burn exactly n cycles (n >= 2) with NOPs, plus one BIT zp for odd n
.macro  delay n
        .if n .mod 2
        bit $00                 ; 3 cycles, changes only flags
        .repeat (n - 3) / 2
        nop
        .endrepeat
        .else
        .repeat n / 2
        nop
        .endrepeat
        .endif
.endmacro

; point the IRQ vector at a handler
.macro  set_irq handler
        lda #<handler
        sta IRQ_VECTOR
        lda #>handler
        sta IRQ_VECTOR+1
.endmacro

        .segment "BSS"
_hw_pal:    .res 1      ; 1 = PAL machine (hw_init)

        .segment "DATA"

_frame_count:   .byte 0
_band_count:    .byte 1     ; number of sky bands in use (1..23)
_hud_bg:        .byte 6     ; background colour of text areas
_full_text:     .byte 1     ; 1 = whole screen text mode
_music_on:      .byte 1     ; menu music on (M toggles it)
mus_live:       .byte 0     ; the music played last frame
_screen_off:    .byte 0     ; 1 = display blanked (border colour only)
_sky_band:      .res 23, 0  ; $D021 value per character row of the field
band_idx:       .byte 0     ; next sky band (row of the field)
key_buf:        .byte 0     ; one-key buffer for hw_key (IN_* code, 0 = empty)
key_held:       .byte 0     ; key down at the last scan (IN_* code, 0 = none)
_key_held = key_held
key_rep:        .byte 0     ; frames until the held key repeats

        .segment "HICODE"       ; runs at $E000 (see src/hicopy.s)

_hw_init:
        sei
        lda $DD02
        ora #$03
        sta $DD02
        lda $DD00
        and #$FC
        ora #$01                ; VIC-II bank 2
        sta $DD00
        lda #D018_TEXT
        sta $D018
        lda #$1B
        ldx _screen_off
        beq :+
        lda #$0B                ; display enable off
:       sta $D011
        lda #$C8
        sta $D016
        lda #$7F                ; no CIA interrupts (CIA 2 would be an NMI)
        sta $DC0D
        sta $DD0D
        lda $DC0D               ; reading clears pending ones
        lda $DD0D
        lda #$FF                ; keyboard: no column selected
        sta $DC00

        ; PAL or NTSC: wait for the raster counter to wrap; A is then the
        ; low byte of the last line: $37 on PAL (312 lines), $05/$06 on
        ; NTSC (262/263). Interrupts are off, so nothing delays the loop.
@pal0:  lda $D012
@pal1:  cmp $D012
        beq @pal1
        bmi @pal0
        cmp #$20
        lda #0
        rol                     ; 1 = PAL
        sta _hw_pal

        ; The bitmap behind the HUD shows for a moment at the split line;
        ; the program file's load window covers it, so clear it.
        lda #0
        tax
:       sta HUD_BITMAP,x
        sta HUD_BITMAP+$100,x
        sta HUD_BITMAP+$180,x   ; overlaps the page above, ends at $A27F
        inx
        bne :-

        lda #<hw_rti            ; RESTORE key: ignore
        sta NMI_VECTOR
        lda #>hw_rti
        sta NMI_VECTOR+1
        set_irq bottom_irq
        lda #BOTTOM_LINE
        sta $D012
        lda #$01                ; raster interrupt on
        sta $D01A
        sta $D019
        cli
        rts

; ---------------------------------------------------------------------
; split_irq: the HUD text rows end, the bitmap field starts.
; On this line (font line 7 of HUD row 1: blank, and the bitmap behind the
; HUD is zero) every mode shows only the $D021 colour, as long as
; multicolor comes before bitmap mode (hires bitmap would show the screen
; RAM colours). So the order is D016, D018, D011, then D021 on time.
split_irq:
        sta irq_a+1             ; 4  save A and X (see the header)
        stx irq_x+1             ; 4
        lda #$D8                ; 2  multicolor
        sta $D016               ; 4
        lda #D018_BITMAP        ; 2
        sta $D018               ; 4
        lda #$3B                ; 2  bitmap mode
        ldx _screen_off         ; 4
        beq :+                  ; 3 (2 + 2 with the lda below)
        lda #$2B
:       sta $D011               ; 4
        lda #$01                ; 2
        sta $D019               ; 4  acknowledge the raster interrupt
        lda _sky_band           ; 4  band 0
        ldx #0                  ; 2
        delay 7                 ; 7
        sta $D021               ; 4  = 56 cycles
        set_irq band_irq        ; band_irq or bottom_irq next
        jmp next_change

; band_irq: next sky colour band
band_irq:
        sta irq_a+1             ; 4
        stx irq_x+1             ; 4
        lda #$01                ; 2
        sta $D019               ; 4  acknowledge
        ldx band_idx            ; 4
        lda _sky_band,x         ; 4  the colour of this row
        delay 30                ; 30
        sta $D021               ; 4  = 56 cycles

; Find the next row whose colour differs from A (the colour of row X) and
; set the raster line of the row above it: line SPLIT_LINE + 8 * row.
; No change in the rest of the bands: bottom_irq is next.
next_change:
        inx
        cpx _band_count
        bcs to_bottom
        cmp _sky_band,x
        beq next_change         ; same colour: no interrupt for this row
        stx band_idx
        txa
        asl
        asl
        asl                     ; row * 8 (row < 32, so carry is clear)
        adc #SPLIT_LINE
        sta $D012               ; the vector stays on band_irq
irq_exit:
irq_a:  lda #0                  ; operand = saved A
irq_x:  ldx #0                  ; operand = saved X
hw_rti: rti

to_bottom:
        lda spr_line            ; tank sprites under the clouds first?
        beq :+
        sta $D012
        set_irq spr_irq
        jmp irq_exit
:       lda #BOTTOM_LINE
        sta $D012
        set_irq bottom_irq
        jmp irq_exit

; spr_irq: just below the clouds, the sprites they share with tanks show
; the tanks (clouds.s, cloud_restore)
spr_irq:
        sta irq_a+1
        stx irq_x+1
        sty spr_y_save+1
        lda #$01
        sta $D019               ; acknowledge
        jsr cloud_restore
        lda #BOTTOM_LINE
        sta $D012
        set_irq bottom_irq
spr_y_save:
        ldy #0                  ; operand = saved Y
        jmp irq_exit

; bottom_irq: prepare text mode for the HUD, count the frame, read keys
bottom_irq:
        sta irq_a+1
        stx irq_x+1
        sty irq_y+1
        lda #$01
        sta $D019               ; acknowledge
        lda #D018_TEXT
        sta $D018
        lda #$1B
        ldx _screen_off
        beq :+
        lda #$0B                ; display enable off
:       sta $D011
        lda #$C8
        sta $D016
        lda _hud_bg
        sta $D021
        inc _frame_count
        jsr sid_frame           ; sound effects (sid.s)
        jsr music_tick          ; menu music (music.s)
        jsr cloud_frame         ; clouds move with the wind (clouds.s)
        lda _full_text
        bne @keys               ; text only: stay on bottom_irq
        lda #SPLIT_LINE
        sta $D012
        set_irq split_irq
@keys:  jsr scan_keys
irq_y:  ldy #0                  ; operand = saved Y
        jmp irq_exit

; ---------------------------------------------------------------------
; music_tick: the menu music plays on text screens while it is on; when
; it stops (the field, or M), its voices go quiet
music_tick:
        lda _full_text
        and _music_on
        beq @off
        jsr music_frame
        lda #1
        sta mus_live
        rts
@off:   lda mus_live
        beq :+
        jsr music_silence
        lda #0
        sta mus_live
:       rts

; ---------------------------------------------------------------------
; scan_keys: read the few keys the game uses from the CIA 1 matrix and
; put a game code into key_buf, with key repeat (first repeat after
; REPEAT_DELAY frames, then every REPEAT_RATE).
;
; Matrix: writing $DC00 with one bit low selects a column, $DC01 then
; reads the column's 8 keys, a low bit = pressed. SHIFT turns CRSR right
; into left and CRSR down into up (IN_LEFT = IN_RIGHT - 1,
; IN_UP = IN_DOWN - 1). The table is scanned from the end, so the last
; entries win when several keys are down.
        ;         CRSR dn   CRSR rt   +        -         F1         W
        ;         I         S         RETURN   SPACE    RUN/STOP  M
key_col:  .byte $FE,      $FE,      $DF,     $DF,      $FE,       $FD
          .byte $EF,      $FD,      $FE,     $7F,     $7F,      $EF
key_row:  .byte $80,      $04,      $01,     $08,      $10,       $02
          .byte $02,      $20,      $02,     $10,     $80,      $10
key_code: .byte IN_DOWN,  IN_RIGHT, IN_PLUS, IN_MINUS, IN_WEAPON, IN_WEAPON
          .byte IN_ITEMS, IN_STATS, IN_FIRE, IN_FIRE, IN_STOP,  IN_MUSIC
KEYS = key_row - key_col

scan_keys:
        lda #$FF                ; no column selected: if a row still reads
        sta $DC00               ; low, it is joystick 1, so the keyboard
        lda $DC01               ; would give false keys; skip this frame
        cmp #$FF
        bne @none
        ldx #KEYS - 1
@next:  lda key_col,x
        sta $DC00
        lda $DC01
        and key_row,x
        beq @found
        dex
        bpl @next
@none:  lda #0
        beq @have               ; always

@found: ldy key_code,x
        cpy #IN_RIGHT
        beq @shift
        cpy #IN_DOWN
        bne @code
@shift: lda #$FD                ; column 1, row 7: left SHIFT / SHIFT LOCK
        sta $DC00
        lda $DC01
        bpl @dec
        lda #$BF                ; column 6, row 4: right SHIFT
        sta $DC00
        lda $DC01
        and #$10
        bne @code
@dec:   dey                     ; RIGHT -> LEFT, DOWN -> UP
@code:  tya

        ; A = key down now (0 = none)
@have:  ldx #$FF                ; deselect all columns again for hw_joy
        stx $DC00
        cmp key_held
        bne @new
        tax                     ; same key as last frame
        beq @done               ; still nothing
        dec key_rep
        bne @done
        ldx #REPEAT_RATE
        stx key_rep
        bne @put                ; always
@new:   sta key_held
        tax
        beq @done               ; released
        cmp #IN_MUSIC           ; M: music on/off, here (any screen);
        bne :+                  ;   not a key for the game
        lda _music_on
        eor #1
        sta _music_on
        rts
:       ldx #REPEAT_DELAY
        stx key_rep
@put:   cmp #IN_MUSIC           ; (held M: no repeat)
        beq @done
        ldx key_buf             ; keep an unread key
        bne @done
        sta key_buf
@done:  rts

; ---------------------------------------------------------------------
; unsigned char hw_key(void): next key as an IN_* code, 0 = none.
; The IRQ only writes key_buf when it is 0, so clearing it here after a
; non-zero read cannot lose a key.
_hw_key:
        ldx #0
        lda key_buf
        beq :+
        stx key_buf
:       rts

_hw_wait_frame:
        lda _frame_count
@w:     cmp _frame_count
        beq @w
        rts

; joystick in port 2: bit0 up, bit1 down, bit2 left, bit3 right, bit4 fire
_hw_joy:
        lda $DC00
        eor #$FF
        and #$1F
        ldx #0
        rts
