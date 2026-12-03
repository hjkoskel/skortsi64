/*
 * REFERENCE ONLY: replaced by src/items.s, not built. Kept to show the
 * logic the assembly version follows step by step.
 *
 * items.c - money, ammo and items (scorchinc rules), AI shopping
 *
 * Shop rows: 0..17 are the weapons, 18..26 the items (SHOP_ROWS). Prices
 * and cash are longs; the price table saves a multiply per lookup (the AI
 * shopping looks up every row for every purchase).
 *
 * Interceptor drones are not in the game yet, so that item is not for
 * sale (row_for_sale).
 */
#include <string.h>
#include "game64.h"
#include "weapons.h"

#pragma code-name ("CODE9")        /* runs at $9000, see src/hicopy.s */
#pragma rodata-name ("CODE9")

Stocks stock;
const unsigned char ammo_row[MAX_PLAYERS] = { 0, 18, 36, 54, 72, 90, 108, 126 };
const unsigned char item_row[MAX_PLAYERS] = { 0, 9, 18, 27, 36, 45, 54, 63 };

/* scorchinc prices: weapons, then items */
static const long price[SHOP_ROWS] = {
    0L, 20000L, 40000L, 5000L, 7000L, 13000L, 20000L, 2000L, 4000L, 6000L,
    30000L, 50000L, 10000L, 20000L, 35000L, 90000L, 25000L, 30000L,
    20000L, 27000L, 35000L, 2000L, 4500L, 100L, 5000L, 18000L, 10000L
};

const Item items[NUM_ITEMS] = {
    { "shield",        1 },
    { "medium shield", 1 },
    { "heavy shield",  1 },
    { "parachute",     1 },
    { "battery",       1 },
    { "tracer",        1 },
    { "auto defense",  1 },
    { "interceptor",   1 },
    { "fuel",          100 }
};

/* shields: strength (power units) and the share of damage they take */
static const int shield_strength[3] = { 1000, 2000, 3000 };
static const unsigned int shield_permille[3] = { 900, 950, 990 };

/*
 * AI purchase desirability per shop row: scorchinc's ai_purchase_power,
 * computed from its weapon and item tables (blast radius x spread,
 * plus a price share; fixed values for items).
 */
static const unsigned int buy_power[SHOP_ROWS] = {
    1220, 8986, 15533, 7736, 2535, 4743, 8498, 3094, 4969, 7088,
    11316, 24006, 17913, 35826u, 8376, 24188, 20883, 15244,
    14833, 20800, 26833, 6500, 9000, 2500, 11500, 17000, 5000
};

#define ROW_FUEL (NUM_WEAPONS + ITEM_FUEL)
#define NO_ROW   0xFF

/* ------------------------------------------------------------------ */
/* shop rows                                                           */
/* ------------------------------------------------------------------ */

const char *row_name(unsigned char r)
{
    return r < NUM_WEAPONS ? weapons[r].name : items[r - NUM_WEAPONS].name;
}

long row_price(unsigned char r)
{
    return price[r];
}

unsigned char row_bundle(unsigned char r)
{
    return r < NUM_WEAPONS ? 1 : items[r - NUM_WEAPONS].bundle;
}

unsigned int row_max(unsigned char r)
{
    return r == ROW_FUEL ? MAX_FUEL : 99;
}

unsigned int row_qty(unsigned char i, unsigned char r)
{
    if (r < NUM_WEAPONS) return AMMO(i, r);
    if (r == ROW_FUEL) return st_fuel[i];
    return ITEMS(i, r - NUM_WEAPONS);
}

void row_add(unsigned char i, unsigned char r, int n)
{
    if (r < NUM_WEAPONS) AMMO(i, r) += (unsigned char)n;
    else if (r == ROW_FUEL) st_fuel[i] += n;
    else ITEMS(i, r - NUM_WEAPONS) += (unsigned char)n;
}

/* missiles are free and unlimited; drones are not in the game yet */
unsigned char row_for_sale(unsigned char r)
{
    return r != 0 && r != NUM_WEAPONS + ITEM_INTERCEPTOR;
}

/* ------------------------------------------------------------------ */
/* game and round start                                                */
/* ------------------------------------------------------------------ */

void stock_new_game(void)
{
    unsigned char i;
    memset(&stock, 0, sizeof(stock));
    for (i = 0; i < g.nplayers; ++i) {
        st_cash[i] = g.initial_cash;
        AMMO(i, 0) = UNLIMITED;
    }
}

/* shields end with the round; parachute and tracer stay armed */
void stock_new_round(void)
{
    unsigned char i;
    memset(st_earned, 0, sizeof(st_earned));
    memset(st_shield, 0, sizeof(st_shield));
    if (!g.unlimited) return;
    memset(st_ammo, UNLIMITED, sizeof(st_ammo));
    memset(st_items, UNLIMITED, sizeof(st_items));
    for (i = 0; i < g.nplayers; ++i) {
        st_fuel[i] = MAX_FUEL;
        if (st_cash[i] < g.initial_cash) st_cash[i] = g.initial_cash;
    }
}

/* ------------------------------------------------------------------ */
/* money                                                               */
/* ------------------------------------------------------------------ */

void record_gain(unsigned char i, long gain)
{
    st_cash[i] += gain;
    st_earned[i] += gain;
    st_gain[i] += gain;
}

/* bounty: $40000 for a human, $10000 / 20000 / 30000 for the AI types;
   a suicide costs $10000 */
void record_kill(Player *shooter, Player *victim)
{
    unsigned char i;
    if (!shooter) return;
    i = (unsigned char)(shooter - g.players);
    if (shooter == victim) {
        record_gain(i, -10000L);
        return;
    }
    record_gain(i, victim->ai ? 10000L * victim->ai : 40000L);
    ++shooter->kills;
    ++st_kills[i];
}

/* ------------------------------------------------------------------ */
/* items                                                               */
/* ------------------------------------------------------------------ */

static void set_shield(unsigned char i, unsigned char idx)
{
    st_shield[i] = (unsigned char)(idx + 1);
    st_shield_str[i] = shield_strength[idx];
    tank_update_sprite(i);
}

/* the shield takes its share of the damage while its strength lasts; it
   breaks below 200 */
int shield_absorb(unsigned char i, int dmg)
{
    int absorbed;
    if (!st_shield[i]) return dmg;
    absorbed = (int)(((long)dmg * shield_permille[st_shield[i] - 1]) / 1000);
    if (absorbed > st_shield_str[i]) absorbed = st_shield_str[i];
    if ((st_shield_str[i] -= absorbed) < 200) {
        st_shield_str[i] = 0;
        st_shield[i] = 0;
    }
    tank_update_sprite(i);                      /* weaker ring, or none */
    return dmg - absorbed;
}

/* use or toggle an item from the inventory; returns 1 if something happened */
unsigned char use_item(unsigned char i, unsigned char it)
{
    Player *p = &g.players[i];
    unsigned char *n = &ITEMS(i, it);
    switch (it) {
    case ITEM_SHIELD:
    case ITEM_MEDIUM_SHIELD:
    case ITEM_HEAVY_SHIELD:
        if (!*n) return 0;
        --*n;
        set_shield(i, it);
        return 1;
    case ITEM_BATTERY:
        if (!*n || p->power_limit >= MAX_POWER) return 0;
        --*n;
        p->power_limit += 100;
        if (p->power_limit > MAX_POWER) p->power_limit = MAX_POWER;
        p->power += 100;
        if (p->power > p->power_limit) p->power = p->power_limit;
        return 1;
    case ITEM_PARACHUTE:
        if (!*n && !st_parachute[i]) return 0;
        st_parachute[i] ^= 1;
        return 1;
    case ITEM_TRACER:
        if (!*n && !st_tracer[i]) return 0;
        st_tracer[i] ^= 1;
        return 1;
    default:
        return 0;
    }
}

/* auto defense needs the item and something defensive to switch on */
unsigned char can_auto_defend(unsigned char i)
{
    const unsigned char *it = &ITEMS(i, 0);
    return it[ITEM_AUTODEFENSE] && (it[ITEM_SHIELD] | it[ITEM_MEDIUM_SHIELD] | it[ITEM_HEAVY_SHIELD] |
                                    it[ITEM_PARACHUTE] | it[ITEM_BATTERY] | it[ITEM_TRACER]);
}

/* AI auto defense at round start: the best shield, parachute and tracer */
void auto_defend_ai(unsigned char i)
{
    unsigned char *it = &ITEMS(i, 0), k;
    if (!can_auto_defend(i)) return;
    --it[ITEM_AUTODEFENSE];
    for (k = ITEM_HEAVY_SHIELD + 1; k-- > ITEM_SHIELD; ) {
        if (!it[k]) continue;
        --it[k];
        set_shield(i, k);
        break;
    }
    if (it[ITEM_PARACHUTE]) st_parachute[i] = 1;
    if (it[ITEM_TRACER]) st_tracer[i] = 1;
}

unsigned char parachute_save(unsigned char i, unsigned int fall)
{
    unsigned char *n = &ITEMS(i, ITEM_PARACHUTE);
    if (fall <= 5 || !st_parachute[i] || !*n) return 0;
    if (!--*n) st_parachute[i] = 0;
    return 1;
}

unsigned char tracer_shot(unsigned char i)
{
    unsigned char *n = &ITEMS(i, ITEM_TRACER);
    if (!st_tracer[i] || !*n) return 0;
    if (!--*n) st_tracer[i] = 0;
    return 1;
}

/* ------------------------------------------------------------------ */
/* weapons                                                             */
/* ------------------------------------------------------------------ */

unsigned char weapon_usable(unsigned char i, unsigned char w)
{
    return AMMO(i, w) != 0;
}

unsigned char next_weapon(unsigned char i, unsigned char w)
{
    const unsigned char *a = &AMMO(i, 0);
    unsigned char k;
    for (k = 0; k < NUM_WEAPONS; ++k) {
        if (++w == NUM_WEAPONS) w = 0;
        if (a[w]) return w;
    }
    return 0;
}

/* one shot of the selected weapon; when it runs out, back to missiles */
void use_ammo(unsigned char i)
{
    Player *p = &g.players[i];
    unsigned char *a = &AMMO(i, p->weapon);
    if (p->weapon == 0 || !*a) return;
    if (!--*a) p->weapon = 0;
}

/* AI: a random favourite it has ammo for, else the strongest weapon it
   owns (not laser or plasma: the AI aims ballistic shots only) */
unsigned char ai_pick_weapon(unsigned char i, const unsigned char *fav)
{
    const unsigned char *a = &AMMO(i, 0);
    unsigned char k, w, best = 0;
    for (k = 0; k < 6; ++k) {
        w = fav[rnd_n(6)];
        if (a[w]) return w;
    }
    for (w = 1; w < 16; ++w) {                  /* not laser (16), plasma (17) */
        if (!a[w]) continue;
        if (buy_power[w] > buy_power[best]) best = w;
    }
    return best;
}

/* ------------------------------------------------------------------ */
/* AI shopping (scorchinc buy_ai_inventory)                            */
/* ------------------------------------------------------------------ */

static unsigned char affordable(unsigned char i, unsigned char r)
{
    if (!row_for_sale(r) || r == 16 || r == 17) return 0;   /* no laser / plasma */
    return st_cash[i] >= row_price(r) && row_qty(i, r) + row_bundle(r) <= row_max(r);
}

static void buy(unsigned char i, unsigned char r)
{
    row_add(i, r, row_bundle(r));
    st_cash[i] -= row_price(r);
}

static unsigned char defensive(unsigned char r)
{
    r -= NUM_WEAPONS;           /* weapons wrap to large values */
    return r <= ITEM_HEAVY_SHIELD || r == ITEM_PARACHUTE || r == ITEM_AUTODEFENSE;
}

/* best affordable row by desirability (ties: the dearer one);
   filter 0 = any, 1 = weapons, 2 = defensive items */
static unsigned char best_row(unsigned char i, unsigned char filter)
{
    unsigned char r, best = NO_ROW;
    for (r = 0; r < SHOP_ROWS; ++r) {
        if (!affordable(i, r)) continue;
        if (filter == 1 && r >= NUM_WEAPONS) continue;
        if (filter == 2 && !defensive(r)) continue;
        if (best == NO_ROW || buy_power[r] > buy_power[best] ||
            (buy_power[r] == buy_power[best] && row_price(r) > row_price(best)))
            best = r;
    }
    return best;
}

/* Shooter buys at random, Cyborg the most desirable thing it can afford,
   Killer mostly the most desirable weapon plus up to two defensive items */
void ai_shop(unsigned char i)
{
    unsigned char rows[SHOP_ROWS], n, r, type = (unsigned char)(g.players[i].ai - 1), defense = 0;
    unsigned char lethal, guard;
    if (g.unlimited) return;
    for (guard = 0; guard < 250; ++guard) {
        n = 0;
        for (r = 0; r < SHOP_ROWS; ++r) if (affordable(i, r)) rows[n++] = r;
        if (!n) break;
        if (type == 0) {
            buy(i, rows[rnd_n(n)]);
        } else if (type == 1) {
            buy(i, best_row(i, 0));
        } else {
            lethal = best_row(i, 1);
            r = best_row(i, 2);
            if (defense < 2 && r != NO_ROW && (lethal == NO_ROW || rnd_n(100) < 28)) {
                buy(i, r);
                ++defense;
            } else {
                buy(i, lethal != NO_ROW ? lethal : best_row(i, 0));
            }
        }
    }
}
