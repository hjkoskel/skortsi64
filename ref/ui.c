/*
 * REFERENCE ONLY: replaced by src/ui.s, not built. Kept to show the
 * logic the assembly version follows step by step.
 *
 * ui.c - text-mode screens: statistics and round end, shop, inventory,
 *        system menu, help (scorchinc ui.c)
 *
 * All screens are full-screen text (40 x 25, ROM font). The shop and the
 * inventory share one scrolling list: 20 rows on screen, and a cursor move
 * without scrolling redraws only the two rows that change.
 */
#include <string.h>
#include "hw.h"
#include "game64.h"
#include "weapons.h"

/* ------------------------------------------------------------------ */
/* shared                                                              */
/* ------------------------------------------------------------------ */

static unsigned char menu_input(void)
{
    unsigned char in;
    do {
        hw_wait_frame();
        in = read_input();
    } while (in == IN_NONE);
    return in;
}

static void money(unsigned char row, unsigned char col, long v, unsigned char color)
{
    txt_put(row, col, "$", color);
    txt_long(row, (unsigned char)(col + 1), v, color);
}

/* title line: "<title> <player name>" and the player's cash on the right */
static void title(const char *s, unsigned char i)
{
    text_screen();
    txt_put(0, 1, s, COL_YELLOW);
    txt_player(0, (unsigned char)(strlen(s) + 2), i);
}

/* scrolling list: rows LIST_ROW0.. on screen, list_fn draws entry k */
#define LIST_ROW0 3
#define LIST_ROWS 20
static unsigned char list_n, list_top, list_sel;
static void (*list_fn)(unsigned char k, unsigned char row, unsigned char color);

static void list_row(unsigned char k)
{
    unsigned char row;
    if (k < list_top || k >= list_top + LIST_ROWS) return;
    row = (unsigned char)(LIST_ROW0 + k - list_top);
    txt_fill(row, 0, 40, COL_LBLUE);
    if (k >= list_n) return;
    list_fn(k, row, k == list_sel ? COL_WHITE : COL_LBLUE);
    if (k == list_sel) txt_put(row, 0, ">", COL_YELLOW);
}

static void list_draw(void)
{
    unsigned char k;
    for (k = 0; k < LIST_ROWS; ++k) list_row(list_top + k);
}

static void list_start(unsigned char n)
{
    list_n = n;
    list_top = list_sel = 0;
    list_draw();
}

/* cursor up/down; returns 1 if the input was a cursor move */
static unsigned char list_move(unsigned char in)
{
    unsigned char old = list_sel;
    if (in == IN_UP) {
        if (list_sel) --list_sel;
    } else if (in == IN_DOWN) {
        if (list_sel + 1 < list_n) ++list_sel;
    } else {
        return 0;
    }
    if (list_sel < list_top) {
        list_top = list_sel;
        list_draw();
    } else if (list_sel >= list_top + LIST_ROWS) {
        list_top = (unsigned char)(list_sel - LIST_ROWS + 1);
        list_draw();
    } else {
        list_row(old);
        list_row(list_sel);
    }
    return 1;
}

/* ------------------------------------------------------------------ */
/* statistics                                                          */
/* ------------------------------------------------------------------ */

/* players by money earned this round, then kills */
static void stats_table(unsigned char row)
{
    unsigned char order[MAX_PLAYERS], i, j, a, b, r, c;
    for (i = 0; i < g.nplayers; ++i) order[i] = i;
    for (i = 1; i < g.nplayers; ++i) {
        for (j = i; j; --j) {
            a = order[j - 1];
            b = order[j];
            if (st_earned[b] < st_earned[a] ||
                (st_earned[b] == st_earned[a] && g.players[b].kills <= g.players[a].kills)) break;
            order[j - 1] = b;
            order[j] = a;
        }
    }
    txt_put(row, 12, "round", COL_LGREY);
    txt_put(row, 27, "game", COL_LGREY);
    txt_put((unsigned char)(row + 1), 0, " player   kills gain    kills  gain", COL_WHITE);
    for (i = 0; i < g.nplayers; ++i) {
        r = (unsigned char)(row + 3 + i);
        a = order[i];
        c = g.players[a].alive ? COL_LBLUE : COL_GREY;
        txt_player(r, 1, a);
        txt_num(r, 10, g.players[a].kills, c);
        txt_long(r, 16, st_earned[a], c);
        txt_num(r, 24, st_kills[a], c);
        txt_long(r, 31, st_gain[a], c);
    }
}

void stats_screen(void)
{
    text_screen();
    txt_put(1, 1, "statistics", COL_YELLOW);
    stats_table(4);
    txt_put(24, 1, "fire: back", COL_LGREY);
    wait_release();
    while (menu_input() != IN_FIRE) ;
}

/* returns 1 if the players want to go shopping */
unsigned char round_end_screen(void)
{
    unsigned char i, winner = 0xFF, demo = 1, shop = 0, can_shop = 0, last = g.round >= g.rounds, in;
    unsigned int t;
    for (i = 0; i < g.nplayers; ++i) {
        if (g.players[i].alive) winner = i;
        if (!g.players[i].ai) demo = 0;
    }
    if (winner != 0xFF) ++g.players[winner].wins;
    can_shop = !last && !demo && !g.unlimited;
    text_screen();
    txt_put(1, 1, last ? "game over" : "round over", COL_YELLOW);
    if (winner != 0xFF) {
        txt_player(1, 12, winner);
        txt_put(1, 21, "wins!", COL_WHITE);
    } else {
        txt_put(1, 12, "everyone is gone.", COL_WHITE);
    }
    stats_table(4);
    wait_release();
    for (t = 0; ; ++t) {
        if (can_shop) {
            txt_put(22, 3, "next round", shop ? COL_LBLUE : COL_WHITE);
            txt_put(22, 20, "go shopping", shop ? COL_WHITE : COL_LBLUE);
            txt_put(22, 1, shop ? " " : ">", COL_YELLOW);
            txt_put(22, 18, shop ? ">" : " ", COL_YELLOW);
        } else {
            txt_put(22, 1, last ? "fire: new game" : "fire: next round", COL_WHITE);
        }
        hw_wait_frame();
        in = read_input();
        if (in == IN_FIRE) break;
        if (in == IN_LEFT || in == IN_RIGHT || in == IN_UP || in == IN_DOWN) shop ^= can_shop;
        if (demo && t > 250) break;             /* all-AI demo goes on by itself */
    }
    return shop;
}

/* ------------------------------------------------------------------ */
/* shop                                                                */
/* ------------------------------------------------------------------ */

static unsigned char shop_rows[SHOP_ROWS];
static unsigned int order[SHOP_ROWS];
static unsigned char shopper;
static long left;

static unsigned char can_add(unsigned char r)
{
    return left >= row_price(r) && row_qty(shopper, r) + order[r] + row_bundle(r) <= row_max(r);
}

static void shop_row(unsigned char k, unsigned char row, unsigned char c)
{
    unsigned char r = shop_rows[k];
    if (c == COL_LBLUE && !order[r] && !can_add(r)) c = COL_GREY;
    txt_put(row, 1, row_name(r), c);
    if (row_bundle(r) > 1) {
        txt_put(row, 6, "x", c);
        txt_num(row, 7, row_bundle(r), c);
    }
    money(row, 16, row_price(r), c);
    txt_num(row, 24, row_qty(shopper, r), c);
    if (order[r]) {
        txt_put(row, 30, "+", COL_YELLOW);
        txt_num(row, 31, order[r], COL_YELLOW);
    }
}

static void shop_cash(void)
{
    txt_fill(1, 1, 39, COL_LBLUE);
    txt_put(1, 1, "cash left", COL_LBLUE);
    money(1, 11, left, COL_WHITE);
}

void shop_session(unsigned char i)
{
    unsigned char n = 0, r, in;
    shopper = i;
    for (r = 0; r < SHOP_ROWS; ++r) if (row_for_sale(r)) shop_rows[n++] = r;
    memset(order, 0, sizeof(order));
    left = st_cash[i];
    title("shop:", i);
    shop_cash();
    txt_put(2, 1, "item           price   owned order", COL_WHITE);
    txt_put(24, 1, "crsr/+-: order  fire: buy  stop: skip", COL_LGREY);
    list_fn = shop_row;
    list_start(n);
    wait_release();
    for (;;) {
        in = menu_input();
        if (list_move(in)) continue;
        r = shop_rows[list_sel];
        if (in == IN_RIGHT || in == IN_PLUS) {
            if (!can_add(r)) continue;
            order[r] += row_bundle(r);
            left -= row_price(r);
        } else if (in == IN_LEFT || in == IN_MINUS) {
            if (!order[r]) continue;
            order[r] -= row_bundle(r);
            left += row_price(r);
        } else if (in == IN_FIRE) {
            for (r = 0; r < SHOP_ROWS; ++r) if (order[r]) row_add(i, r, order[r]);
            st_cash[i] = left;
            sfx_blip();
            return;
        } else if (in == IN_STOP) {
            return;
        } else {
            continue;
        }
        sfx_blip();
        shop_cash();
        list_draw();                            /* what is affordable changed */
    }
}

/* before a round (not in unlimited games or without money): the humans if
   they want to, then the AI players */
void shop_all(unsigned char humans)
{
    unsigned char i;
    if (g.unlimited || !g.initial_cash) return;
    if (humans) for (i = 0; i < g.nplayers; ++i) if (!g.players[i].ai) shop_session(i);
    text_screen();
    txt_put(12, 8, "the ai players go shopping", COL_LBLUE);
    for (i = 0; i < g.nplayers; ++i) if (g.players[i].ai) ai_shop(i);
}

/* ------------------------------------------------------------------ */
/* inventory                                                           */
/* ------------------------------------------------------------------ */

static unsigned char inv_rows[SHOP_ROWS], inv_player, inv_defense;

static void inv_build(void)
{
    unsigned char n = 0, k, i = inv_player;
    if (!inv_defense)
        for (k = 0; k < NUM_WEAPONS; ++k) if (AMMO(i, k)) inv_rows[n++] = k;
    for (k = 0; k < NUM_ITEMS; ++k) {
        if (k == ITEM_INTERCEPTOR || k == ITEM_AUTODEFENSE) continue;
        if (k == ITEM_FUEL) {
            if (!inv_defense && st_fuel[i]) inv_rows[n++] = NUM_WEAPONS + k;
            continue;
        }
        if (ITEMS(i, k) || (k == ITEM_PARACHUTE && st_parachute[i]) || (k == ITEM_TRACER && st_tracer[i]))
            inv_rows[n++] = NUM_WEAPONS + k;
    }
    list_n = n;
    if (list_sel >= n) list_sel = n ? n - 1 : 0;
}

static void inv_row(unsigned char k, unsigned char row, unsigned char c)
{
    unsigned char r = inv_rows[k], i = inv_player;
    const char *act = "";
    txt_put(row, 1, row_name(r), c);
    if (r == 0) txt_put(row, 17, "inf", c);
    else txt_num(row, 17, row_qty(i, r), c);
    if (r < NUM_WEAPONS) {
        act = r == g.players[i].weapon ? "selected" : "select";
    } else {
        switch (r - NUM_WEAPONS) {
        case ITEM_PARACHUTE: act = st_parachute[i] ? "on" : "off"; break;
        case ITEM_TRACER: act = st_tracer[i] ? "on" : "off"; break;
        case ITEM_BATTERY: act = "install"; break;
        case ITEM_FUEL: act = "drive"; break;
        default: act = st_shield[i] == r - NUM_WEAPONS + 1 ? "on" : "activate"; break;
        }
    }
    txt_put(row, 25, act, c == COL_WHITE ? COL_YELLOW : COL_CYAN);
}

/* in game (defense = 0) or the auto defense at round start (defense = 1);
   returns 1 if the player chose to drive with fuel */
unsigned char inventory_screen(unsigned char i, unsigned char defense)
{
    unsigned char r, in;
    inv_player = i;
    inv_defense = defense;
    title(defense ? "auto defense:" : "inventory:", i);
    txt_put(1, 1, "cash", COL_LBLUE);
    money(1, 6, st_cash[i], COL_WHITE);
    txt_put(24, 1, defense ? "fire: use  stop: done" : "fire: use/select  stop/i: back", COL_LGREY);
    list_fn = inv_row;
    list_sel = 0;
    inv_build();
    list_start(list_n);
    wait_release();
    for (;;) {
        in = menu_input();
        if (list_move(in)) continue;
        if (in == IN_STOP || in == IN_ITEMS) return 0;
        if (in != IN_FIRE || !list_n) continue;
        r = inv_rows[list_sel];
        if (r < NUM_WEAPONS) {
            g.players[i].weapon = r;
            sfx_blip();
        } else if (r == NUM_WEAPONS + ITEM_FUEL) {
            return 1;
        } else if (use_item(i, (unsigned char)(r - NUM_WEAPONS))) {
            sfx_blip();
        }
        inv_build();
        list_draw();
    }
}

/* auto defense at round start: AI players switch on their best defence,
   humans with the item get the defensive part of the inventory */
void auto_defense_phase(void)
{
    unsigned char i;
    for (i = 0; i < g.nplayers; ++i) {
        if (!can_auto_defend(i)) continue;
        if (g.players[i].ai) {
            auto_defend_ai(i);
        } else {
            --ITEMS(i, ITEM_AUTODEFENSE);
            inventory_screen(i, 1);
        }
    }
}

/* ------------------------------------------------------------------ */
/* help and system menu                                                */
/* ------------------------------------------------------------------ */

void help_screen(void)
{
    static const char *const lines[] = {
        "crsr left/right   turn the turret",
        "crsr up/down      power +-10",
        "+ / -             power +-100",
        "space, return     fire",
        "w, f1             next weapon",
        "i                 inventory and items",
        "s                 statistics",
        "run/stop          system menu",
        "",
        "joystick 2: turn, power, fire",
        "shift + crsr: the other direction",
        "",
        "menus: crsr moves, fire selects,",
        "left/right change values"
    };
    unsigned char k;
    text_screen();
    txt_put(1, 1, "keys", COL_YELLOW);
    for (k = 0; k < sizeof(lines) / sizeof(lines[0]); ++k) txt_put((unsigned char)(4 + k), 2, lines[k], COL_LBLUE);
    txt_put(24, 1, "fire: back", COL_LGREY);
    wait_release();
    while (menu_input() != IN_FIRE) ;
}

static const char *const sys_labels[] = { "back to the game", "statistics", "keys", "mass kill", "quit game" };

static void sys_row(unsigned char k, unsigned char row, unsigned char c)
{
    txt_put(row, 2, sys_labels[k], c);
}

/* returns SYS_CONTINUE, SYS_MASS_KILL or SYS_QUIT */
unsigned char system_menu(void)
{
    unsigned char in;
    text_screen();
    txt_put(1, 1, "system menu", COL_YELLOW);
    list_fn = sys_row;
    list_start(5);
    wait_release();
    for (;;) {
        in = menu_input();
        if (list_move(in)) continue;
        if (in == IN_STOP) return SYS_CONTINUE;
        if (in != IN_FIRE) continue;
        switch (list_sel) {
        case 1: stats_screen(); break;
        case 2: help_screen(); break;
        case 3: return SYS_MASS_KILL;
        case 4: return SYS_QUIT;
        default: return SYS_CONTINUE;
        }
        text_screen();
        txt_put(1, 1, "system menu", COL_YELLOW);
        list_draw();
    }
}
