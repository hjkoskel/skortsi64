/*
 * REFERENCE ONLY: replaced by src/weapons.s, not built. Kept to show the
 * logic the assembly version follows step by step.
 *
 * weapons.c - special weapons (ported from scorchinc game.c)
 *
 * The C64 versions keep the game logic and use cheap effects
 * (C64PORTPLAN.md 6.4): colour RAM cycling instead of pixel fire, raster
 * sky flashes instead of plasma blobs, short explosions for cluster weapons.
 */
#include <string.h>
#include "hw.h"
#include "game64.h"
#include "weapons.h"

/* set a terrain pixel; off-screen steps wrap to >= 160 / 184 and are ignored */
static void put(unsigned char c, unsigned char r, unsigned char v)
{
    if (c >= FIELD_COLS || r >= FIELD_ROWS) return;
    bm_x = c;
    bm_y = r;
    bm_v = v;
    bm_put();
}

static void drop_cols(int c0, int c1, int ybot)
{
    drop_range(c0 * 2, c1 * 2 + 1, ybot);
}

/* ------------------------------------------------------------------ */
/* sand bomb: a growing cone of loose sand above the impact            */
/* ------------------------------------------------------------------ */

void sand_bomb(int x, int y, Player *shooter)
{
    unsigned char lines = 0, k;
    int cur = 3, yl = y, xx;

    sid_trigger(1, 0x80, 0x5000, 0x0A, 0x00);
    while (yl >= 0 && lines < 100) {
        for (k = 0; k < 8 && yl >= 0 && lines < 100; ++k) {
            for (xx = x - cur / 2; xx <= x + cur / 2; xx += 2) {
                if (xx >= 0 && xx < FIELD_W && (rnd() & 0x0F) < 6) put((unsigned char)(xx >> 1), (unsigned char)yl, PIX_GROUND);
            }
            ++lines;
            --yl;
            ++cur;
        }
        hw_wait_frame();
    }
    drop_range(x - cur / 2 - 2, x + cur / 2 + 2, FIELD_H - 1);   /* sand can fall below the impact */
    settle_tanks(shooter);
}

/* ------------------------------------------------------------------ */
/* rollers: roll downhill from the impact, explode at a stop or tank   */
/* ------------------------------------------------------------------ */

static unsigned char column_free(int cx, int y)
{
    int yy;
    for (yy = y - 2; yy < y + 2; ++yy) if (!is_bg(cx, yy)) return 0;
    return 1;
}

static unsigned char roller_hits_tank(int x, int y)
{
    unsigned char i;
    for (i = 0; i < g.nplayers; ++i) {
        const Player *p = &g.players[i];
        const TankInfo *t = &tank_info[p->tank];
        if (!p->alive) continue;
        if (x + 2 >= p->x && x - 2 < p->x + t->w && y + 2 >= p->y && y - 2 < p->y + t->h) return 1;
    }
    return 0;
}

void roller(int x, int y, int vx, const Weapon *w, Player *shooter)
{
    signed char dir = 0;
    unsigned int ticks;
    unsigned char i, falling, np = 1;
    int px[2], py[2];

    y -= 2;
    px[0] = x;
    py[0] = y;
    sid_trigger(2, 0x10, 0x0900, 0x0B, 0x00);
    for (ticks = 0; ticks < 520; ++ticks) {
        dot_erase(0);                       /* our own dot must not block us */
        falling = 1;
        for (i = 0; i < 4 && falling; ++i) falling = is_bg(x - 2 + i, y + 2);
        if (falling) {
            ++y;
        } else if (dir == 0) {
            if (vx < 0) dir = column_free(x - 2, y) ? -1 : (column_free(x + 2, y) ? 1 : 0);
            else dir = column_free(x + 2, y) ? 1 : (column_free(x - 2, y) ? -1 : 0);
            x += dir;
        } else if (column_free(x + dir * 3, y)) {
            x += dir;
        } else {
            break;
        }
        if ((px[np - 1] == x && py[np - 1] == y) || (np > 1 && px[0] == x && py[0] == y)) break;
        if (np < 2) { px[np] = x; py[np] = y; ++np; }
        else { px[0] = px[1]; py[0] = py[1]; px[1] = x; py[1] = y; }
        if (roller_hits_tank(x, y) || y >= FIELD_H - 1) break;
        dot_draw(0, x, y - 1, COL_WHITE);
        hw_wait_frame();
    }
    dot_erase(0);
    explode(x, y, w->radius, shooter);
}

/* ------------------------------------------------------------------ */
/* diggers: random walkers that tunnel through the ground              */
/* ------------------------------------------------------------------ */

/* clear a plus-shaped brush; c, r always on screen */
/* brush (tunnel pixel and its four neighbours): hot.s */

static unsigned char is_ground_c(unsigned char c, unsigned char r)
{
    bm_x = c;
    bm_y = r;
    return bm_get() == PIX_GROUND;
}

void digger(int x, int y, const Weapon *w, Player *shooter)
{
    unsigned char xs[10], ys[10], i, k;
    unsigned int steps = 0, total = (unsigned int)w->param * 20u;
    unsigned char c = (unsigned char)(x >> 1), r = (unsigned char)(y >= FIELD_H ? FIELD_H - 1 : y);
    unsigned char minc = c, maxc = c, maxr = r;

    for (i = 0; i < 10; ++i) { xs[i] = c; ys[i] = r; }
    sid_trigger(2, 0x40, 0x0500, 0x0C, 0x00);
    while (steps < total) {
        for (k = 0, i = 0; k < 60 && steps < total; ++k, i = (unsigned char)(i == 9 ? 0 : i + 1)) {
            /* i = k % 10, without a division */
            switch (rnd() & 3) {
            case 0: if (xs[i] < FIELD_COLS - 1 && is_ground_c(xs[i] + 1, ys[i])) { ++xs[i]; ++steps; } break;
            case 1: if (xs[i] > 0 && is_ground_c(xs[i] - 1, ys[i])) { --xs[i]; ++steps; } break;
            case 2: if (ys[i] > 1 && is_ground_c(xs[i], ys[i] - 2)) { --ys[i]; ++steps; } break;
            default: if (ys[i] < FIELD_ROWS - 2) ++ys[i]; ++steps; break;
            }
            if (xs[i] < minc) minc = xs[i];
            if (xs[i] > maxc) maxc = xs[i];
            if (ys[i] > maxr) maxr = ys[i];
            brush(xs[i], ys[i]);
        }
        hw_wait_frame();
    }
    drop_cols((int)minc - 2, (int)maxc + 2, (int)maxr + 2);
    settle_tanks(shooter);
}

/* ------------------------------------------------------------------ */
/* cluster flights shared by funky bombs and MIRVs                     */
/* ------------------------------------------------------------------ */

#define MAX_PARTS 12
static Proj parts[MAX_PARTS];
static unsigned char part_done[MAX_PARTS];
static int imp_x[MAX_PARTS], imp_y[MAX_PARTS];
static unsigned char nimp;

static void fly_cluster(unsigned char n, unsigned char safe_ticks, const unsigned char *colors)
{
    unsigned char i, active = n, st;
    nimp = 0;
    update_tanks_top();
    memset(part_done, 0, sizeof(part_done));
    while (active) {
        dots_erase();
        for (i = 0; i < n; ++i) {
            if (part_done[i]) continue;
            st = proj_step(&parts[i], parts[i].ticks >= safe_ticks ? PH_POINT : PH_NONE);
            if (st == PS_FLY) continue;
            part_done[i] = 1;
            --active;
            if (st == PS_HIT) {
                imp_x[nimp] = hit_x;
                imp_y[nimp] = hit_y;
                ++nimp;
            }
        }
        for (i = 0; i < n; ++i)
            if (!part_done[i]) dot_draw(i, parts[i].x, parts[i].y, colors[i % 6]);
        hw_wait_frame();
    }
    dots_erase();
}

static void explode_impacts(unsigned char radius, Player *shooter)
{
    explode_fast = 1;
    explode_many(imp_x, imp_y, nimp, radius, shooter);
    explode_fast = 0;
}

static const unsigned char funky_colors[6] = {
    COL_LRED, COL_YELLOW, COL_WHITE, COL_LGREEN, COL_CYAN, COL_LBLUE
};

void funky(int x, int y, const Weapon *w, Player *shooter)
{
    unsigned char i, n = w->param;

    sid_trigger(0, 0x10, 0x2C00, 0x0A, 0x00);
    for (i = 0; i < n; ++i) {
        launch((int)(rnd() % 500u), 20 + rnd_n(140));
        proj_init(&parts[i], x, y - 2, ln_vx, ln_dy);
    }
    fly_cluster(n, 3, funky_colors);
    explode_impacts(15, shooter);
    explode(x, y, (unsigned char)(n * 5), shooter);
}

void fire_mirv(Player *p, const Weapon *w, Proj *m)
{
    static const unsigned char mirv_colors[6] = {
        COL_WHITE, COL_YELLOW, COL_WHITE, COL_YELLOW, COL_WHITE, COL_YELLOW
    };
    unsigned char i, n = w->param;
    int spread = 102;                       /* 2 px/t between warheads, per tick */
    int vx = m->vx - spread * (int)n / 2;

    dot_erase(0);
    sid_trigger(0, 0x40, 0x5000, 0x05, 0x00);
    for (i = 0; i < n; ++i) {
        proj_init(&parts[i], m->x, m->y, vx, G_TICK / 2);
        parts[i].events = m->events;
        vx += spread;
    }
    fly_cluster(n, 0, mirv_colors);
    explode_impacts(w->radius, p);
}

/* ------------------------------------------------------------------ */
/* napalm: burning liquid that flows downhill                          */
/* ------------------------------------------------------------------ */

#define NAP_MAX   84
#define FRONT_MAX 64             /* power of two (ring buffer mask) */
#define FLAME_MAX 200

static unsigned char nap_c[NAP_MAX], nap_r[NAP_MAX], nap_n;
static unsigned char fr_x[FRONT_MAX], fr_y[FRONT_MAX], fr_l[FRONT_MAX], fr_r[FRONT_MAX];
static unsigned char fr_head, fr_count;
static unsigned char fl_c[FLAME_MAX], fl_r[FLAME_MAX], fl_v[FLAME_MAX], fl_n;

/* grid helpers on unsigned char coordinates: a step off the left/top edge
   wraps to 255, so one comparison per axis is the whole bounds check */
static unsigned char cell(unsigned char c, unsigned char r)
{
    if (c >= FIELD_COLS || r >= FIELD_ROWS) return PIX_GROUND;
    bm_x = c;
    bm_y = r;
    return bm_get();
}

static unsigned char nap_add(unsigned char c, unsigned char r, unsigned char force)
{
    unsigned char v = cell(c, r);
    if (c >= FIELD_COLS || r >= FIELD_ROWS || nap_n >= NAP_MAX || v == PIX_FX) return 0;
    if (!force && v >= PIX_GROUND) return 0;
    bm_v = PIX_FX;
    bm_put();                           /* bm_x, bm_y still set by cell() */
    nap_c[nap_n] = c;
    nap_r[nap_n] = r;
    ++nap_n;
    return 1;
}

static void front_push(unsigned char x, unsigned char y, unsigned char l, unsigned char r)
{
    unsigned char idx;
    if (fr_count >= FRONT_MAX) return;
    idx = (unsigned char)((fr_head + fr_count) & (FRONT_MAX - 1));
    fr_x[idx] = x;
    fr_y[idx] = y;
    fr_l[idx] = l;
    fr_r[idx] = r;
    ++fr_count;
}

static unsigned char find_edge(unsigned char *ox, unsigned char *oy)
{
    static const signed char dc[4] = { 0, -1, 1, 0 }, dr[4] = { 1, 0, 0, -1 };
    unsigned char i, k, c, r;
    for (i = 0; i < nap_n; ++i) {
        for (k = 0; k < 4; ++k) {
            c = (unsigned char)(nap_c[i] + dc[k]);
            r = (unsigned char)(nap_r[i] + dr[k]);
            if (cell(c, r) < PIX_GROUND) { *ox = c; *oy = r; return 1; }
        }
    }
    return 0;
}

static void flames_erase(void)
{
    while (fl_n) {
        --fl_n;
        bm_x = fl_c[fl_n];
        bm_y = fl_r[fl_n];
        bm_v = fl_v[fl_n];
        bm_put();
    }
}

void napalm(int x, int y, const Weapon *w, Player *shooter)
{
    static const unsigned char fire_colors[4] = { COL_YELLOW, COL_ORANGE, COL_LRED, COL_RED };
    unsigned char budget = w->param, hot = budget > 40;
    unsigned char used = 1, i, k, h, ex, ey, frame, burn = hot ? 60 : 40;
    unsigned int attempts = 0, max_attempts = budget * 12u;
    unsigned char sc = (unsigned char)(x >> 1);
    unsigned char sy = (unsigned char)(y >= FIELD_H ? FIELD_H - 1 : (y < 0 ? 0 : y));
    unsigned char minc, maxc, minr, maxr, row;
    int cx, cy, dx, dy;

    nap_n = 0;
    fr_head = fr_count = 0;
    nap_add(sc, sy, 1);
    front_push(sc, sy, sc, sc);
    put(sc - 1, sy, PIX_SKY);
    put(sc + 1, sy, PIX_SKY);
    put(sc, sy - 1, PIX_SKY);

    /* spread (scorchinc frontier algorithm, in terrain columns) */
    while (used < budget && attempts++ < max_attempts) {
        if (fr_count == 0) {
            if (!find_edge(&ex, &ey)) break;
            if (nap_add(ex, ey, 0)) ++used;
            front_push(ex, ey, ex, ex);
        }
        for (k = 0; k < 4 && fr_count && used < budget; ++k) {
            unsigned char lx = fr_x[fr_head], ly = fr_y[fr_head], ll = fr_l[fr_head], lr = fr_r[fr_head];
            unsigned char expanded = 0;
            fr_head = (unsigned char)((fr_head + 1) & (FRONT_MAX - 1));
            --fr_count;
            if (cell(ll, ly + 1) < PIX_GROUND) {
                if (nap_add(ll, ly + 1, 0)) { front_push(ll, ly + 1, ll, ll); ++used; }
            } else if (cell(lr, ly + 1) < PIX_GROUND) {
                if (nap_add(lr, ly + 1, 0)) { front_push(lr, ly + 1, lr, lr); ++used; }
            } else {
                if (nap_add(ll - 1, ly, 0)) { --ll; ++used; expanded = 1; }
                if (used < budget && nap_add(lr + 1, ly, 0)) { ++lr; ++used; expanded = 1; }
                if (!expanded && cell(lx, ly - 1) < PIX_GROUND && nap_add(lx, ly - 1, 0)) {
                    front_push(lx, ly - 1, lx, lx);
                    ++used;
                    expanded = 1;
                }
                if (expanded) front_push(lx, ly, ll, lr);
            }
        }
        hw_wait_frame();
    }
    if (nap_n == 0) return;

    minc = maxc = nap_c[0];
    minr = maxr = nap_r[0];
    for (i = 1; i < nap_n; ++i) {
        if (nap_c[i] < minc) minc = nap_c[i];
        if (nap_c[i] > maxc) maxc = nap_c[i];
        if (nap_r[i] < minr) minr = nap_r[i];
        if (nap_r[i] > maxr) maxr = nap_r[i];
    }

    /* burn: flickering flames above the surface, colour RAM cycling */
    sid_trigger(1, 0x80, 0x3000, 0x0D, 0x00);
    fl_n = 0;
    for (frame = 0; frame < burn; ++frame) {
        flames_erase();
        bm_v = PIX_FX;
        for (i = 0; i < nap_n; ++i) {
            unsigned char r = nap_r[i], v;
            bm_x = nap_c[i];                                   /* cells are always on screen */
            if (r > 0) {
                bm_y = r - 1;
                if (bm_get() == PIX_FX) continue;              /* only the surface burns */
            }
            h = (unsigned char)(rnd() & (hot ? 7 : 3));
            for (k = 1; k <= h && fl_n < FLAME_MAX && r >= k; ++k) {
                bm_y = r - k;
                v = bm_get();
                if (v >= PIX_GROUND) break;
                fl_c[fl_n] = bm_x;
                fl_r[fl_n] = bm_y;
                fl_v[fl_n] = v;
                ++fl_n;
                bm_put();
            }
        }
        for (row = (unsigned char)((minr + 16 > 8 ? minr + 16 - 8 : 16) >> 3); row <= ((maxr + 16) >> 3) && row < 25; ++row) {
            unsigned char c0 = minc >> 2, c1 = maxc >> 2;
            if (row < 2) continue;
            memset((unsigned char *)CRAM + row * 40 + c0, fire_colors[(frame + row) & 3], c1 - c0 + 1);
        }
        hw_wait_frame();
        if ((frame & 7) == 0) sid_trigger(1, 0x80, 0x2800 + (rnd() & 0x0FFF), 0x0A, 0x00);
    }
    flames_erase();

    /* damage: scorchinc damage_napalm (sum of (200 - d^2)^2 over cells within
       d^2 <= 200 of the tank centre); only near cells need any math */
    for (i = 0; i < g.nplayers; ++i) {
        unsigned long dmg = 0;
        if (!g.players[i].alive) continue;
        tank_center(&g.players[i], &cx, &cy);
        for (k = 0; k < nap_n; ++k) {
            dx = cx - (nap_c[k] * 2 + 1);
            dy = cy - nap_r[k];
            if (dx < -14 || dx > 14 || dy < -14 || dy > 14) continue;
            dx = dx * dx + dy * dy;
            if (dx <= 200) dmg += (unsigned int)((200 - dx) * (200 - dx));
        }
        apply_damage(i, (int)(dmg / (hot ? 625u : 1000u)), shooter);
    }

    for (i = 0; i < nap_n; ++i) put(nap_c[i], nap_r[i], PIX_SKY);
    for (row = 2; row < 25; ++row)
        memset((unsigned char *)CRAM + row * 40 + (minc >> 2), COL_ORANGE, (maxc >> 2) - (minc >> 2) + 1);
    drop_cols((int)minc - 1, (int)maxc + 1, (int)maxr + 1);
    settle_tanks(shooter);
}

/* ------------------------------------------------------------------ */
/* laser: a straight beam that cuts terrain and burns tanks            */
/* ------------------------------------------------------------------ */

static unsigned int beam_dist[MAX_PLAYERS];   /* closest beam point to each tank centre */
static unsigned char beam_hit[MAX_PLAYERS];

void fire_laser(Player *p)
{
    static const unsigned char beam_colors[4] = { COL_WHITE, COL_YELLOW, COL_LRED, COL_YELLOW };
    int x0, y0, x1, y1, ex, ey, minx, maxx, maxy, cx, cy, dx, dy;
    int range = (int)((long)p->power * 36 / 100);
    unsigned char i, pass;

    if (range < 32) range = 32;
    turret_pos(p, 2);
    x0 = ex = minx = maxx = tur_x;
    y0 = ey = maxy = tur_y;
    x1 = x0 + (int)(((long)icos(p->angle) * range) >> 8);
    y1 = y0 - (int)(((long)isin(p->angle) * range) >> 8);
    for (i = 0; i < MAX_PLAYERS; ++i) { beam_dist[i] = 0xFFFF; beam_hit[i] = 0; }

    /* pass 0: draw the beam, clip it, measure tanks; passes 1-16: flash; 17: carve */
    sid_trigger(0, 0x20, 0x6000, 0x09, 0x00);
    for (pass = 0; pass < 18; ++pass) {
        line_begin(x0, y0, pass ? ex : x1, pass ? ey : y1);
        while (line_next()) {
            if (pt_x < 0 || pt_x >= FIELD_W || pt_y < 0 || pt_y >= FIELD_H) break;
            if (pass == 0) {
                ex = pt_x;
                ey = pt_y;
                if (pt_x < minx) minx = pt_x;
                if (pt_x > maxx) maxx = pt_x;
                if (pt_y > maxy) maxy = pt_y;
                put((unsigned char)(pt_x >> 1), (unsigned char)pt_y, PIX_FX);
                for (i = 0; i < g.nplayers; ++i) {
                    const Player *t = &g.players[i];
                    const TankInfo *ti = &tank_info[t->tank];
                    if (!t->alive) continue;
                    tank_center(t, &cx, &cy);
                    dx = pt_x > cx ? pt_x - cx : cx - pt_x;
                    dy = pt_y > cy ? pt_y - cy : cy - pt_y;
                    /* inside the tank's box (+1 px): hit */
                    if (dx <= ti->w / 2 + 1 && dy <= ti->h / 2 + 1) beam_hit[i] = 1;
                    /* distance estimate: max + min / 2 */
                    dx = dx > dy ? dx + dy / 2 : dy + dx / 2;
                    if ((unsigned int)dx < beam_dist[i]) beam_dist[i] = dx;
                }
            } else if (pass < 17) {
                *cell_color((unsigned char)(pt_x >> 1), (unsigned char)pt_y) = beam_colors[pass & 3];
            } else {
                fill_span(pt_x - 1, pt_x + 1, pt_y - 1, PIX_SKY);
                fill_span(pt_x - 1, pt_x + 1, pt_y, PIX_SKY);
                fill_span(pt_x - 1, pt_x + 1, pt_y + 1, PIX_SKY);
                *cell_color((unsigned char)(pt_x >> 1), (unsigned char)pt_y) = COL_ORANGE;
            }
        }
        if (pass && pass < 17) hw_wait_frame();
    }

    /* scorchinc: max(500, 880 - distance from the tank centre to the beam * 24) */
    for (i = 0; i < g.nplayers; ++i)
        if (beam_hit[i]) apply_damage(i, beam_dist[i] >= 16 ? 500 : 880 - (int)(beam_dist[i] * 24), p);
    drop_range(minx - 3, maxx + 3, maxy + 2);
    settle_tanks(p);
}

/* ------------------------------------------------------------------ */
/* plasma blast: a flash around the shooter that hurts everyone else   */
/* ------------------------------------------------------------------ */

void fire_plasma(Player *p, const Weapon *w)
{
    static const unsigned char flash[8] = {
        COL_WHITE, COL_YELLOW, COL_LRED, COL_RED, COL_LRED, COL_RED, COL_BROWN, COL_BLACK
    };
    unsigned char saved[23], saved_count = band_count, frame, border = PEEK(VIC_BORDER);
    int cx, cy;

    memcpy(saved, sky_band, 23);
    tank_center(p, &cx, &cy);
    sid_trigger(1, 0x40, 0x0300, 0x0C, 0x00);
    sid_trigger(2, 0x80, 0x0800, 0x0C, 0x00);
    for (frame = 0; frame < 48; ++frame) {
        unsigned char c = flash[(frame >> 1) & 7];
        if (frame >= 40) c = flash[7];
        sky_band[0] = c;
        band_count = 1;
        POKE(VIC_BORDER, flash[(frame + 3) & 7]);
        POKE(VIC_SPR_COL(g.active), (frame & 2) ? COL_WHITE : player_colors[g.active]);
        hw_wait_frame();
    }
    memcpy(sky_band, saved, 23);
    band_count = saved_count;
    POKE(VIC_BORDER, border);
    POKE(VIC_SPR_COL(g.active), player_colors[g.active]);
    damage_players(cx, cy, w->radius, p, p, 24);
    settle_tanks(p);
}
