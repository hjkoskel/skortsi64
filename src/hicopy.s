;
; hicopy.s - move the code loaded in the load window to its run addresses
;            and switch the KERNAL out
;
; The program file continues past $8000 (see cfg/skortsi64.cfg); the part
; loaded at $8400-$B3F9 lands on screen RAM, sprite data, the $9000 RAM
; the VIC-II cannot see and the bitmap, none of which are in use yet:
;   $8400-$93FF  CODE9's image (always the full 4 KB), runs at $9000
;   $9400-$B3F9  HICODE's image, runs at $E000 under the KERNAL ROM
; This start-up constructor runs before main() (main() itself lives in
; HICODE). HICODE goes first, because CODE9's run area covers part of
; HICODE's image. Writes always go to RAM, so the copy to $E000 works with
; the ROM still visible; then $01 = $35 makes the CPU read that RAM.
;
; Interrupts stay off until hw_init() has installed its raster handler.
;
        .constructor copy_hicode, 30
        .import __HICODE_LOAD__, __HICODE_RUN__, __HICODE_SIZE__
        .import __CODE9_LOAD__, __CODE9_RUN__
        .import hw_rti
        .importzp ptr1, ptr2

CODE9_PAGES = 16                ; LOAD9 / RUN9 are 4 KB

        .segment "ONCE"

copy_hicode:
        sei
        lda #$0B                ; screen off: the boot loader's picture
        sta $D011               ;   (bitmap at $E000) is about to be
                                ;   overwritten; hw_init turns it on
        lda #$7F                ; the KERNAL's 60 Hz CIA 1 timer IRQ off
        sta $DC0D
        lda $DC0D

        ; HICODE: $9400.. -> $E000.., forward (no overlap)
        lda #<__HICODE_LOAD__
        sta ptr1
        lda #>__HICODE_LOAD__
        sta ptr1+1
        lda #<__HICODE_RUN__
        sta ptr2
        lda #>__HICODE_RUN__
        sta ptr2+1
        ldx #>__HICODE_SIZE__   ; whole pages
        ldy #0
@page:  cpx #0
        beq @rest
@pl:    lda (ptr1),y
        sta (ptr2),y
        iny
        bne @pl
        inc ptr1+1
        inc ptr2+1
        dex
        jmp @page
@rest:  cpy #<__HICODE_SIZE__
        beq @code9
        lda (ptr1),y
        sta (ptr2),y
        iny
        jmp @rest

        ; CODE9: $8400.. -> $9000.., 3 KB up: the areas overlap, so copy
        ; from the last page down (each page goes to a different page)
@code9: lda #<(__CODE9_LOAD__ + (CODE9_PAGES - 1) * 256)
        sta ptr1
        lda #>(__CODE9_LOAD__ + (CODE9_PAGES - 1) * 256)
        sta ptr1+1
        lda #<(__CODE9_RUN__ + (CODE9_PAGES - 1) * 256)
        sta ptr2
        lda #>(__CODE9_RUN__ + (CODE9_PAGES - 1) * 256)
        sta ptr2+1
        ldx #CODE9_PAGES
@p9:    ldy #0
@b9:    dey
        lda (ptr1),y
        sta (ptr2),y
        tya
        bne @b9
        dec ptr1+1
        dec ptr2+1
        dex
        bne @p9

        lda #<hw_rti            ; NMI (RESTORE key) and IRQ: plain RTI
        sta $FFFA               ; until hw_init() sets the real handler
        sta $FFFE
        lda #>hw_rti
        sta $FFFB
        sta $FFFF
        lda #$35                ; RAM at $A000-$BFFF and $E000-$FFFF, I/O on
        sta $01
        rts
