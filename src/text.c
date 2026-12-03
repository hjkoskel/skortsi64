/*
 * text.c - text output with the C64 character ROM, and the 2-row HUD
 *
 * cc65 stores string literals as PETSCII. Letters of either case are shown
 * as the uppercase ROM letters (the conversion is in src/textout.s).
 */
#include <stddef.h>
#include <string.h>
#include "hw.h"
#include "game64.h"
#include "weapons.h"

void txt_clear(unsigned char bg, unsigned char fg)
{
    memset((void *)SCREEN, 0x20, 1000);
    memset((void *)CRAM, fg, 1000);
    hud_bg = bg;
    POKE(VIC_BORDER, bg == COL_BLUE ? COL_LBLUE : bg);
}

/* txt_put, txt_put_rev, txt_fill, txt_num: src/textout.s */

/* the game state and names (here rather than in main.c, so that the
   benchmark build can leave main.c and ui.c out) */
Game g;

const unsigned char player_colors[MAX_PLAYERS] = {
    COL_LRED, COL_YELLOW, COL_WHITE, COL_GREEN, COL_CYAN, COL_LBLUE, COL_LGREEN, COL_PURPLE
};
const char *const wall_names[WALL_COUNT] = {
    "none", "concrete", "padded", "rubber", "spring", "wraparound", "random", "erratic"
};

/* also used by hud_draw in src/textout.s */
const char *const ai_names[4] = { "player", "shooter", "cyborg", "killer" };

/* struct layout that src/textout.s relies on (cc65 cannot compare in
   #if, so a wrong size gives an array of size 0: a compile error) */
#define SAME_SIZE(name, a, b) typedef char name[((a) / (b)) * ((b) / (a))]
SAME_SIZE(t_pl_size, sizeof(Player), 17);
SAME_SIZE(t_pl_angle, offsetof(Player, angle), 8);
SAME_SIZE(t_pl_power, offsetof(Player, power), 10);
SAME_SIZE(t_pl_limit, offsetof(Player, power_limit), 12);
SAME_SIZE(t_pl_weapon, offsetof(Player, weapon), 14);
SAME_SIZE(t_pl_ai, offsetof(Player, ai), 16);
SAME_SIZE(t_g_active, offsetof(Game, active), 137);
SAME_SIZE(t_g_wind, offsetof(Game, wind), 138);
SAME_SIZE(t_g_rounds, offsetof(Game, rounds), 142);
SAME_SIZE(t_g_round, offsetof(Game, round), 143);
SAME_SIZE(t_g_message, offsetof(Game, message), 146);
SAME_SIZE(t_weapon, sizeof(Weapon), 5);
/* game.inc / items.s / weapons.s */
SAME_SIZE(t_g_cash, offsetof(Game, initial_cash), 187);
SAME_SIZE(t_g_unlimited, offsetof(Game, unlimited), 191);
SAME_SIZE(t_proj, sizeof(Proj), 23);
SAME_SIZE(t_st_earned, offsetof(Stocks, earned), 32);
SAME_SIZE(t_st_kills, offsetof(Stocks, kills), 96);
SAME_SIZE(t_st_fuel, offsetof(Stocks, fuel), 112);
SAME_SIZE(t_st_shield, offsetof(Stocks, shield), 128);
SAME_SIZE(t_st_str, offsetof(Stocks, shield_str), 136);
SAME_SIZE(t_st_para, offsetof(Stocks, parachute), 152);
SAME_SIZE(t_st_tracer, offsetof(Stocks, tracer), 160);
SAME_SIZE(t_st_ammo, offsetof(Stocks, ammo), 168);
SAME_SIZE(t_st_items, offsetof(Stocks, items), 312);
SAME_SIZE(t_st_size, sizeof(Stocks), 384);
SAME_SIZE(t_ti_size, sizeof(TankInfo), 7);
SAME_SIZE(t_g_nplayers, offsetof(Game, nplayers), 136);
SAME_SIZE(t_g_wall_mode, offsetof(Game, wall_mode), 140);
SAME_SIZE(t_g_active_wall, offsetof(Game, active_wall), 141);
SAME_SIZE(t_pl_wins, offsetof(Player, wins), 15);

void set_message(const char *s)
{
    strncpy(g.message, s, 40);
    g.message[40] = 0;
}

/* hud_draw, hud_power, hud_angle: src/textout.s */
