;
; music.s - the menu music player ("Tykkimarssi", musicsource/)
;
; A ca65 port of musicsource/player.asm, playing the packed streams of
; src/music_data.s (tools/gen_music.py). The same file is assembled into
; the game and into the boot loader (src/boot/loader.s), which plays the
; music while the game loads.
;
; Three voices: lead, harmony (through the low-pass filter), bass; pulse
; waves with sweeping widths, a snare drum (noise) on any voice. Per voice
; and frame (music_frame, from a raster IRQ, 50 Hz):
;   - the note's frames run out: the next event (tone, rest or snare)
;   - 2 frames before the next event: gate off (hard restart)
;   - the snare's frames 1..4: frequency and waveform steps
;   - pulse width += the voice's speed
;
; Sharing the SID with the sound effects (sid.s): mus_busy,x (the effect
; driver's voice state) nonzero = an effect has the voice, so the music
; writes nothing to it but keeps its time; the voice comes back at the
; next note. mus_flt = the effect driver's filter owner, $FF = none: only
; then the music sets the filter. The loader has no effects (all zero,
; $FF).
;
; Only own variables, no zero page (the stream pointer is self-modified
; code), so it can run in any IRQ.
;
        .export music_init, music_frame, music_silence
        .export _music_init                     ; void music_init(void)
        .import mus_busy, mus_flt
        .import mus_nlo, mus_nhi, mus_dur, mus_start_lo, mus_start_hi

SID         = $D400
DLEN        = 5                         ; snare frames (0 = the event)
F_CUTOFF    = $38
F_RES       = $12                       ; resonance 1, filter voice 2
F_MODE      = $1F                       ; low-pass, volume 15

        .segment "MUSICDATA"
voff:   .byte 0, 7, 14                  ; SID register offset per voice
tab_off:.byte 0, 16, 32                 ; the voice's 16-entry tables
dctl:   .byte $41, $81, $81, $81, $81   ; snare: pulse thump, then noise
dfh:    .byte $0B, $D0, $A0, $80, $70
;             lead harm bass
wave:   .byte $40, $40, $40
ad:     .byte $19, $2A, $08
sr:     .byte $C8, $66, $86
pwinit: .byte $04, $06, $02
pwspd:  .byte $18, $0C, $07

        .segment "MUSICBSS"
cnt:    .res 3                          ; frames to the next event
ptr_lo: .res 3                          ; stream position
ptr_hi: .res 3
pw_lo:  .res 3
pw_hi:  .res 3
dfr:    .res 3                          ; snare frame, 0 = none
vreg:   .res 1                          ; SID offset of the voice
flo:    .res 1                          ; the event's frequency
fhi:    .res 1

        .segment "MUSICCODE"

; music_init: the song from the start (the SID registers: music_frame)
_music_init:
music_init:
        ldx #2
:       lda mus_start_lo,x
        sta ptr_lo,x
        lda mus_start_hi,x
        sta ptr_hi,x
        lda #1
        sta cnt,x
        lda pwinit,x
        sta pw_hi,x
        lda #0
        sta pw_lo,x
        sta dfr,x
        dex
        bpl :-
        rts

; music_silence: the music's voices (not an effect's) and filter off. The
; oscillators stop too (a 6581 leaks a running one).
music_silence:
        ldx #2
:       lda mus_busy,x
        bne :+
        ldy voff,x
        lda #0
        sta SID+4,y
        sta SID,y
        sta SID+1,y
:       dex
        bpl :--
        lda mus_flt
        bpl :+
        lda #0
        sta SID+$17
        lda #$0F                        ; volume only (sid.s: VOLUME)
        sta SID+$18
:       rts

; music_frame: one frame of the music
music_frame:
        lda mus_flt                     ; the filter, unless an effect has it
        bpl :+
        lda #0
        sta SID+$15
        lda #F_CUTOFF
        sta SID+$16
        lda #F_RES
        sta SID+$17
        lda #F_MODE
        sta SID+$18
:       ldx #2
@voice: lda voff,x
        sta vreg
        dec cnt,x
        bne @hold
        jsr event
        jmp @drum
@hold:  lda cnt,x                       ; hard restart: gate off 1 frame
        cmp #2                          ;   before the next event
        bne @drum
        lda mus_busy,x
        bne @drum
        ldy vreg
        lda wave,x
        sta SID+4,y
@drum:  lda mus_busy,x                  ; an effect's voice: only the time
        bne @pw
        lda dfr,x
        beq @pw
        cmp #DLEN
        bcs @pw
        tay
        lda dfh,y
        pha
        lda dctl,y
        ldy vreg
        sta SID+4,y
        pla
        sta SID+1,y
        inc dfr,x
@pw:    clc                             ; pulse width (12 bits)
        lda pw_lo,x
        adc pwspd,x
        sta pw_lo,x
        lda pw_hi,x
        adc #0
        and #$0F
        sta pw_hi,x
        lda mus_busy,x
        bne @next
        ldy vreg
        lda pw_lo,x
        sta SID+2,y
        lda pw_hi,x
        sta SID+3,y
@next:  dex
        bpl @voice
        rts

; the next event of voice X: its length, then the note
event:  jsr rd0                         ; byte: note index, duration index
        pha
        and #$0F
        clc
        adc tab_off,x
        tay
        lda mus_dur,y
        sta cnt,x
        pla
        lsr
        lsr
        lsr
        lsr
        cmp #15
        beq @esc
        clc
        adc tab_off,x
        tay
        lda mus_nlo,y
        sta flo
        lda mus_nhi,y
        sta fhi
        lda #1
        bne @adv                        ; always
@esc:   ldy #1                          ; escape: the frequency follows
        jsr rd
        sta flo
        iny
        jsr rd
        sta fhi
        ora flo
        bne :+
        lda mus_start_lo,x              ; frequency 0: the end, loop
        sta ptr_lo,x
        lda mus_start_hi,x
        sta ptr_hi,x
        jmp event
:       lda #3
@adv:   clc                             ; past the event
        adc ptr_lo,x
        sta ptr_lo,x
        bcc :+
        inc ptr_hi,x
:       lda mus_busy,x                  ; an effect's voice: no note (and
        beq :+                          ;   no snare frames later)
        lda #0
        sta dfr,x
        rts
:       ldy vreg
        lda fhi
        bne @snare
        lda wave,x                      ; rest: gate off
        sta SID+4,y
        rts
@snare: cmp #1
        bne @tone
        lda #$06                        ; fast decay, no sustain
        sta SID+5,y
        lda #0
        sta SID+6,y
        sta SID,y
        lda dfh
        sta SID+1,y
        lda dctl
        sta SID+4,y
        lda #1
        sta dfr,x
        rts
@tone:  lda #0
        sta dfr,x
        lda ad,x
        sta SID+5,y
        lda sr,x
        sta SID+6,y
        lda flo
        sta SID,y
        lda fhi
        sta SID+1,y
        lda wave,x
        ora #1
        sta SID+4,y                     ; gate on
        rts

; A = byte Y of voice X's stream at its position (self-modified address)
rd0:    ldy #0
rd:     lda ptr_lo,x
        sta @a+1
        lda ptr_hi,x
        sta @a+2
@a:     lda $FFFF,y
        rts
