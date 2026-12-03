;
; sid.s - SID sound effect driver (C64PORTPLAN.md section 7)
;
; The 27 effects of scorchinc's sfx.c, as frame scripts made by
; tools/gen_sfx.py (src/sfx_data.s). An effect has up to three tracks;
; each track plays on one SID voice, a list of notes ("segments") one
; after another. sid_frame runs once a frame from the bottom raster IRQ
; (hw.s) and moves every voice on by one frame:
;
;   waiting   counts down the silence before its next segment, then
;             starts it: waveform, frequency, pulse width, ADSR, gate on
;   playing   frequency += sweep (16.8 fixed point), plus the vibrato
;             triangle; the filter cutoff sweeps when the voice owns the
;             filter; after the gate frames: gate off (the SID's release
;             fades the note), on to the next segment
;   release   after the track's last note: when the release time is over,
;             the oscillator stops (waveform off, frequency 0). A 6581
;             still leaks a running oscillator at zero volume: without
;             this a faint tone stayed after every effect.
;
; sfx_play(id) gives each track of the effect a voice: a free one, else
; the one playing the lowest priority effect, if that is not above the
; new effect's priority (scripts: 1 UI .. 4 explosions). Tracks without
; a voice are not played.
;
; The SID has one filter: a segment marked for it routes its voice
; through the low-pass filter and takes the filter from any other voice.
;
; sid_frame runs in the IRQ, so it uses only its own zero page pointer
; (sid_p) and its own variables. sfx_play runs with interrupts off while
; it changes the voice state.
;
        .include "sfx.inc"

        .export _sfx_init, _sfx_play, sid_frame
        .export mus_busy, mus_flt               ; for music.s
        .import sfx_lo, sfx_hi                          ; sfx_data.s

SID         = $D400
FLT_LO      = $D415                     ; cutoff bits 0-2
FLT_HI      = $D416                     ; cutoff bits 3-10
FLT_RES     = $D417                     ; resonance, voice routing
FLT_MODE    = $D418                     ; filter mode, volume
F_VIB       = $02                       ; segment control byte flags
F_FLT       = $04
VOLUME      = $0F
LOWPASS     = $10

; segment layout (sfx_data.s)
S_DELAY     = 0
S_GATE      = 1
S_CTRL      = 2
S_AD        = 3
S_SR        = 4
S_FREQ      = 5
S_SWEEP     = 7
S_PW        = 10
S_EXT       = 11                        ; vibrato (5 bytes), then filter (3)

ST_IDLE     = 0
ST_WAIT     = 1
ST_PLAY     = 2
ST_REL      = 3                         ; last note fading, voice free

        .segment "ZEROPAGE"
sid_p:      .res 2      ; sid_frame: segment being started / skipped

        .segment "BSS"
; per voice 0..2
v_state:    .res 3
v_cnt:      .res 3      ; frames left (waiting: silence + 1, playing: gate)
v_prio:     .res 3      ; priority of the effect it plays
v_plo:      .res 3      ; its current segment
v_phi:      .res 3
v_ctrl:     .res 3      ; control register value, gate off
v_flags:    .res 3      ; F_VIB, F_FLT
v_rel:      .res 3      ; release time of the note, frames
v_f0:       .res 3      ; frequency, 16.8: fraction, low, high
v_f1:       .res 3
v_f2:       .res 3
v_d0:       .res 3      ; sweep per frame (signed 16.8)
v_d1:       .res 3
v_d2:       .res 3
v_vs0:      .res 3      ; vibrato: step, half period, frames left in it,
v_vs1:      .res 3      ;   rising (0) / falling ($FF), offset
v_vh:       .res 3
v_vc:       .res 3
v_vdir:     .res 3
v_vo0:      .res 3
v_vo1:      .res 3
flt_voice:  .res 1      ; voice owning the filter, $FF none
mus_busy = v_state      ; music.s: the voices it must leave alone
mus_flt = flt_voice     ;   and the filter
flt_c0:     .res 1      ; cutoff (8.8)
flt_c1:     .res 1
flt_d0:     .res 1      ; cutoff sweep per frame (8.8)
flt_d1:     .res 1
pl_id:      .res 1      ; sfx_play: effect, its priority, tracks, track
pl_prio:    .res 1
pl_n:       .res 1
pl_t:       .res 1
pl_used:    .res 1      ;   voices taken by this effect (bits)
pl_best:    .res 1
pl_bestp:   .res 1
pl_ptr:     .res 2

        .segment "RODATA"
voice_reg:  .byte 0, 7, 14              ; SID register offset per voice
voice_bit:  .byte 1, 2, 4
; SID release times (6 ms .. 24 s) in frames, rounded up, + 1
rel_frames: .byte 2, 3, 4, 5, 7, 10, 12, 14, 17, 39, 76, 121, 151, 255, 255, 255

        .segment "CODE"

; -------------------------------------------------------------------
; void sfx_init(void): silence, all voices free, full volume
; -------------------------------------------------------------------
_sfx_init:
        sei
        lda #0
        ldx #24
:       sta SID,x
        dex
        bpl :-
        ldx #2
:       sta v_state,x
        sta v_prio,x
        dex
        bpl :-
        lda #$FF
        sta flt_voice
        lda #VOLUME
        sta FLT_MODE
        cli
        rts

; -------------------------------------------------------------------
; void sfx_play(unsigned char id)
; -------------------------------------------------------------------
_sfx_play:
        tax
        lda sfx_lo,x
        sta pl_ptr
        lda sfx_hi,x
        sta pl_ptr+1
        php
        sei
        lda pl_ptr                      ; (sid_p: the IRQ is off now)
        sta sid_p
        lda pl_ptr+1
        sta sid_p+1
        ldy #0
        lda (sid_p),y
        sta pl_prio
        iny
        lda (sid_p),y
        sta pl_n
        lda #0
        sta pl_used
        sta pl_t
@track: lda pl_t
        cmp pl_n
        bcs @done
        lda #$FF                        ; a free voice, else the lowest
        sta pl_best                     ;   priority one not above ours
        lda pl_prio
        sta pl_bestp
        inc pl_bestp                    ; (best so far: prio + 1 = none)
        ldx #2
@v:     lda voice_bit,x
        and pl_used
        bne @vn
        lda v_state,x
        bne :+
        stx pl_best                     ; free: take it
        jmp @take
:       lda v_prio,x
        cmp pl_bestp
        bcs @vn
        sta pl_bestp
        stx pl_best
@vn:    dex
        bpl @v
        ldx pl_best
        bmi @next                       ; none: this track is not played
@take:  lda voice_bit,x
        ora pl_used
        sta pl_used
        jsr voice_off
        lda pl_t                        ; the track's first segment
        asl
        clc
        adc #2
        tay
        lda (sid_p),y
        sta v_plo,x
        iny
        lda (sid_p),y
        sta v_phi,x
        lda pl_prio
        sta v_prio,x
        jsr wait_next                   ; (uses sid_p: reload it)
        lda pl_ptr
        sta sid_p
        lda pl_ptr+1
        sta sid_p+1
@next:  inc pl_t
        jmp @track
@done:  plp
        rts

; voice X off: gate off, filter released if it had it
voice_off:
        ldy voice_reg,x
        lda v_ctrl,x
        sta SID+4,y
        cpx flt_voice
        bne :+
        jsr flt_release
:       rts

; voice X: wait for the segment at v_plo/v_phi, or idle at the track end
wait_next:
        lda v_plo,x
        sta sid_p
        lda v_phi,x
        sta sid_p+1
        ldy #S_DELAY
        lda (sid_p),y
        cmp #$FF
        beq @end
        clc
        adc #1
        sta v_cnt,x
        lda #ST_WAIT
        sta v_state,x
        rts
@end:   lda #ST_REL                     ; fade out, then stop
        sta v_state,x
        lda v_rel,x
        sta v_cnt,x
        lda #0
        sta v_prio,x
        rts

flt_release:
        lda #$FF
        sta flt_voice
        lda #0
        sta FLT_RES                     ; no voice filtered
        lda #VOLUME
        sta FLT_MODE
        rts

; -------------------------------------------------------------------
; sid_frame: one frame of every voice (called from the bottom IRQ)
; -------------------------------------------------------------------
sid_frame:
        ldx #2
@voice: lda v_state,x
        beq @next
        cmp #ST_WAIT
        bne @play
        dec v_cnt,x
        bne @next
        jsr start_seg
        jmp @next
@play:  cmp #ST_REL
        beq @rel
        jsr play_frame
        jmp @next
@rel:   dec v_cnt,x                     ; release over: oscillator off
        bne @next
        ldy voice_reg,x
        lda #0
        sta SID+4,y
        sta SID,y
        sta SID+1,y
        sta v_state,x
@next:  dex
        bpl @voice
        rts

; start the segment of voice X
start_seg:
        lda v_plo,x
        sta sid_p
        lda v_phi,x
        sta sid_p+1
        ldy #S_GATE
        lda (sid_p),y
        sta v_cnt,x
        iny
        lda (sid_p),y                   ; control: waveform and flags
        pha
        and #F_VIB | F_FLT
        sta v_flags,x
        pla
        and #$F0
        sta v_ctrl,x
        lda voice_reg,x                 ; sid_p stays; registers via (Y)
        sta s_reg
        ldy s_reg
        lda v_ctrl,x
        sta SID+4,y                     ; gate off, new waveform
        ldy #S_AD
        lda (sid_p),y
        ldy s_reg
        sta SID+5,y
        ldy #S_SR
        lda (sid_p),y
        pha
        and #$0F
        tay
        lda rel_frames,y
        sta v_rel,x
        pla
        ldy s_reg
        sta SID+6,y
        ldy #S_FREQ                     ; frequency (16.8, fraction 0)
        lda (sid_p),y
        sta v_f1,x
        iny
        lda (sid_p),y
        sta v_f2,x
        lda #0
        sta v_f0,x
        iny                             ; sweep
        lda (sid_p),y
        sta v_d0,x
        iny
        lda (sid_p),y
        sta v_d1,x
        iny
        lda (sid_p),y
        sta v_d2,x
        iny                             ; pulse width: pw * 16
        lda (sid_p),y
        pha
        asl
        asl
        asl
        asl
        ldy s_reg
        sta SID+2,y
        pla
        lsr
        lsr
        lsr
        lsr
        sta SID+3,y
        ldy #S_EXT
        lda v_flags,x
        and #F_VIB
        beq @flt
        lda (sid_p),y                   ; vibrato
        sta v_vs0,x
        iny
        lda (sid_p),y
        sta v_vs1,x
        iny
        lda (sid_p),y
        sta v_vh,x
        sta v_vc,x
        iny
        lda (sid_p),y
        sta v_vo0,x
        iny
        lda (sid_p),y
        sta v_vo1,x
        iny
        lda #0
        sta v_vdir,x
@flt:   lda v_flags,x
        and #F_FLT
        beq @go
        stx flt_voice                   ; take the filter
        lda (sid_p),y
        sta flt_c1
        iny
        lda (sid_p),y
        sta flt_d0
        iny
        lda (sid_p),y
        sta flt_d1
        lda #0
        sta flt_c0
        sta FLT_LO
        lda flt_c1
        sta FLT_HI
        lda voice_bit,x                 ; route this voice, low-pass
        sta FLT_RES
        lda #LOWPASS | VOLUME
        sta FLT_MODE
@go:    jsr out_freq
        ldy s_reg
        lda v_ctrl,x
        ora #1
        sta SID+4,y                     ; gate on
        lda #ST_PLAY
        sta v_state,x
        rts

        .segment "BSS"
s_reg:  .res 1                          ; SID register offset of the voice
        .segment "CODE"

; one frame of a playing voice X
play_frame:
        clc                             ; sweep
        lda v_f0,x
        adc v_d0,x
        sta v_f0,x
        lda v_f1,x
        adc v_d1,x
        sta v_f1,x
        lda v_f2,x
        adc v_d2,x
        sta v_f2,x
        lda v_flags,x
        and #F_VIB
        beq @flt
        lda v_vdir,x                    ; vibrato: offset +/- step
        bne @fall
        clc
        lda v_vo0,x
        adc v_vs0,x
        sta v_vo0,x
        lda v_vo1,x
        adc v_vs1,x
        sta v_vo1,x
        jmp @turn
@fall:  sec
        lda v_vo0,x
        sbc v_vs0,x
        sta v_vo0,x
        lda v_vo1,x
        sbc v_vs1,x
        sta v_vo1,x
@turn:  dec v_vc,x                      ; turn at the end of a half period
        bne @flt
        lda v_vh,x
        sta v_vc,x
        lda v_vdir,x
        eor #$FF
        sta v_vdir,x
@flt:   cpx flt_voice
        bne @out
        clc                             ; cutoff sweep
        lda flt_c0
        adc flt_d0
        sta flt_c0
        lda flt_c1
        adc flt_d1
        sta flt_c1
        sta FLT_HI
@out:   lda voice_reg,x
        sta s_reg
        jsr out_freq
        dec v_cnt,x                     ; gate frames over?
        bne @r
        ldy s_reg
        lda v_ctrl,x
        sta SID+4,y                     ; gate off: release
        cpx flt_voice
        bne :+
        jsr flt_release
:       lda v_plo,x                     ; next segment
        sta sid_p
        lda v_phi,x
        sta sid_p+1
        ldy #S_EXT
        lda v_flags,x
        and #F_VIB
        beq :+
        tya
        clc
        adc #5
        tay
:       lda v_flags,x
        and #F_FLT
        beq :+
        iny
        iny
        iny
:       tya
        clc
        adc v_plo,x
        sta v_plo,x
        bcc :+
        inc v_phi,x
:       jmp wait_next
@r:     rts

; write the frequency of voice X (s_reg = its registers): v_f1/v_f2 plus
; the vibrato offset, kept within 1 .. $FFFF
out_freq:
        lda v_flags,x
        and #F_VIB
        bne @vib
        lda v_f1,x
        ldy v_f2,x
@w:     sty tmp_hi
        ldy s_reg
        sta SID,y
        lda tmp_hi
        sta SID+1,y
        rts
@vib:   clc
        lda v_f1,x
        adc v_vo0,x
        pha
        lda v_f2,x
        adc v_vo1,x
        tay
        lda v_vo1,x                     ; overflow: carry vs. offset sign
        bmi @neg
        bcc @ok                         ; positive offset, no carry
        pla
        lda #$FF
        ldy #$FF
        bne @w
@neg:   bcs @ok                         ; negative offset: borrow = below 0
        pla
        lda #1
        ldy #0
        beq @w
@ok:    pla
        jmp @w

        .segment "BSS"
tmp_hi: .res 1
