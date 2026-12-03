/*
 * REFERENCE ONLY: replaced by src/tank.s, not built. Kept to show the
 * logic the assembly version follows step by step.
 *
 * tank.c - tanks as hardware sprites, placement and settling
 *
 * Sprite i shows player i. The tank is drawn in the lower part of the
 * 24x21 sprite (rows 10..20) and centred horizontally; the turret line is
 * drawn into the sprite whenever the angle changes.
 */
#include <string.h>
#include "hw.h"
#include "game64.h"

#define SPR_TANK_ROW 10

static unsigned char sprite_ox(const Player *p)
{
    return (unsigned char)((24 - tank_info[p->tank].w) / 2);
}

static void spr_set(unsigned char *spr, int x, int y)
{
    if (x < 0 || x > 23 || y < 0 || y > 20) return;
    spr[(unsigned char)y * 3 + ((unsigned char)x >> 3)] |= bit_mask[x & 7];
}

int tur_x, tur_y;

/* turret tip at q = 0 (pivot), 1 (end) or 2 (muzzle) into tur_x / tur_y.
   |cos * len| <= 255 * 18 fits a 16-bit int: no long math needed */
void turret_pos(const Player *p, unsigned char q)
{
    const TankInfo *t = &tank_info[p->tank];
    int len = (int)t->turret_len * (int)q;   /* keep signed: cc65 makes uchar*uchar unsigned */
    tur_x = p->x + t->turret_x + ((icos(p->angle) * len) >> 8);
    tur_y = p->y + t->turret_y - ((isin(p->angle) * len) >> 8);
}

/* move the hardware sprite to the tank position (cheap: used while settling) */
void tank_position(unsigned char i)
{
    const Player *p = &g.players[i];
    int sxp = 24 + p->x - sprite_ox(p);
    unsigned char hi = PEEK(VIC_SPR_HIX), bit = (unsigned char)(1 << i);
    if (sxp < 0) sxp = 0;
    POKE(VIC_SPR_X(i), sxp & 0xFF);
    if (sxp & 0x100) hi |= bit; else hi &= (unsigned char)~bit;
    POKE(VIC_SPR_HIX, hi);
    POKE(VIC_SPR_Y(i), 50 + 16 + p->y - SPR_TANK_ROW);
}

/* parachute (scorchinc 14 x 10), bit 15 = left column */
static const unsigned int chute_rows[10] = {
    0x0780, 0x1FE0, 0x3FF0, 0x7FF8, 0xFFFC, 0x4848, 0x2490, 0x14A0, 0x0B40, 0x0780
};

static unsigned char *ring_spr;
static unsigned char ring_cx, ring_cy, ring_dotted;

static void ring_plot(unsigned char dx, unsigned char dy)
{
    if (ring_dotted && ((dx + dy) & 1)) return;
    spr_set(ring_spr, ring_cx + dx, ring_cy + dy);
    spr_set(ring_spr, ring_cx - dx, ring_cy + dy);
    spr_set(ring_spr, ring_cx + dx, ring_cy - dy);
    spr_set(ring_spr, ring_cx - dx, ring_cy - dy);
}

/* ellipse with half axes a, b around (ring_cx, ring_cy), from the quarter
   circle table, walked along both axes so the steep parts have no gaps */
static void ring(unsigned char a, unsigned char b)
{
    unsigned char k;
    for (k = 0; k <= a; ++k)
        ring_plot(k, (unsigned char)((b * circ_tab[(unsigned char)((k << 6) / a)]) >> 8));
    for (k = 0; k <= b; ++k)
        ring_plot((unsigned char)((a * circ_tab[(unsigned char)((k << 6) / b)]) >> 8), k);
}

/* shield: an ellipse around the tank (two for the heavy shield), dotted
   when less than half of its strength is left; as scorchinc's
   draw_shield, clipped to the 24 x 21 sprite */
static void draw_shield(unsigned char *spr, unsigned char i, unsigned char ox)
{
    static const unsigned char thick[3] = { 1, 3, 5 };
    const Player *p = &g.players[i];
    const TankInfo *t = &tank_info[p->tank];
    unsigned char kind = (unsigned char)(st_shield[i] - 1), a, b;
    a = (unsigned char)((t->w + 5 + thick[kind]) / 2);
    if (a > 11) a = 11;
    b = (unsigned char)((t->h + 5 + thick[kind]) / 2);
    ring_spr = spr;
    ring_cx = (unsigned char)(ox + t->w / 2);
    ring_cy = (unsigned char)(SPR_TANK_ROW + t->h / 2);
    ring_dotted = st_shield_str[i] * 2 < 1000 * (kind + 1);
    ring(a, b);
    if (kind == ITEM_HEAVY_SHIELD) ring((unsigned char)(a - 1), (unsigned char)(b - 1));
}

/* parachute above the turret pivot while falling */
static void draw_chute(unsigned char *spr, const Player *p, unsigned char ox)
{
    const TankInfo *t = &tank_info[p->tank];
    unsigned char r, c, x0 = (unsigned char)(ox + (t->w - 14) / 2);
    int y0 = SPR_TANK_ROW + t->turret_y - 10;
    for (r = 0; r < 10; ++r)
        for (c = 0; c < 14; ++c)
            if (chute_rows[r] & (0x8000u >> c)) spr_set(spr, x0 + c, y0 + r);
}

/* redraw the sprite shape (tank body + turret line, shield, parachute);
   needed when one of them changes */
void tank_update_sprite(unsigned char i)
{
    Player *p = &g.players[i];
    const TankInfo *t = &tank_info[p->tank];
    const unsigned char *body = tank_body[p->tank][0];
    unsigned char *spr = (unsigned char *)SPRDATA + i * 64;
    unsigned char *row = spr + SPR_TANK_ROW * 3;
    unsigned char ox = sprite_ox(p);

    memset(spr, 0, 63);
    sr_src = body;                                  /* body rows, shifted right by */
    sr_dst = row;                                   /* ox to centre the tank (hot.s) */
    sr_h = t->h;
    sr_ox = ox;
    spr_rows();
    /* turret line from the pivot, in sprite coordinates */
    turret_pos(p, 1);
    line_begin(ox + t->turret_x, SPR_TANK_ROW + t->turret_y,
               ox + tur_x - p->x, SPR_TANK_ROW + tur_y - p->y);
    while (line_next()) spr_set(spr, pt_x, pt_y);
    if (st_shield[i]) draw_shield(spr, i, ox);
    if (p->falling == 2) draw_chute(spr, p, ox);
    tank_position(i);
}

void tanks_init_sprites(void)
{
    unsigned char i;
    for (i = 0; i < MAX_PLAYERS; ++i) {
        POKE(SPRPTR + i, SPRBLOCK0 + i);
        POKE(VIC_SPR_COL(i), player_colors[i]);
    }
    POKE(0xD01C, 0);        /* single colour sprites */
    POKE(0xD017, 0);        /* no expansion */
    POKE(0xD01D, 0);
    POKE(0xD01B, 0);        /* sprites in front of the bitmap */
    POKE(VIC_SPR_ENA, 0);
}

void tanks_show(void)
{
    unsigned char i, ena = 0;
    for (i = 0; i < g.nplayers; ++i) {
        if (g.players[i].alive) {
            tank_update_sprite(i);
            ena |= (unsigned char)(1 << i);
        }
    }
    POKE(VIC_SPR_ENA, ena);
}

/*
 * scorchinc place_tanks: shuffle the order and put each tank on the ground.
 * After generation every column is sky above solid ground, so the tank
 * rests on the lowest surface under it; higher ground under the tank is
 * cut away (as the original's row scan does).
 */
void tanks_place(void)
{
    unsigned char slots[MAX_PLAYERS], nslots = g.nplayers, i, k, si, c, c0, c1, top, y_place;
    int x;

    for (i = 0; i < g.nplayers; ++i) slots[i] = i;
    for (i = 0; i < g.nplayers; ++i) {
        Player *p;
        const TankInfo *t;
        si = rnd_n(nslots);
        p = &g.players[slots[si]];
        for (k = si; k + 1 < nslots; ++k) slots[k] = slots[k + 1];
        --nslots;
        t = &tank_info[p->tank];
        x = (FIELD_W * (i + 1)) / (g.nplayers + 1);
        c0 = (unsigned char)(x >> 1);
        c1 = (unsigned char)((x + t->w - 1) >> 1);
        if (c1 > FIELD_COLS - 1) c1 = FIELD_COLS - 1;
        y_place = 0;
        for (c = c0; c <= c1; ++c) {
            bm_x = c;
            top = bm_top();
            if (top > y_place) y_place = top;
        }
        /* clear ground above the resting row under the tank */
        for (c = c0; c <= c1; ++c) {
            bm_x = c;
            bm_v = PIX_SKY;
            for (top = bm_top(); top < y_place; ++top) {
                bm_y = top;
                bm_put();
            }
        }
        p->x = x;
        p->y = (int)y_place - t->h;
    }
}

/* scorchinc settle_one_tank: fall, or slide off edges (not when driving
   with fuel); returns pixels moved. With an armed parachute the tank
   falls under it (p->falling = 2 draws it). */
unsigned int settle_one_tank(unsigned char i, unsigned char animate, unsigned char fuel)
{
    Player *p = &g.players[i];
    const TankInfo *t = &tank_info[p->tank];
    unsigned char base_start = t->left_base;
    unsigned char base_end = t->w - t->right_base;
    signed char direction = 0;
    unsigned int fall = 0, steps;
    signed char st, en;
    unsigned char k;

    if (base_end <= base_start) base_end = base_start + 1;
    p->falling = 0;
    for (steps = 0; steps < FIELD_H * 2; ++steps) {
        st = -1;
        en = -1;
        for (k = base_start; k < base_end; ++k) {
            if (!is_bg(p->x + k, p->y + t->h)) {
                if (st < 0) st = k;
                en = k;
            }
        }
        if (st < 0) {
            if (p->y + t->h >= FIELD_H - 1) break;
            ++p->y;
            if (!p->falling && animate && st_parachute[i] && ITEMS(i, ITEM_PARACHUTE)) {
                p->falling = 2;
                tank_update_sprite(i);
            }
        } else if (fuel) {
            break;
        } else if (2 * st > t->w && direction <= 0 && p->x > 0) {
            --p->x;
            direction = -1;
        } else if (2 * en < t->w && direction >= 0 && p->x + t->w < FIELD_W - 1) {
            ++p->x;
            direction = 1;
        } else {
            break;
        }
        ++fall;
        if (!p->falling) p->falling = 1;
        if (animate) {
            tank_position(i);
            if ((steps & 1) == 0) hw_wait_frame();
        }
    }
    if (p->falling == 2) {
        p->falling = 0;
        tank_update_sprite(i);                  /* fold the parachute */
    }
    p->falling = 0;
    if (animate) tank_position(i);
    return fall;
}

/* falling damage (none under a parachute after more than 5 pixels); the
   shield takes its share, nobody earns money */
static void fall_damage(unsigned char i, unsigned int fall, Player *shooter)
{
    Player *p = &g.players[i];
    if (!fall || parachute_save(i, fall)) return;
    p->power_limit -= shield_absorb(i, (int)fall);
    if (p->power > p->power_limit) p->power = p->power_limit < 0 ? 0 : p->power_limit;
    if (p->power_limit < MIN_POWER) queue_death(i, shooter);
}

/* fuel: drive one logical pixel (climbing one pixel steps), then fall;
   scorchinc game_use_item IT_FUEL. Returns 1 if the tank moved. */
unsigned char fuel_move(unsigned char i, signed char dir)
{
    Player *p = &g.players[i];
    const TankInfo *t = &tank_info[p->tank];
    int ty = p->y + t->h - 1;
    int tx = dir > 0 ? p->x + t->w : p->x - 1;
    int base_x;
    if (!st_fuel[i] || !is_bg(tx + dir, ty - 1)) return 0;
    --st_fuel[i];
    base_x = dir > 0 ? tx - t->right_base : tx + t->left_base;
    if (!is_bg(base_x, ty)) --p->y;
    p->x += dir;
    if (p->x < 0) p->x = 0;
    if (p->x > FIELD_W - t->w - 1) p->x = FIELD_W - t->w - 1;
    tank_position(i);
    fall_damage(i, settle_one_tank(i, 1, 1), 0);
    process_deaths();
    return 1;
}

void settle_tanks(Player *shooter)
{
    unsigned char i;
    for (i = 0; i < g.nplayers; ++i) {
        Player *p = &g.players[i];
        if (!p->alive) continue;
        fall_damage(i, settle_one_tank(i, 1, 0), shooter);
    }
}
