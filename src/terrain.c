/*
 * terrain.c - sky, ground colours and terrain generation
 *
 * The multicolor bitmap is the terrain map. Colour sources per pixel value:
 *   0 sky    -> $D021, changed per character row by the raster IRQ
 *   1 trail  -> screen RAM high nibble (light grey)
 *   2 ground -> screen RAM low nibble (ground colour: three shades in wavy
 *               strata, see ground.s)
 *   3 fx     -> colour RAM (orange napalm, flashing explosions)
 */
#include <string.h>
#include "hw.h"
#include "game64.h"

#define FIELD_CELLS_ROW0 2          /* first character row of the field */
#define FIELD_CELL_ROWS  23

/* C64 colours from dark to bright, used to build sky gradients */
static const unsigned char luma_order[16] = {
    COL_BLACK, COL_BLUE, COL_BROWN, COL_RED, COL_DGREY, COL_PURPLE, COL_ORANGE, COL_LBLUE,
    COL_GREY, COL_GREEN, COL_LRED, COL_CYAN, COL_LGREY, COL_YELLOW, COL_LGREEN, COL_WHITE
};

static unsigned char luma_index(unsigned char c)
{
    unsigned char i;
    for (i = 0; i < 16; ++i) if (luma_order[i] == c) return i;
    return 0;
}

static unsigned char stars_on;

/* field_colors_restore: ground.s */
unsigned char ground_shade[3];      /* light, base, dark (ground.s) */
unsigned int strata_seed;           /* the strata pattern of this round */
extern unsigned int rnd_state;

static unsigned char color_used(unsigned char c)
{
    unsigned char i;
    for (i = 0; i < g.nplayers; ++i) if (player_colors[i] == c) return 1;
    for (i = 0; i < band_count; ++i) if (sky_band[i] == c) return 1;
    return 0;
}

static unsigned char color_used_tank(unsigned char c)
{
    unsigned char i;
    for (i = 0; i < g.nplayers; ++i) if (player_colors[i] == c) return 1;
    return 0;
}

static void random_sky(void)
{
    static const unsigned char sky_top[5] = { COL_BLUE, COL_BLACK, COL_PURPLE, COL_LBLUE, COL_DGREY };
    static const unsigned char plain[5] = { COL_BLUE, COL_LBLUE, COL_PURPLE, COL_CYAN, COL_DGREY };
    static const unsigned char grounds[7] = {
        COL_BROWN, COL_ORANGE, COL_GREEN, COL_RED, COL_DGREY, COL_GREY, COL_PURPLE
    };
    /* strata shades per ground colour, in order of preference */
    static const unsigned char shades[7][4] = {
        { COL_ORANGE, COL_RED, COL_DGREY, COL_BLACK },     /* brown */
        { COL_BROWN, COL_LRED, COL_RED, COL_YELLOW },      /* orange */
        { COL_LGREEN, COL_DGREY, COL_BROWN, COL_CYAN },    /* green */
        { COL_BROWN, COL_LRED, COL_ORANGE, COL_PURPLE },   /* red */
        { COL_GREY, COL_BROWN, COL_BLACK, COL_BLUE },      /* dark grey */
        { COL_LGREY, COL_DGREY, COL_BROWN, COL_BLUE },     /* grey */
        { COL_BLUE, COL_LRED, COL_RED, COL_DGREY }         /* purple */
    };
    unsigned char a, b, i, ia, start, tries;

    stars_on = 0;
    switch (rnd_n(3)) {
    case 0:                                     /* stars on black */
        stars_on = 1;
        band_count = 1;
        sky_band[0] = COL_BLACK;
        break;
    case 1:                                     /* solid (was a gradient) */
        a = sky_top[rnd_n(5)];
        rnd_n(8);                               /* (the gradient's end colour:
                                                   kept, so the terrain and the
                                                   games stay as they were) */
        band_count = 1;
        sky_band[0] = a == COL_BLACK ? COL_BLUE : a;
        break;
    default:                                    /* plain */
        band_count = 1;
        sky_band[0] = plain[rnd_n(5)];
        break;
    }

    /* the sky must not hide a tank (8 players use 8 colours) */
    if (color_used_tank(sky_band[0])) {
        static const unsigned char free_sky[4] = { COL_BLUE, COL_DGREY, COL_BLACK, COL_BROWN };
        for (i = 0; i < 3 && color_used_tank(free_sky[i]); ++i) ;
        sky_band[0] = free_sky[i];
    }

    i = rnd_n(7);
    for (tries = 0; tries < 7; ++tries) {
        g.ground_color = grounds[(i + tries) % 7];
        if (!color_used(g.ground_color) && !(stars_on && g.ground_color == COL_DGREY)) break;
    }
    /* gradients cross many colours: no sky band may look like the ground */
    for (i = 0; i < band_count; ++i) {
        if (sky_band[i] != g.ground_color) continue;
        ia = luma_index(sky_band[i]);
        sky_band[i] = luma_order[ia < 15 ? ia + 1 : ia - 1];
    }
    /* strata: the ground colour and the first two shades of its list that
       no tank uses (else the ground colour again); a cell whose shade is
       the sky colour of its row gets the ground colour (ground.s) */
    for (i = 0; i < 7; ++i) if (grounds[i] == g.ground_color) break;
    ground_shade[0] = ground_shade[1] = ground_shade[2] = g.ground_color;
    for (a = 0, b = 0; a < 4 && b < 3; ++a) {
        start = shades[i][a];
        if (color_used_tank(start) || (stars_on && start == COL_DGREY)) continue;
        ground_shade[b] = start;
        b += 2;                             /* slots 0 and 2 */
    }
    strata_seed = rnd_state | 1;    /* read only: the game's random sequence is unchanged */
}

/* ---- pixel helpers in logical coordinates ---- */

unsigned char is_bg(int x, int y)
{
    if (x < 0 || y < 0 || x >= FIELD_W || y >= FIELD_H) return 0;
    bm_x = (unsigned char)(x >> 1);
    bm_y = (unsigned char)y;
    return bm_get() < PIX_GROUND;
}

/* fill_span: hot.s */

/* ellipse from quarter-circle table spans: fastmath.s */
void fill_ellipse(int cx, int cy, int a, int b, unsigned char v);

static void add_stars(void)
{
    unsigned char c;
    for (c = 0; c < FIELD_COLS; c += 2) {
        if (rnd_n(3)) continue;
        bm_x = c;
        bm_y = rnd_n(FIELD_ROWS);
        if (bm_get() == PIX_SKY) {
            bm_v = PIX_TRAIL;
            bm_put();
        }
    }
}

void terrain_new_round(void)
{
    unsigned char i;
    int ground_h = (3 * FIELD_H + 4) / 8;              /* 69 */

    random_sky();       /* field colours are written by the caller (screen RAM may hold text now) */

    /* scorchinc: top part ground, bottom sky, holes, ground ellipse, then drop */
    memset((void *)FIELD_BASE, 0x00, FIELD_ROWS / 8 * 320);
    memset((void *)FIELD_BASE, 0xAA, (FIELD_H - ground_h) / 8 * 320);
    for (i = (FIELD_H - ground_h) / 8 * 8; i < FIELD_H - ground_h; ++i) fill_span(0, FIELD_W - 1, i, PIX_GROUND);
    for (i = 0; i < 20; ++i) {
        int cx = (int)(rnd() % FIELD_W);
        int cy = rnd_n(FIELD_H);
        fill_ellipse(cx, cy, 4 + rnd_n(36), 3 + rnd_n(19), PIX_SKY);
    }
    fill_ellipse(FIELD_W / 2, FIELD_H, FIELD_W, FIELD_H / 8, PIX_GROUND);
    bm_compact();                   /* only sky and ground so far */
    if (stars_on) add_stars();
}
