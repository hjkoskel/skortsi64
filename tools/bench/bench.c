/*
 * bench.c - CPU benchmark for skortsi64 (built only by tools/bench.py)
 *
 * The benchmark build replaces main.c (and leaves out the menus in ui.c)
 * with this file and patches
 * hw_wait_frame() to return at once, so the numbers are pure CPU work
 * (plus the raster IRQ, which is the same for every build).
 *
 * Every workload starts from the same seed and the same terrain, so two
 * builds that behave the same do exactly the same work.
 *
 * Timing: CIA 2 timer A counts system cycles down from $FFFF, timer B
 * counts timer A underflows: together a 32-bit cycle counter.
 * Results: 32-bit little-endian cycle counts at $0340 + 4 * workload,
 * a 16-bit checksum of the outcome (terrain bitmap and player state) at
 * $03A0 + 2 * workload (24 workloads), then $5A at $033F when finished. Equal checksums
 * mean two builds produced the same game result.
 * The deepest C stack use over all workloads (bytes) is at $03E0: the free
 * stack area is filled with $A5 at the start and checked at the end.
 */
#include <string.h>
#include "hw.h"
#include "game64.h"
#include "weapons.h"

#define RESULTS ((unsigned long *)0x0340)
#define DONE    (*(volatile unsigned char *)0x033F)
#define SUMS    ((unsigned int *)0x03A0)
#define STACK_USE (*(unsigned int *)0x03E0)
#define STACK_TOP 0xD000u              /* __MAIN_START__ + __MAIN_SIZE__ */

extern unsigned char _BSS_RUN__[], _BSS_SIZE__[];   /* from the linker */
#define STACK_BOTTOM ((unsigned int)_BSS_RUN__ + (unsigned int)_BSS_SIZE__)

/* checksum of the field bitmap and the players' position, health, state */
static unsigned int outcome(void)
{
    const unsigned char *b = (const unsigned char *)FIELD_BASE;
    unsigned int s = 0, n;
    unsigned char i;
    for (n = 0; n < FIELD_ROWS / 8 * 320; ++n) s = ((s << 1) | (s >> 15)) ^ b[n];
    for (i = 0; i < g.nplayers; ++i) {
        const Player *p = &g.players[i];
        s = ((s << 3) | (s >> 13)) ^ (unsigned int)p->x ^ ((unsigned int)p->y << 7)
            ^ (unsigned int)p->power_limit ^ ((unsigned int)p->alive << 12);
    }
    return s;
}

static void timer_start(void)
{
    POKE(0xDD0E, 0x00);                 /* stop timer A */
    POKE(0xDD0F, 0x00);                 /* stop timer B */
    POKE(0xDD04, 0xFF);                 /* latches: $FFFF */
    POKE(0xDD05, 0xFF);
    POKE(0xDD06, 0xFF);
    POKE(0xDD07, 0xFF);
    POKE(0xDD0F, 0x50);                 /* B: load latch, count A underflows */
    POKE(0xDD0E, 0x10);                 /* A: load latch */
    POKE(0xDD0F, 0x41);                 /* B: start, count A underflows */
    POKE(0xDD0E, 0x01);                 /* A: start, continuous, count cycles */
}

static unsigned long timer_stop(void)
{
    unsigned int a, b;
    POKE(0xDD0E, 0x00);                 /* stop A (B stops counting with it) */
    a = PEEK(0xDD04) | (PEEK(0xDD05) << 8);
    b = PEEK(0xDD06) | (PEEK(0xDD07) << 8);
    return ((unsigned long)(0xFFFFu - b) << 16) | (0xFFFFu - a);
}

static void setup_game(void)
{
    unsigned char i;
    memset(&g, 0, sizeof(g));
    g.nplayers = 4;
    g.max_wind = 5;
    g.wind = 3;
    g.wall_mode = WALL_NONE;
    g.rounds = 1;
    for (i = 0; i < 4; ++i) {
        g.players[i].tank = i;
        g.players[i].ai = (unsigned char)(AI_SHOOTER + i % 3);
    }
}

static void fresh_round(void)
{
    unsigned char i;
    rnd_seed(0x2468u);
    for (i = 0; i < g.nplayers; ++i) {
        Player *p = &g.players[i];
        p->alive = 1;
        p->falling = 0;
        p->power_limit = MAX_POWER;
        p->power = 400;
        p->angle = i * 2 < g.nplayers ? 50 : 130;
        p->weapon = 0;
    }
    terrain_new_round();
    field_colors_restore();
    tanks_place();
    full_text = 0;
    tanks_show();
}

/* weapons fired by player 0 from a fresh round */
static const unsigned char bench_weapons[9] = { 0, 2, 3, 5, 9, 10, 12, 14, 16 };

static const unsigned char more_weapons[3] = { 13, 15, 17 };
static const unsigned char favourites[6] = { 3, 5, 10, 14, 2, 8 };

/* shots into the walls: wall mode, weapon, angle, power */
static const unsigned char wall_shots[6][4] = {
    { WALL_WRAP,     0, 30, 95 },        /* power in units of 10 */
    { WALL_RUBBER,   0, 70, 99 },
    { WALL_PADDED,   0, 30, 90 },
    { WALL_SPRING,   0, 75, 80 },
    { WALL_CONCRETE, 0, 25, 99 },
    { WALL_RUBBER,  10, 60, 70 }
};

int main(void)
{
    unsigned char i, n = 0;
    unsigned char *s;
    memset((void *)STACK_BOTTOM, 0xA5, STACK_TOP - 16 - STACK_BOTTOM);  /* only argc/argv are above */
    hw_init();
    bm_init();
    sfx_init();
    tanks_init_sprites();
    setup_game();
    DONE = 0;
    memset(SUMS, 0, 2 * 24);

    /* 0: terrain generation and tank placement */
    rnd_seed(0x2468u);
    timer_start();
    fresh_round();
    RESULTS[n] = timer_stop();
    SUMS[n++] = outcome();

    /* 1: AI thinking, 8 turns */
    timer_start();
    for (i = 0; i < 8; ++i) {
        g.active = (unsigned char)(i & 3);
        ai_turn();
    }
    RESULTS[n] = timer_stop();
    for (i = 0; i < 4; ++i)             /* the AI's choices are its outcome */
        SUMS[n] = (SUMS[n] << 5) ^ (unsigned int)g.players[i].angle ^ ((unsigned int)g.players[i].power << 3)
                  ^ g.players[i].weapon;
    ++n;

    /* 2..10: one shot per weapon */
    for (i = 0; i < sizeof(bench_weapons); ++i) {
        fresh_round();
        g.active = 0;
        g.players[0].weapon = bench_weapons[i];
        timer_start();
        fire_shot();
        RESULTS[n] = timer_stop();
        SUMS[n++] = outcome();
    }

    /* 11..16: wall bounces, wrap and concrete */
    for (i = 0; i < 6; ++i) {
        g.wall_mode = wall_shots[i][0];
        fresh_round();
        g.active = 0;
        g.players[0].weapon = wall_shots[i][1];
        g.players[0].angle = wall_shots[i][2];
        g.players[0].power = wall_shots[i][3] * 10;
        timer_start();
        fire_shot();
        RESULTS[n] = timer_stop();
        SUMS[n++] = outcome();
    }
    g.wall_mode = WALL_NONE;

    /* 17..19: hot napalm, death head, plasma blast */
    for (i = 0; i < sizeof(more_weapons); ++i) {
        fresh_round();
        g.active = 0;
        g.players[0].weapon = more_weapons[i];
        timer_start();
        fire_shot();
        RESULTS[n] = timer_stop();
        SUMS[n++] = outcome();
    }

    /* 20: AI shopping for every AI type, then item use and money */
    fresh_round();
    g.initial_cash = 250000L;
    timer_start();
    stock_new_game();
    for (i = 0; i < 4; ++i) ai_shop(i);
    for (i = 0; i < 4; ++i) {
        auto_defend_ai(i);
        apply_damage(i, 450, &g.players[(i + 1) & 3]);
        use_item(i, ITEM_BATTERY);
        use_item(i, ITEM_TRACER);
        g.players[i].weapon = ai_pick_weapon(i, favourites);
        use_ammo(i);
        g.players[i].weapon = next_weapon(i, g.players[i].weapon);
        parachute_save(i, 20);
        tracer_shot(i);
    }
    record_kill(&g.players[1], &g.players[2]);
    record_kill(&g.players[3], &g.players[3]);
    g.unlimited = 1;
    stock_new_round();
    g.unlimited = 0;
    RESULTS[n] = timer_stop();
    for (s = (unsigned char *)&stock; s < (unsigned char *)&stock + sizeof(stock); ++s)
        SUMS[n] = ((SUMS[n] << 1) | (SUMS[n] >> 15)) ^ *s;
    for (i = 0; i < 4; ++i)
        SUMS[n] = (SUMS[n] << 3) ^ (unsigned int)g.players[i].power ^ (unsigned int)g.players[i].power_limit
                  ^ g.players[i].weapon ^ ((unsigned int)g.players[i].kills << 8) ^ (rnd() & 0x0F);
    ++n;

    /* 21: driving with fuel, left then right (climbing, falling) */
    g.initial_cash = 0;
    stock_new_game();
    fresh_round();
    g.active = 0;
    st_fuel[0] = 300;
    timer_start();
    for (i = 0; i < 60; ++i) fuel_move(0, -1);
    for (i = 0; i < 90; ++i) fuel_move(0, 1);
    RESULTS[n] = timer_stop();
    SUMS[n++] = outcome() ^ st_fuel[0];

    /* 22: a nuke among tanks with parachutes, one with a heavy shield */
    fresh_round();
    for (i = 0; i < 4; ++i) {
        st_parachute[i] = 1;
        ITEMS(i, ITEM_PARACHUTE) = 2;
    }
    st_shield[1] = 3;
    st_shield_str[1] = 3000;
    g.active = 0;
    g.players[0].weapon = 2;
    g.players[0].angle = 70;
    g.players[0].power = 350;
    timer_start();
    fire_shot();
    RESULTS[n] = timer_stop();
    SUMS[n] = outcome() ^ st_shield_str[1];
    for (i = 0; i < 4; ++i) SUMS[n] = (SUMS[n] << 2) ^ ITEMS(i, ITEM_PARACHUTE) ^ g.players[i].power;
    ++n;

    /* 23: tank sprite shapes: every tank, turret angles, the shield
       rings (full and weak) and the parachute */
    timer_start();
    for (i = 0; i < 24; ++i) {
        unsigned char k = i & 3;
        const unsigned char *b = (const unsigned char *)SPRDATA + k * 64;
        g.players[k].tank = (unsigned char)(i % 6);
        g.players[k].angle = 7 * i + 3;
        st_shield[k] = (unsigned char)(i & 3);
        st_shield_str[k] = (i & 4) ? 400 + 100 * k : 2500;
        g.players[k].falling = (unsigned char)((i >> 3) & 2);
        tank_update_sprite(k);
        for (n = 0; n < 63; ++n) SUMS[23] = ((SUMS[23] << 1) | (SUMS[23] >> 15)) ^ b[n];
    }
    RESULTS[23] = timer_stop();
    n = 24;

    for (s = (unsigned char *)STACK_BOTTOM; *s == 0xA5; ++s) ;
    STACK_USE = STACK_TOP - (unsigned int)s;
    DONE = 0x5A;
    for (;;) ;
    return 0;
}
