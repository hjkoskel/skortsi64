/*
 * main.c - skortsi64: setup screen, rounds and the turn loop
 *
 * Controls: joystick in port 2 or keyboard.
 *   left/right (CRSR, joystick)  turn the turret
 *   up/down (CRSR, joystick)     power +-10
 *   + / -                        power +-100
 *   fire, SPACE, RETURN          fire
 *   W or F1                      next weapon
 *   I                            inventory and items
 *   S                            statistics
 *   RUN/STOP                     system menu
 */
#include <string.h>
#include "hw.h"
#include "game64.h"

#pragma code-name ("HICODE")       /* runs at $E000, see src/hicopy.s */


/* ------------------------------------------------------------------ */
/* input: keyboard (hw.s scan, IN_* codes) + joystick with auto-repeat */
/* ------------------------------------------------------------------ */

static unsigned char joy_prev, joy_hold;

unsigned char read_input(void)
{
    unsigned char j = hw_key();
    if (j) return j;
    j = hw_joy();
    /* joystick: fire on release-to-press edge, directions repeat while held */
    if ((j & JB_FIRE) && !(joy_prev & JB_FIRE)) { joy_prev = j; return IN_FIRE; }
    if ((j & 0x0F) && (j & 0x0F) == (joy_prev & 0x0F)) ++joy_hold; else joy_hold = 0;
    joy_prev = j;
    if (!(j & 0x0F)) return IN_NONE;
    if (joy_hold != 0 && (joy_hold < 12 || (joy_hold & 1))) return IN_NONE;
    if (j & JB_LEFT) return IN_LEFT;
    if (j & JB_RIGHT) return IN_RIGHT;
    if (j & JB_UP) return IN_UP;
    if (j & JB_DOWN) return IN_DOWN;
    return IN_NONE;
}

void wait_release(void)
{
    while (hw_joy() & JB_FIRE) hw_wait_frame();
    joy_prev = JB_FIRE;
    while (hw_key()) ;
}

/* ------------------------------------------------------------------ */
/* screens                                                             */
/* ------------------------------------------------------------------ */

void text_screen(void)
{
    full_text = 1;              /* first: the raster IRQs then leave */
    POKE(VIC_SPR_ENA, 0);       /*   the sprites off */
    txt_clear(COL_BLUE, COL_LBLUE);
}

/* back from a text screen to the field: the field colours are uniform, so
   they are rebuilt instead of saved (the display is blanked meanwhile) */
static void field_show(void)
{
    screen_off = 1;
    hw_wait_frame();
    txt_clear(COL_BLUE, COL_LBLUE);
    field_colors_restore();
    POKE(VIC_BORDER, g.wall_mode == WALL_NONE ? COL_BLACK : COL_GREY);
    full_text = 0;
    tanks_show();
    hud_draw();
    hw_wait_frame();
    hw_wait_frame();
    screen_off = 0;
}

static unsigned char cfg_players = 2, cfg_ai = 1, cfg_wind = 2, cfg_wall = WALL_NONE, cfg_rounds = 3;
static unsigned char cfg_changing, cfg_unlimited;
static long cfg_cash = 50000L;
static const unsigned char wind_values[4] = { 0, 5, 10, 20 };
static const char *const wind_names[4] = { "none", "light", "normal", "strong" };
static const char *const off_on[2] = { "off", "on" };

enum { S_PLAYERS, S_AI, S_WIND, S_CHANGING, S_WALLS, S_UNLIMITED, S_CASH, S_ROUNDS, S_START, S_HELP, S_COUNT };

/* returns when the player starts a game */
static void setup_screen(void)
{
    static const char *const labels[S_COUNT] = {
        "players", "ai players", "wind", "changing wind", "walls", "unlimited items",
        "initial cash", "rounds", "start game", "keys"
    };
    unsigned char sel = S_START, i, in, row, redraw = 1;
    signed char d;
    text_screen();
    txt_put(1, 15, "skortsi64", COL_YELLOW);
    txt_put(2, 9, "artillery for the c64", COL_LBLUE);
    txt_put(24, 2, "crsr/joystick 2: select, change; fire", COL_LGREY);
    txt_put(23, 12, "m: music on/off", COL_LGREY);
    wait_release();
    for (;;) {
        if (redraw) {
            for (i = 0; i < S_COUNT; ++i) {
                row = (unsigned char)(4 + i * 2);
                txt_fill(row, 6, 30, COL_LBLUE);
                if (sel == i) txt_put_rev(row, 6, labels[i], COL_WHITE);
                else txt_put(row, 6, labels[i], COL_LBLUE);
            }
            txt_num(4, 24, cfg_players, COL_WHITE);
            txt_num(6, 24, cfg_ai, COL_WHITE);
            if (cfg_ai == cfg_players) txt_put(6, 26, "(demo)", COL_LGREY);
            txt_put(8, 24, wind_names[cfg_wind], COL_WHITE);
            txt_put(10, 24, off_on[cfg_changing], COL_WHITE);
            txt_put(12, 24, wall_names[cfg_wall], COL_WHITE);
            txt_put(14, 24, off_on[cfg_unlimited], COL_WHITE);
            txt_put(16, 24, "$", COL_WHITE);
            txt_long(16, 25, cfg_cash, COL_WHITE);
            txt_num(18, 24, cfg_rounds, COL_WHITE);
            redraw = 0;
        }
        hw_wait_frame();
        in = read_input();
        if (in == IN_NONE) continue;
        redraw = 1;
        d = 0;
        switch (in) {
        case IN_UP: sel = (unsigned char)(sel ? sel - 1 : S_COUNT - 1); sfx_play(SFX_MENU_MOVE); break;
        case IN_DOWN: sel = (unsigned char)(sel < S_COUNT - 1 ? sel + 1 : 0); sfx_play(SFX_MENU_MOVE); break;
        case IN_LEFT: case IN_MINUS: d = -1; break;
        case IN_RIGHT: case IN_PLUS: d = 1; break;
        case IN_FIRE:
            if (sel == S_HELP) { help_screen(); setup_screen(); return; }
            if (sel == S_START) { sfx_play(SFX_MENU_SELECT); return; }
            break;
        default: break;
        }
        if (!d) continue;
        sfx_play(SFX_MENU_MOVE);
        switch (sel) {
        case S_PLAYERS:
            cfg_players = (unsigned char)(cfg_players + d < 2 ? 2 : (cfg_players + d > 8 ? 8 : cfg_players + d));
            if (cfg_ai > cfg_players) cfg_ai = cfg_players;
            break;
        case S_AI:
            if (d > 0 ? cfg_ai < cfg_players : cfg_ai > 0) cfg_ai += d;
            break;
        case S_WIND: cfg_wind = (unsigned char)((cfg_wind + d) & 3); break;
        case S_CHANGING: cfg_changing ^= 1; break;
        case S_WALLS: cfg_wall = (unsigned char)((cfg_wall + d + WALL_COUNT) % WALL_COUNT); break;
        case S_UNLIMITED: cfg_unlimited ^= 1; break;
        case S_CASH:
            cfg_cash += d * 10000L;
            if (cfg_cash < 0) cfg_cash = 0;
            if (cfg_cash > 990000L) cfg_cash = 990000L;
            break;
        case S_ROUNDS: cfg_rounds = (unsigned char)(cfg_rounds + d < 1 ? 1 : (cfg_rounds + d > 9 ? 9 : cfg_rounds + d)); break;
        default: break;
        }
    }
}

/* ------------------------------------------------------------------ */
/* rounds                                                              */
/* ------------------------------------------------------------------ */

static unsigned char alive_count(void)
{
    unsigned char i, n = 0;
    for (i = 0; i < g.nplayers; ++i) if (g.players[i].alive) ++n;
    return n;
}

static void new_game(void)
{
    unsigned char i;
    memset(&g, 0, sizeof(g));
    g.nplayers = cfg_players;
    g.max_wind = wind_values[cfg_wind];
    g.wall_mode = cfg_wall;
    g.rounds = cfg_rounds;
    g.initial_cash = cfg_cash;
    g.unlimited = cfg_unlimited;
    g.changing_winds = cfg_changing;
    for (i = 0; i < g.nplayers; ++i) {
        unsigned char humans = (unsigned char)(cfg_players - cfg_ai);
        g.players[i].tank = (unsigned char)(i % NUM_TANKS);
        /* scorchinc: humans first, then Shooter, Cyborg, Killer, Shooter, ... */
        g.players[i].ai = i < humans ? AI_HUMAN : (unsigned char)(AI_SHOOTER + (i - humans) % 3);
    }
    stock_new_game();
    shop_all(1);
}

static void random_wind(void)
{
    g.wind = g.max_wind ? (signed char)(rnd_n((unsigned char)(g.max_wind * 2 + 1)) - g.max_wind) : 0;
}

static void new_round(void)
{
    unsigned char i;
    ++g.round;
    g.round_over = 0;
    random_wind();
    g.active_wall = g.wall_mode == WALL_RANDOM ? (unsigned char)(WALL_CONCRETE + rnd_n(5)) : g.wall_mode;
    stock_new_round();
    for (i = 0; i < g.nplayers; ++i) {
        Player *p = &g.players[i];
        p->alive = 1;
        p->kills = 0;
        p->power_limit = MAX_POWER;
        p->power = START_POWER;
        p->angle = (i * 2 < g.nplayers) ? START_ANGLE : 150;
        if (!weapon_usable(i, p->weapon)) p->weapon = 0;
    }
    text_screen();
    txt_put(12, 13, "building terrain", COL_LBLUE);
    terrain_new_round();
    tanks_place();
    clouds_new_round();
    auto_defense_phase();
    g.active = 0;
    set_message("new round.");
    field_show();
    sfx_play(SFX_NEW_ROUND);
}

static void next_turn(void)
{
    if (alive_count() <= 1) {
        g.round_over = 1;
        return;
    }
    do {
        g.active = (unsigned char)((g.active + 1) % g.nplayers);
    } while (!g.players[g.active].alive);
    if (g.changing_winds) random_wind();
}

/* the system menu during a round; returns 0 to quit the game */
static unsigned char menu_in_game(void)
{
    unsigned char r = system_menu(), i;
    if (r == SYS_QUIT) return 0;
    field_show();
    if (r == SYS_MASS_KILL) {
        for (i = 0; i < g.nplayers; ++i) queue_death(i, 0);
        process_deaths();
        g.round_over = 1;
    }
    return 1;
}

/* returns 0 when the player quits to the setup screen */
static unsigned char play_round(void)
{
    unsigned char in, dirty = 1, gun = 0, drive = 0;    /* gun: turret sprite out of date */
    new_round();
    for (;;) {
        Player *p = &g.players[g.active];
        if (g.round_over) {
            unsigned char k;
            for (k = 0; k < 75; ++k) hw_wait_frame();
            return 1;
        }
        if (p->ai) {
            unsigned char k;
            set_message("thinking...");
            hud_draw();
            for (k = 0; k < 25; ++k) {
                hw_wait_frame();
                if (hw_key() == IN_STOP && !menu_in_game()) return 0;
            }
            if (g.round_over) continue;
            ai_turn();
            set_message("firing...");
            hud_draw();
            fire_shot();
            next_turn();
            dirty = 1;
            continue;
        }
        if (dirty) {
            hud_draw();
            dirty = 0;
        }
        hw_wait_frame();
        in = read_input();
        /* While turning, only the angle number changes: the turret sprite
           (about one frame of work) is redrawn once the turn is released. */
        if (gun && key_held != IN_LEFT && key_held != IN_RIGHT
            && !(hw_joy() & (JB_LEFT | JB_RIGHT))) {
            tank_update_sprite(g.active);
            gun = 0;
        }
        if (in == IN_NONE) continue;
        if (drive) {                            /* driving with fuel */
            if (in == IN_LEFT || in == IN_RIGHT) {
                fuel_move(g.active, in == IN_LEFT ? -1 : 1);
                if (!p->alive) next_turn();
                else if (st_fuel[g.active]) continue;
            }
            drive = 0;
            set_message("");
            dirty = 1;
            continue;
        }
        switch (in) {
        case IN_LEFT: p->angle = (p->angle + 1) % 180; gun = 1; hud_angle(); break;
        case IN_RIGHT: p->angle = (p->angle + 179) % 180; gun = 1; hud_angle(); break;
        case IN_UP: p->power += 10; if (p->power > p->power_limit) p->power = p->power_limit; hud_power(); break;
        case IN_DOWN: p->power -= 10; if (p->power < 0) p->power = 0; hud_power(); break;
        case IN_PLUS: p->power += 100; if (p->power > p->power_limit) p->power = p->power_limit; hud_power(); break;
        case IN_MINUS: p->power -= 100; if (p->power < 0) p->power = 0; hud_power(); break;
        case IN_WEAPON: p->weapon = next_weapon(g.active, p->weapon); sfx_play(SFX_WEAPON); dirty = 1; break;
        case IN_ITEMS:
            drive = inventory_screen(g.active, 0);
            if (drive) set_message("drive: crsr, fire: stop");
            field_show();
            gun = 0;
            break;
        case IN_STATS:
            stats_screen();
            field_show();
            gun = 0;
            break;
        case IN_STOP:
            if (!menu_in_game()) return 0;
            gun = 0;
            break;
        case IN_FIRE:
            if (gun) { tank_update_sprite(g.active); gun = 0; }
            dirty = 1;
            set_message("firing...");
            hud_draw();
            fire_shot();
            next_turn();
            wait_release();
            break;
        default: break;
        }
    }
}

int main(void)
{
    music_init();                       /* before the IRQ can play it */
    hw_init();
    if (!hw_pal) {                      /* timing, physics and sound are PAL */
        text_screen();
        txt_put(11, 6, "skortsi64 needs a pal c64.", COL_WHITE);
        txt_put(13, 4, "on ntsc it would run too fast", COL_LBLUE);
        txt_put(14, 4, "and play out of tune.", COL_LBLUE);
        for (;;) ;
    }
    bm_init();
    sfx_init();
    tanks_init_sprites();
    rnd_seed((unsigned int)(PEEK(0xD012) | (PEEK(0xDC04) << 8)) ^ 0x5A17u);
    for (;;) {
        setup_screen();
        rnd_seed(rnd() ^ ((unsigned int)PEEK(0xD012) << 8) ^ frame_count);
        new_game();
        for (;;) {
            unsigned char shop;
            if (!play_round()) break;
            shop = round_end_screen();
            if (g.round >= g.rounds) break;
            shop_all(shop);
        }
    }
    return 0;
}
