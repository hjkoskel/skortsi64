;
; loader.s - the boot program: loading picture and progress bar
;
; The D64's first file "SKORTSI64" is this loader with the picture
; (loading.kla), packed by Exomizer. Unpacking puts everything in place
; for VIC-II bank 3, which nothing in the game's file or start-up touches
; before the game switches the screen off:
;
;   $C000-$C3E7  picture colour RAM data (copied to $D800 here), $C3E8 the
;                background colour
;   $C400-       this loader
;   $C800-$C93F  progress bar sprites (5)
;   $D000-$D3E7  picture screen RAM (RAM under the I/O area: the VIC-II
;                sees RAM there), $D3F8 sprite pointers
;   $E000-$FF3F  picture bitmap (RAM under the KERNAL ROM)
;
; The loader shows the picture, then reads the game file "SKORTSI64 GAME"
; (the packed game, loading at $0801) byte by byte through the KERNAL and
; fills the bar as the bytes come in. Then it starts the game's unpacker
; like RUN would (its BASIC line is "SYS GAME_START"), with the KERNAL
; state RUN would leave. The game turns the screen off when it starts
; (hicopy.s), before it overwrites the picture.
;
; The bar is drawn into the picture's bitmap, in character row 23 (rows
; 184-191, under the "LOADING..." banner), cells 5..34: 240 pixels. Those
; cells get their own colours: %01 black (outline), %10 brown (empty),
; %11 yellow (full). Each of the 60 steps fills half a cell (two double-wide
; pixels). No sprites: their DMA, with the bitmap's badlines, takes so
; many cycles on a line that the KERNAL misses bits from the drive and the
; load hangs.
;
; The menu music (src/music.s) plays while the game loads: a raster IRQ
; through the KERNAL's IRQ vector ($0314), 50 Hz, in place of the CIA
; timer IRQ (60 Hz). The KERNAL's serial byte transfer runs with
; interrupts off and the drive waits for the C64 between bytes, so the IRQ
; does not disturb loading. Before the game starts, the KERNAL's IRQ comes
; back and the SID goes quiet.
;
; Build: Makefile passes GAME_LEN (bytes after the load address) and
; GAME_START.
;
        .setcpu "6502"
        .import music_init, music_frame
        .export mus_busy, mus_flt               ; for music.s

SETNAM      = $FFBD
SETLFS      = $FFBA
OPEN        = $FFC0
CLOSE       = $FFC3
CHKIN       = $FFC6
CLRCHN      = $FFCC
CHRIN       = $FFCF
READST      = $FFB7

COLDATA     = $C000
BGCOLOR     = $C3E8
BAR_ROW     = 23                        ; character row of the bar
BAR_COL     = 5                         ; first cell
BAR_CELLS   = 30
BAR_BITMAP  = $E000 + BAR_ROW * 320 + BAR_COL * 8
BAR_SCREEN  = $D000 + BAR_ROW * 40 + BAR_COL
BAR_COLOR   = $D800 + BAR_ROW * 40 + BAR_COL
STEPS       = 2 * BAR_CELLS             ; half cells
LFN         = 2
CINV        = $0314                     ; KERNAL IRQ vector
KERNAL_IRQ  = $EA31
KERNAL_RTI  = $EA81                     ; restore Y, X, A; rti
IRQ_LINE    = $30

ptr         = $FB                       ; free zero page (BASIC / KERNAL)
ptr2        = $FD

        .segment "LOADER"

start:  sei
        lda #0
        sta $D015                       ; no sprites
        sta $D020                       ; black border
        lda BGCOLOR
        sta $D021
        ldx #0                          ; colour RAM from the picture
:       lda COLDATA,x
        sta $D800,x
        lda COLDATA+$100,x
        sta $D900,x
        lda COLDATA+$200,x
        sta $DA00,x
        lda COLDATA+$2E8,x              ; (last 256: $2E8..$3E7)
        sta $DAE8,x
        inx
        bne :-
        lda $DD02                       ; VIC-II bank 3 ($C000-$FFFF)
        ora #$03
        sta $DD02
        lda $DD00
        and #$FC
        sta $DD00
        lda #$48                        ; screen $D000, bitmap $E000
        sta $D018
        lda #$18                        ; multicolor
        sta $D016
        lda #$3B                        ; bitmap mode, display on
        sta $D011

        ; progress bar cells: colours (screen RAM under the I/O area)
        lda #$34
        sta $01
        ldx #BAR_CELLS - 1
        lda #$09                        ; %01 black, %10 brown
:       sta BAR_SCREEN,x
        dex
        bpl :-
        lda #$37
        sta $01
        ldx #BAR_CELLS - 1
        lda #7                          ; %11 yellow
:       sta BAR_COLOR,x
        dex
        bpl :-
        lda #<BAR_BITMAP                ; pixels: outline rows 0 and 7,
        sta ptr                         ;   empty rows 1..6 (write only:
        lda #>BAR_BITMAP                ;   the bitmap is under the ROM)
        sta ptr+1
        ldx #BAR_CELLS
@cell:  ldy #0
        lda #$55                        ; %01 x 4
        sta (ptr),y
        lda #$AA                        ; %10 x 4
:       iny
        sta (ptr),y
        cpy #6
        bne :-
        iny
        lda #$55
        sta (ptr),y
        lda ptr
        clc
        adc #8
        sta ptr
        bcc :+
        inc ptr+1
:       dex
        bne @cell

        ; music: SID clear, the song from the start, raster IRQ
        lda #0
        ldx #$18
:       sta $D400,x
        dex
        bpl :-
        jsr music_init
        lda #$7F                        ; no CIA 1 timer IRQ
        sta $DC0D
        lda $DC0D
        lda #<irq
        sta CINV
        lda #>irq
        sta CINV+1
        lda #IRQ_LINE                   ; ($D011 bit 7 is 0: line < 256)
        sta $D012
        lda #$01
        sta $D01A
        sta $D019
        cli

        ; read the game file into memory
        lda #0
        sta $9D                         ; no KERNAL messages
        sta done
        lda #<STEP_BYTES
        sta left
        lda #>STEP_BYTES
        sta left+1
        lda #name_end - name
        ldx #<name
        ldy #>name
        jsr SETNAM
        lda #LFN
        ldx $BA                         ; the drive we were loaded from
        bne :+
        ldx #8
:       ldy #2                          ; a data channel
        jsr SETLFS
        jsr OPEN
        bcc :+
        jmp fail
:       ldx #LFN
        jsr CHKIN
        bcc :+
        jmp fail
:
        jsr CHRIN                       ; load address
        sta ptr
        jsr CHRIN
        sta ptr+1
@byte:  jsr CHRIN
        ldy #0
        sta (ptr),y
        inc ptr
        bne :+
        inc ptr+1
:       lda left                        ; every STEP_BYTES bytes: one more step
        bne :+
        dec left+1
:       dec left
        lda left
        ora left+1
        bne :+
        jsr step
        lda #<STEP_BYTES
        sta left
        lda #>STEP_BYTES
        sta left+1
:       jsr READST
        beq @byte                       ; (bit 6: end of file, others: error)
        and #$BF
        bne fail
        jsr CLRCHN
        lda #LFN
        jsr CLOSE
:       lda done                        ; the bar full
        cmp #STEPS
        bcs :+
        jsr step
        jmp :-
:       jsr music_off
        jmp GAME_START                  ; start the game's unpacker

; the KERNAL's IRQ back, the SID quiet
music_off:
        sei
        lda #0
        sta $D01A
        lda #$01
        sta $D019
        lda #<KERNAL_IRQ
        sta CINV
        lda #>KERNAL_IRQ
        sta CINV+1
        lda #$81                        ; CIA 1 timer A IRQ on again
        sta $DC0D
        lda #0
        ldx #$18
:       sta $D400,x
        dex
        bpl :-
        cli
        rts

; the raster IRQ (from the KERNAL's IRQ entry: A, X, Y are on the stack)
irq:    lda #$01
        sta $D019
        jsr music_frame
        jmp KERNAL_RTI

; a load error: red border, stop (the picture stays)
fail:   jsr CLRCHN
        lda #LFN
        jsr CLOSE
        lda #2
        sta $D020
:       jmp :-

; fill the next half cell of the bar (rows 1..6): first the left two
; double-wide pixels ($FA: %11 %11 %10 %10), then all four ($FF)
step:   lda done
        cmp #STEPS
        bcs @r
        lsr                             ; cell = done / 2, C = second half
        php
        asl                             ; cell * 8 (<= 232)
        asl
        asl
        clc
        adc #<BAR_BITMAP
        sta ptr2
        lda #>BAR_BITMAP
        adc #0
        sta ptr2+1
        lda #$FA
        plp
        bcc :+
        lda #$FF
:       ldy #6                          ; rows 1..6
:       sta (ptr2),y
        dey
        bne :-
        inc done
@r:     rts

mus_busy:   .byte 0, 0, 0               ; no sound effects here
mus_flt:    .byte $FF

name:   .byte "SKORTSI64 GAME"
name_end:

STEP_BYTES = (GAME_LEN + STEPS - 1) / STEPS

done:   .res 1                          ; bar pixels filled
left:   .res 2                          ; bytes until the next step
mask:   .res 1
