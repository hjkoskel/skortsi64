/*
 * REFERENCE ONLY: replaced by src/shot.s, not built. Kept to show the
 * logic the assembly version follows step by step.
 *
 * shot.c - firing, projectile physics, walls, explosions, damage, sound
 *
 * Physics (C64PORTPLAN.md 5.2): positions in 1/256 logical pixels, one
 * "tick" per frame = 0.2 time units of Skortsi (two of its 0.1 steps).
 *   per tick: x += vx + wind;  y += dy;  dy += G
 * This reproduces Skortsi's closed-form parabola with additions only.
 */
#include <stddef.h>
#include <string.h>
#include "hw.h"
#include "game64.h"
#include "weapons.h"

#define WIND_TICK   20          /* 0.4 * 0.2 * 256 per wind unit */
#define MAX_TICKS   900

const Weapon weapons[NUM_WEAPONS] = {
    { "missile",      WK_SIMPLE,  5,   0 },
    { "baby nuke",    WK_SIMPLE, 30,   0 },
    { "nuke",         WK_SIMPLE, 50,   0 },
    { "sand bomb",    WK_SAND,   30,   0 },
    { "baby roller",  WK_ROLLER,  8,   0 },
    { "roller",       WK_ROLLER, 15,   0 },
    { "heavy roller", WK_ROLLER, 28,   0 },
    { "baby digger",  WK_DIGGER, 12,   4 },     /* param: walker steps / 20 */
    { "digger",       WK_DIGGER, 19,  12 },
    { "heavy digger", WK_DIGGER, 27,  19 },
    { "funky bomb",   WK_FUNKY,  19,   6 },     /* param: particles */
    { "funky nuke",   WK_FUNKY,  31,  10 },
    { "napalm",       WK_NAPALM, 31,  28 },     /* param: napalm cells */
    { "hot napalm",   WK_NAPALM, 63,  84 },
    { "mirv",         WK_MIRV,   13,   5 },     /* param: warheads */
    { "death head",   WK_MIRV,   28,   9 },
    { "laser",        WK_LASER,  12,   0 },
    { "plasma blast", WK_PLASMA, 36,   0 }
};

int shot_wind;
unsigned char shot_wall;
int hit_x, hit_y;
unsigned char explode_fast;

/* ------------------------------------------------------------------ */
/* sound: direct SID writes (a full effect driver is milestone 8)      */
/* ------------------------------------------------------------------ */

/* sid_trigger: weapons.s */

void sfx_init(void)
{
    memset((void *)0xD400, 0, 24);
    POKE(SID_VOLUME, 0x0F);
}

void sfx_fire(void)        { sid_trigger(0, 0x80, 0x2800, 0x06, 0x00); }
void sfx_blip(void)        { sid_trigger(0, 0x40, 0x3A8A, 0x02, 0x00); }
void sfx_boom(unsigned char big)
{
    sid_trigger(1, 0x80, big ? 0x0600 : 0x0C00, big ? 0x0B : 0x09, 0x00);
}
static void sfx_bounce(void) { sid_trigger(2, 0x10, 0x2400, 0x04, 0x00); }
static void sfx_die(void)    { sid_trigger(2, 0x20, 0x0400, 0x0A, 0x00); }

/* ------------------------------------------------------------------ */
/* dots: projectiles drawn into the bitmap with save-under             */
/* ------------------------------------------------------------------ */

/* cell_color, dot_show, dot_erase, dots_erase: hot.s */


/* ------------------------------------------------------------------ */
/* collisions                                                          */
/* ------------------------------------------------------------------ */

/* hot.s (tank_at_pt) reads Player, Game and TankInfo by fixed offsets */
/* compile-time check: a == b, else "size of array is invalid"
   (cc65 does not fold comparisons here, so integer division does it) */
#define SAME_SIZE(name, a, b) typedef char name[((a) / (b)) * ((b) / (a))]
SAME_SIZE(check_player, sizeof(Player), 17);
SAME_SIZE(check_game, offsetof(Game, nplayers), 8 * 17);
SAME_SIZE(check_tankinfo, sizeof(TankInfo), 7);
SAME_SIZE(check_proj, sizeof(Proj), 23);

int tanks_top;                   /* highest turret row of any tank: no tank above it (hot.s) */

void update_tanks_top(void)
{
    unsigned char i;
    tanks_top = FIELD_H;
    for (i = 0; i < g.nplayers; ++i)
        if (g.players[i].alive && g.players[i].y - 12 < tanks_top) tanks_top = g.players[i].y - 12;
}

/* solid_at, line_begin and the shot-path test (intersect) are in hot.s,
   as part of proj_step; points come out in pt_x/pt_y (zero page) */

/* ------------------------------------------------------------------ */
/* damage                                                              */
/* ------------------------------------------------------------------ */

static unsigned char death_queue[MAX_PLAYERS], death_shooter[MAX_PLAYERS], deaths;

void queue_death(unsigned char i, Player *shooter)
{
    Player *p = &g.players[i];
    if (!p->alive) return;
    p->alive = 0;
    record_kill(shooter, p);
    death_queue[deaths] = i;
    death_shooter[deaths] = shooter ? (unsigned char)(shooter - g.players) : 0xFF;
    ++deaths;
}

/* damage after the shield's share; the shooter earns $10 per point dealt
   to others */
void apply_damage(unsigned char i, int dmg, Player *shooter)
{
    Player *p = &g.players[i];
    if (dmg <= 0 || !p->alive) return;
    dmg = shield_absorb(i, dmg);
    p->power_limit -= dmg;
    if (p->power > p->power_limit) p->power = p->power_limit < 0 ? 0 : p->power_limit;
    if (shooter && shooter != p) record_gain((unsigned char)(shooter - g.players), 10L * dmg);
    if (p->power_limit < MIN_POWER) queue_death(i, shooter);
}

void tank_center(const Player *p, int *x, int *y)
{
    *x = p->x + tank_info[p->tank].w / 2;
    *y = p->y + tank_info[p->tank].h / 2;
}

/* scorchinc round_damage: full damage on a direct hit, else by the distance
   to the nearest corner (the one on the blast's side: a single square root) */
int round_damage(const Player *p, int x, int y, unsigned char radius)
{
    const TankInfo *t = &tank_info[p->tank];
    int lx = p->x, rx = p->x + t->w, uy, ly = p->y + t->h, dx, dy;
    unsigned int d, splash = (unsigned int)radius + radius / 50;   /* 1.02 * r */

    turret_pos(p, 1);
    uy = tur_y;
    if (x >= lx && x <= rx && y >= uy && y <= ly) return p->power_limit;
    dx = (x < (lx + rx) / 2 ? lx : rx) - x;
    dy = (y < (uy + ly) / 2 ? uy : ly) - y;
    if (dx < 0) dx = -dx;
    if (dy < 0) dy = -dy;
    if (dx >= (int)splash || dy >= (int)splash) return 0;        /* far: no square root */
    d = isqrt32((unsigned int)(dx * dx + dy * dy));              /* < 2 * 61^2: fits 16 bits */
    if (d >= splash) return 0;
    return MAX_POWER - (int)(1000u * d / splash);
}

/* scale10: damage multiplier in tenths (10 = normal); immune is not hurt */
void damage_players(int x, int y, unsigned char radius, Player *shooter,
                    const Player *immune, unsigned char scale10)
{
    unsigned char i;
    for (i = 0; i < g.nplayers; ++i) {
        Player *p = &g.players[i];
        if (!p->alive || p == immune) continue;
        apply_damage(i, (int)((long)round_damage(p, x, y, radius) * scale10 / 10), shooter);
    }
}


/* ------------------------------------------------------------------ */
/* explosion: growing %11 fireball with colour RAM cycling, then crater */
/* ------------------------------------------------------------------ */

unsigned char span_b[64];      /* read by disc_fill (hot.s) */

/* half widths of a circle per row; additions only (h^2 and d^2 kept incrementally) */
static void circle_spans(unsigned char *span, unsigned char r)
{
    unsigned int rr = (unsigned int)r * r, hh = rr, dd = 0;
    unsigned char h = r, d;
    for (d = 0; ; ++d) {
        while (h && hh + dd > rr) { hh -= 2u * h - 1; --h; }
        span[d] = h;
        if (d == r) break;
        dd += 2u * d + 1;
    }
}

/* color_box: hot.s */

/* several impacts at once (MIRV, funky): fireballs grow together, then one
   collapse and one settle for all of them (scorchinc explode_many) */
void explode_many(const int *xs, const int *ys, unsigned char n, unsigned char radius, Player *shooter)
{
    static const unsigned char boom_colors[6] = {
        COL_YELLOW, COL_WHITE, COL_YELLOW, COL_LRED, COL_ORANGE, COL_RED
    };
    unsigned char r, step, frame = 0, i, k;
    int x, y, minx, maxx, maxy;

    if (n == 0) return;
    if (radius > 60) radius = 60;
    sfx_boom(radius >= 30);
    step = (unsigned char)(explode_fast ? radius / 4 + 1 : (radius < 8 ? 1 : radius / 8));
    for (r = step; ; r += step) {
        if (r > radius) r = radius;
        circle_spans(span_b, r);
        for (k = 0; k < n; ++k) {
            disc_fill(xs[k], ys[k], r, PIX_FX);
            color_box(xs[k], ys[k], r, boom_colors[frame]);
        }
        if (++frame == 6) frame = 0;    /* colour cycle; no division */
        hw_wait_frame();
        if (r >= radius) break;
    }
    for (i = explode_fast ? 2 : 0; i < 3; ++i) {    /* fade */
        for (k = 0; k < n; ++k)
            color_box(xs[k], ys[k], radius, i == 0 ? COL_LRED : (i == 1 ? COL_RED : COL_BROWN));
        hw_wait_frame();
        hw_wait_frame();
    }
    /* craters and damage */
    minx = maxx = xs[0];
    maxy = ys[0];
    for (k = 0; k < n; ++k) {
        x = xs[k];
        y = ys[k];
        disc_fill(x, y, radius, PIX_SKY);
        color_box(x, y, radius, COL_ORANGE);
        damage_players(x, y, radius, shooter, 0, 10);
        if (x < minx) minx = x;
        if (x > maxx) maxx = x;
        if (y > maxy) maxy = y;
    }
    drop_range(minx - (int)radius, maxx + (int)radius, maxy + (int)radius + 1);
    settle_tanks(shooter);
}

void explode(int x, int y, unsigned char radius, Player *shooter)
{
    explode_many(&x, &y, 1, radius, shooter);
}

/* tank deaths can kill other tanks: handled with a queue, not recursion */
void process_deaths(void)
{
    static const unsigned char death_radius[3] = { 10, 30, 50 };
    unsigned char head = 0, i, s;
    while (head < deaths) {
        Player *p;
        int cx, cy;
        i = death_queue[head];
        s = death_shooter[head];
        ++head;
        p = &g.players[i];
        POKE(VIC_SPR_ENA, PEEK(VIC_SPR_ENA) & ~(1 << i));
        sfx_die();
        tank_center(p, &cx, &cy);
        explode(cx, cy, death_radius[rnd_n(3)], s == 0xFF ? 0 : &g.players[s]);
    }
    deaths = 0;
}

/* ------------------------------------------------------------------ */
/* projectile stepping with walls (scorchinc resolve_wall)             */
/* ------------------------------------------------------------------ */

static int scale256(int v, int num)    /* v * num / 256 */
{
    return (int)(((long)v * num) / 256);
}


/* launch(): fastmath.s */

/* proj_step (hot.s) calls this when a shot leaves the field (sides or top)
   with walls on: wrap, bounce or stop at concrete. Works on the new
   position pm_x/pm_y; returns PS_FLY to go on with the (moved) point. */
unsigned char proj_wall(Proj *pr)
{
    int nx = pm_x, ny = pm_y;
    unsigned char wall = shot_wall;

    if (wall == WALL_WRAP) {
        if (nx < 0 || nx >= FIELD_W) {
            pr->px += nx < 0 ? (long)FIELD_W << 8 : -((long)FIELD_W << 8);
            nx = (int)(pr->px >> 8);
            pr->prev_x = nx;
            pr->prev_y = ny;
        }
    } else {
        if (++pr->events > 64) return PS_GONE;
        if (wall == WALL_CONCRETE) {
            hit_x = nx < 0 ? 0 : (nx >= FIELD_W ? FIELD_W - 1 : nx);
            hit_y = ny < 0 ? 0 : ny;
            return PS_HIT;
        }
        sfx_bounce();
        if (nx < 0 || nx >= FIELD_W) {
            nx = nx < 0 ? 0 : FIELD_W - 1;
            pr->px = (long)nx << 8;
            pr->vx = -pr->vx;
            if (wall == WALL_PADDED) { pr->vx = scale256(pr->vx, 141); pr->dy = scale256(pr->dy, 192); }
            else if (wall == WALL_SPRING) pr->vx = scale256(pr->vx, 302);
        }
        if (ny < 0) {
            ny = 0;
            pr->py = 0;
            pr->dy = -pr->dy;
            if (wall == WALL_PADDED) { pr->dy = scale256(pr->dy, 141); pr->vx = scale256(pr->vx, 192); }
            else if (wall == WALL_SPRING) pr->dy = scale256(pr->dy, 302);
        }
        pr->prev_x = nx;
        pr->prev_y = ny;
    }
    pm_x = nx;
    pm_y = ny;
    return PS_FLY;
}

/* proj_step: hot.s */

/* ------------------------------------------------------------------ */
/* firing                                                              */
/* ------------------------------------------------------------------ */

/* tracer: the step's path as trail pixels (they behave like sky) */
static void trail(const Proj *pr)
{
    line_begin(pr->prev_x, pr->prev_y, pr->x, pr->y);
    while (line_next()) {
        if (pt_x < 0 || pt_x >= FIELD_W || pt_y < 0 || pt_y >= FIELD_H) continue;
        bm_x = (unsigned char)(pt_x >> 1);
        bm_y = (unsigned char)pt_y;
        if (bm_get() != PIX_SKY) continue;
        bm_v = PIX_TRAIL;
        bm_put();
    }
}

static unsigned char random_wall(void)
{
    return (unsigned char)(WALL_CONCRETE + rnd_n(5));
}

void fire_shot(void)
{
    Player *p = &g.players[g.active];
    const Weapon *w = &weapons[p->weapon];
    Proj pr;
    int x, y;
    unsigned char st = PS_FLY, trace;

    shot_wall = g.wall_mode == WALL_ERRATIC ? random_wall() :
                (g.wall_mode == WALL_RANDOM ? g.active_wall : g.wall_mode);
    g.active_wall = shot_wall;
    shot_wind = g.wind * WIND_TICK;
    set_message("turn complete.");
    use_ammo(g.active);

    if (w->kind == WK_LASER) { fire_laser(p); process_deaths(); return; }
    if (w->kind == WK_PLASMA) { fire_plasma(p, w); process_deaths(); return; }

    sfx_fire();
    trace = tracer_shot(g.active);
    turret_pos(p, 2);
    x = tur_x;
    y = tur_y;
    launch(p->power, p->angle);
    proj_init(&pr, x, y, ln_vx, ln_dy);
    update_tanks_top();

    while (pr.ticks < MAX_TICKS) {
        /* the dot is a solid (%11) pixel: remove it before testing the path */
        dot_erase(0);
        st = proj_step(&pr, 1);
        if (st != PS_FLY) break;
        if (trace) trail(&pr);
        if (w->kind == WK_MIRV && pr.ticks > 2 && pr.dy > 0) {
            fire_mirv(p, w, &pr);
            process_deaths();
            return;
        }
        dot_draw(0, pr.x, pr.y, COL_WHITE);
        hw_wait_frame();
    }
    dot_erase(0);
    if (st != PS_HIT) {
        set_message("missile left the field.");
        return;
    }
    switch (w->kind) {
    case WK_SAND: sand_bomb(hit_x, hit_y, p); break;
    case WK_ROLLER: roller(hit_x, hit_y, pr.vx, w, p); break;
    case WK_DIGGER: digger(hit_x, hit_y, w, p); break;
    case WK_FUNKY: funky(hit_x, hit_y, w, p); break;
    case WK_NAPALM: napalm(hit_x, hit_y, w, p); break;
    default: explode(hit_x, hit_y, w->radius, p); break;
    }
    process_deaths();
}
