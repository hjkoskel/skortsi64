/*
 * ai.c - computer players (Shooter, Cyborg, Killer), C64PORTPLAN.md 10.2
 *
 * Aiming is mostly analytic. The tick physics of shot.c has an exact closed
 * form: after n ticks  y(n) = y0 + n*dy0 + G*n*(n-1)/2  and  x(n) = x0 + n*v,
 * so the landing point at the target's height needs one square root. For a
 * few angles the power is found by bisection on that formula, then one real
 * simulation (no drawing) checks that terrain does not block the shot.
 */
#include "hw.h"
#include "game64.h"
#include "weapons.h"

#pragma code-name ("HICODE")       /* runs at $E000, see src/hicopy.s */

#define WIND_TICK 20
#define SIM_TICKS 400
#define NO_LAND   (-30000)        /* shot never comes down to the target height (fastmath.s too) */

/* per AI type: aim error (degrees, power) and favourite weapons */
static const unsigned char err_angle[3] = { 3, 2, 0 };
static const unsigned char err_power[3] = { 35, 18, 0 };
static const unsigned char arsenal[3][6] = {
    { 0, 0, 0, 1, 4, 3 },           /* Shooter: missiles, baby nuke, baby roller, sand */
    { 1, 5, 10, 14, 12, 8 },        /* Cyborg: baby nuke, roller, funky, mirv, napalm, digger */
    { 2, 6, 11, 15, 13, 2 }         /* Killer: nuke, heavy roller, funky nuke, death head, hot napalm */
};

static Player *me;
static int tx, ty;                  /* target point (enemy tank centre) */

/* closed-form landing x (logical px) at height ty, or NO_LAND: land_x in
   fastmath.s; its angle, turret tip and height difference are set once
   per angle in solve_power */
extern int lx_angle, lx_x0, lx_h;
int land_x(int power);

/* power that lands closest to tx for this angle (bisection) */
static int solve_power(int angle)
{
    int lo = 50, hi = me->power_limit, mid, best = -1, x, bestd = 32767, d;
    unsigned char k;
    signed char dir = tx >= me->x ? 1 : -1;
    me->angle = angle;
    turret_pos(me, 2);                  /* the tip does not depend on power */
    lx_angle = angle;
    lx_x0 = tur_x;
    lx_h = tur_y - ty;
    for (k = 0; k < 11; ++k) {
        mid = (lo + hi) / 2;
        x = land_x(mid);
        if (x == NO_LAND) { lo = mid; continue; }          /* too weak to come down there */
        d = x - tx;
        if (d < 0) d = -d;
        if (d < bestd) { bestd = d; best = mid; }
        if ((dir > 0 && x < tx) || (dir < 0 && x > tx)) lo = mid;  /* short: more power */
        else hi = mid;
    }
    return best;
}

/* real flight without drawing: 1 and hit_x/hit_y on impact */
static unsigned char simulate(int angle, int power)
{
    Proj pr;
    unsigned char st;
    me->angle = angle;
    launch(power, angle);
    turret_pos(me, 2);
    proj_init(&pr, tur_x, tur_y, ln_vx, ln_dy);
    while (pr.ticks < SIM_TICKS) {
        st = proj_step(&pr, PH_POINT);
        if (st == PS_HIT) return 1;
        if (st == PS_GONE) return 0;
    }
    return 0;
}

static unsigned char pick_target(void)
{
    unsigned char i, best = 0xFF, n = 0, pick;
    int bestv = 32767, v, mx, my, cx, cy;
    tank_center(me, &mx, &my);
    if (me->ai == AI_SHOOTER) {                     /* random enemy */
        for (i = 0; i < g.nplayers; ++i) if (g.players[i].alive && &g.players[i] != me) ++n;
        pick = rnd_n(n);
        for (i = 0; i < g.nplayers; ++i) {
            if (!g.players[i].alive || &g.players[i] == me) continue;
            if (pick-- == 0) return i;
        }
        return 0xFF;
    }
    for (i = 0; i < g.nplayers; ++i) {
        Player *t = &g.players[i];
        if (!t->alive || t == me) continue;
        tank_center(t, &cx, &cy);
        /* Cyborg: nearest; Killer: weakest */
        v = me->ai == AI_KILLER ? t->power_limit : (cx > mx ? cx - mx : mx - cx);
        if (v < bestv) { bestv = v; best = i; }
    }
    return best;
}

void ai_turn(void)
{
    static const signed char angles[6] = { 20, 35, 45, 55, 65, 75 };
    const Weapon *w;
    unsigned char t, i, type;
    int a, pw, best_a, best_p = -1, d, best_d = 32767, mx, my, hx, hy, safe;

    me = &g.players[g.active];
    ai_defend(g.active);                /* drone up, shield on */
    type = (unsigned char)(me->ai - 1);
    shot_wind = g.wind * WIND_TICK;
    shot_wall = g.wall_mode == WALL_RANDOM ? g.active_wall : (g.wall_mode == WALL_ERRATIC ? WALL_NONE : g.wall_mode);
    update_tanks_top();

    me->weapon = ai_pick_weapon(g.active, arsenal[type]);
    w = &weapons[me->weapon];
    /* keep-away distance: spreading weapons reach far beyond their radius */
    safe = w->kind == WK_FUNKY ? 70 : (w->kind == WK_NAPALM ? 50 : (w->kind == WK_ROLLER ? 45 :
           (int)(w->radius < 8 ? 8 : w->radius) + 10));

    t = pick_target();
    if (t == 0xFF) return;
    tank_center(&g.players[t], &tx, &ty);
    tank_center(me, &mx, &my);
    best_a = tx >= mx ? 45 : 135;

    for (i = 0; i < 6; ++i) {
        a = tx >= mx ? angles[i] : 180 - angles[i];
        pw = solve_power(a);
        tank_update_sprite(g.active);              /* the turret sweeps while thinking */
        hw_wait_frame();
        if (pw < 0) continue;
        if (!simulate(a, pw)) continue;
        hx = hit_x;
        hy = hit_y;
        /* never aim at our own feet */
        d = hx - mx;
        if (d < 0) d = -d;
        if (d < safe && hy - my < safe && my - hy < safe) continue;
        d = (hx > tx ? hx - tx : tx - hx) + (hy > ty ? hy - ty : ty - hy);
        if (d < best_d) { best_d = d; best_a = a; best_p = pw; }
    }
    if (best_p < 0) {                               /* nothing clean: a lob toward the target */
        best_p = solve_power(best_a);
        if (best_p < 0) best_p = me->power_limit;
    }

    /* aim error by personality */
    if (err_angle[type]) best_a += (int)rnd_n((unsigned char)(err_angle[type] * 2 + 1)) - (int)err_angle[type];
    if (err_power[type]) best_p += (int)rnd_n((unsigned char)(err_power[type] * 2 + 1)) - (int)err_power[type];
    if (best_a < 0) best_a = 0;
    if (best_a > 179) best_a = 179;
    if (best_p < 0) best_p = 0;
    if (best_p > me->power_limit) best_p = me->power_limit;
    me->angle = best_a;
    me->power = best_p;
    tank_update_sprite(g.active);
}
