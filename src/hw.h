/*
 * hw.h - C64 hardware layer (hw.s, bitmap.s) and register helpers
 */
#ifndef HW_H
#define HW_H

#define POKE(a, v) (*(volatile unsigned char *)(a) = (unsigned char)(v))
#define PEEK(a)    (*(volatile unsigned char *)(a))

/* memory map (VIC-II bank 2) */
#define SCREEN      0x8400u
#define SPRPTR      0x87F8u
#define SPRDATA     0x8800u
#define SPRBLOCK0   32          /* (SPRDATA - $8000) / 64 */
#define BITMAP      0xA000u
#define FIELD_BASE  0xA280u     /* bitmap address of field row 0 */
#define CRAM   0xD800u

/* VIC-II */
#define VIC_SPR_X(i)   (0xD000u + 2 * (i))
#define VIC_SPR_Y(i)   (0xD001u + 2 * (i))
#define VIC_SPR_HIX    0xD010u
#define VIC_SPR_ENA    0xD015u
#define VIC_SPR_COL(i) (0xD027u + (i))
#define VIC_BORDER     0xD020u

/* SID */
#define SID_VOICE(n)   (0xD400u + 7 * (n))
#define SID_VOLUME     0xD418u

/* C64 colours */
enum {
    COL_BLACK, COL_WHITE, COL_RED, COL_CYAN, COL_PURPLE, COL_GREEN, COL_BLUE, COL_YELLOW,
    COL_ORANGE, COL_BROWN, COL_LRED, COL_DGREY, COL_GREY, COL_LGREEN, COL_LBLUE, COL_LGREY
};

/* joystick bits */
#define JB_UP    0x01
#define JB_DOWN  0x02
#define JB_LEFT  0x04
#define JB_RIGHT 0x08
#define JB_FIRE  0x10

/* hw.s */
extern unsigned char frame_count;
extern unsigned char band_count;
extern unsigned char hud_bg;
extern unsigned char full_text;
extern unsigned char music_on;   /* menu music on (M toggles it) */
void music_init(void);          /* music.s: the song from the start */
extern unsigned char screen_off;
extern unsigned char sky_band[23];
void hw_init(void);
void hw_wait_frame(void);
unsigned char hw_joy(void);
/* keyboard, scanned in the frame IRQ: next key as a game input code (with
 * key repeat), 0 = none. hw.s uses the same values. */
enum { IN_NONE, IN_LEFT, IN_RIGHT, IN_UP, IN_DOWN, IN_FIRE, IN_WEAPON, IN_STOP, IN_PLUS, IN_MINUS,
       IN_ITEMS, IN_STATS, IN_MUSIC };   /* IN_MUSIC: hw.s only */
unsigned char hw_key(void);
extern unsigned char key_held;
extern unsigned char hw_pal;      /* 1 = PAL C64 (measured by hw_init) */   /* key down now, as an IN_* code (0 = none) */

/* bitmap.s: field pixels, 160 x 184, values 0..3 */
#define PIX_SKY    0
#define PIX_TRAIL  1
#define PIX_GROUND 2
#define PIX_FX     3            /* napalm / temporary effects */
#define FIELD_COLS 160
#define FIELD_ROWS 184

extern unsigned char bm_x, bm_x2, bm_y, bm_v;
extern int bm_lx1, bm_lx2, bm_ly;
#pragma zpsym ("bm_x")
#pragma zpsym ("bm_x2")
#pragma zpsym ("bm_y")
#pragma zpsym ("bm_v")
#pragma zpsym ("bm_lx1")
#pragma zpsym ("bm_lx2")
#pragma zpsym ("bm_ly")
void bm_init(void);
unsigned char bm_get(void);
void bm_put(void);
void bm_hspan(void);
void bm_drop(void);
unsigned char bm_top(void);
void bm_lspan(void);          /* logical span bm_lx1..bm_lx2, row bm_ly, clipped */
void bm_compact(void);        /* fast full-field collapse for fresh terrain (sky/ground only) */   /* first ground/napalm row of column bm_x, or 184 */

#endif
