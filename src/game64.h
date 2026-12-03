/*
 * game64.h - skortsi64 game state shared by the C modules
 *
 * Logical coordinates follow Skortsi (scorchinc): the field is 320 x 184.
 * The terrain is stored at half horizontal resolution (160 columns,
 * multicolor pixels), so terrain column = logical x / 2.
 */
#ifndef GAME64_H
#define GAME64_H

#include "data64.h"
#include "sfx.h"                /* effect ids, sfx_init, sfx_play (sid.s) */

#define FIELD_W      320
#define FIELD_H      184
#define MAX_PLAYERS  8
#define MAX_POWER    1000
#define MIN_POWER    200
#define START_POWER  300
#define START_ANGLE  30

enum { WALL_NONE, WALL_CONCRETE, WALL_PADDED, WALL_RUBBER, WALL_SPRING,
       WALL_WRAP, WALL_RANDOM, WALL_ERRATIC, WALL_COUNT };

#define NUM_WEAPONS 18
#define NUM_ITEMS   9
#define UNLIMITED   99          /* ammo / item count in "unlimited items" games */
#define MAX_FUEL    1000

/* item slots, scorchinc order */
enum { ITEM_SHIELD, ITEM_MEDIUM_SHIELD, ITEM_HEAVY_SHIELD, ITEM_PARACHUTE, ITEM_BATTERY,
       ITEM_TRACER, ITEM_AUTODEFENSE, ITEM_INTERCEPTOR, ITEM_FUEL };

typedef struct {
    unsigned char tank;
    unsigned char alive;
    unsigned char falling;
    unsigned char kills;
    int x, y;               /* top-left of the tank, logical pixels */
    int angle;              /* 0..179, 0 = right */
    int power;
    int power_limit;        /* health; dies below MIN_POWER */
    unsigned char weapon;
    unsigned char wins;
    unsigned char ai;       /* 0 = human, else AI_SHOOTER / AI_CYBORG / AI_KILLER */
} Player;

enum { AI_HUMAN, AI_SHOOTER, AI_CYBORG, AI_KILLER };

typedef struct {
    Player players[MAX_PLAYERS];
    unsigned char nplayers;
    unsigned char active;
    signed char wind;
    unsigned char max_wind;
    unsigned char wall_mode;
    unsigned char active_wall;
    unsigned char rounds;
    unsigned char round;
    unsigned char round_over;
    unsigned char ground_color;
    char message[41];
    /* fields above: offsets used by textout.s and hot.s; add new ones here */
    long initial_cash;
    unsigned char unlimited;        /* every round starts with UNLIMITED of everything */
    unsigned char changing_winds;   /* new wind every turn */
} Game;

/*
 * Money, ammo and items of the players (items.s): one array per field,
 * indexed by player number (cc65 makes compact code for array[player];
 * a struct per player costs a multiply and pointer reloads per access).
 * Kept out of Player, whose layout the assembly code depends on;
 * items.s uses fixed offsets into it (checked in text.c).
 */
typedef struct {
    long cash[MAX_PLAYERS];
    long earned[MAX_PLAYERS];           /* this round */
    long gain[MAX_PLAYERS];             /* this game */
    unsigned int kills[MAX_PLAYERS];    /* this game */
    unsigned int fuel[MAX_PLAYERS];     /* 0..MAX_FUEL, one per logical pixel moved */
    unsigned char shield[MAX_PLAYERS];  /* active shield: item index + 1, 0 = none */
    int shield_str[MAX_PLAYERS];        /* left, in power units */
    unsigned char parachute[MAX_PLAYERS];   /* armed */
    unsigned char tracer[MAX_PLAYERS];      /* on */
    /* ammo 0..99 (missiles: unlimited) and items 0..99 (not fuel), rows
       of NUM_WEAPONS / NUM_ITEMS per player */
    unsigned char ammo[MAX_PLAYERS * NUM_WEAPONS];
    unsigned char items[MAX_PLAYERS * NUM_ITEMS];
} Stocks;
extern Stocks stock;
#define st_cash       stock.cash
#define st_earned     stock.earned
#define st_gain       stock.gain
#define st_kills      stock.kills
#define st_fuel       stock.fuel
#define st_shield     stock.shield
#define st_shield_str stock.shield_str
#define st_parachute  stock.parachute
#define st_tracer     stock.tracer
#define st_ammo       stock.ammo
#define st_items      stock.items
extern const unsigned char ammo_row[MAX_PLAYERS], item_row[MAX_PLAYERS];
#define AMMO(i, w)  st_ammo[ammo_row[i] + (w)]
#define ITEMS(i, k) st_items[item_row[i] + (k)]

extern Game g;
extern const unsigned char player_colors[MAX_PLAYERS];
extern const char *const wall_names[WALL_COUNT];

/* math.c */
extern const unsigned char bit_mask[8];    /* 0x80 >> n */
extern const unsigned int row40[25];       /* n * 40 */
int  isin(int deg);                  /* -255..255 */
int  icos(int deg);
unsigned int isqrt32(unsigned long v);   /* fastmath.s */
unsigned int rnd(void);              /* 16-bit xorshift */
unsigned char rnd_n(unsigned char n);/* 0..n-1 */
void rnd_seed(unsigned int s);

/* text.c */
void txt_clear(unsigned char bg, unsigned char fg);
void txt_put(unsigned char row, unsigned char col, const char *s, unsigned char color);
void txt_put_rev(unsigned char row, unsigned char col, const char *s, unsigned char color);
void txt_num(unsigned char row, unsigned char col, int v, unsigned char color);
void txt_long(unsigned char row, unsigned char col, long v, unsigned char color);
void txt_fill(unsigned char row, unsigned char col, unsigned char n, unsigned char color);
void hud_draw(void);
void hud_power(void);
void hud_angle(void);
void set_message(const char *s);

/* terrain.c */
void terrain_new_round(void);
unsigned char is_bg(int x, int y);           /* logical coordinates */
void fill_span(int xl, int xr, int y, unsigned char v);   /* hot.s */
void field_colors_restore(void);

/* tank.c */
void tanks_init_sprites(void);
void tanks_place(void);
void tank_update_sprite(unsigned char i);
void tank_position(unsigned char i);
void tanks_show(void);
void clouds_new_round(void);            /* clouds.s */
extern int tur_x, tur_y;
void turret_pos(const Player *p, unsigned char q);   /* -> tur_x, tur_y */

/* shared Bresenham line walker (shot.c): points come out in pt_x, pt_y */
extern int pt_x, pt_y;
#pragma zpsym ("pt_x")
#pragma zpsym ("pt_y")
void line_begin(int x0, int y0, int x1, int y1);   /* hot.s */
unsigned char line_next(void);          /* hot.s */
unsigned char solid_terrain(void);      /* hot.s: terrain at (pt_x, pt_y) solid? */
/* hot.s: copy sr_h tank body rows into a sprite, shifted right by sr_ox */
extern const unsigned char *sr_src;
extern unsigned char *sr_dst;
extern unsigned char sr_h, sr_ox;
#pragma zpsym ("sr_src")
#pragma zpsym ("sr_dst")
#pragma zpsym ("sr_h")
#pragma zpsym ("sr_ox")
void spr_rows(void);
unsigned int settle_one_tank(unsigned char i, unsigned char animate, unsigned char fuel);
void settle_tanks(Player *shooter);
unsigned char fuel_move(unsigned char i, signed char dir);   /* 1 = moved */

/* ai.c */
void ai_turn(void);

/* shot.c */
void fire_shot(void);
void process_deaths(void);
void queue_death(unsigned char i, Player *shooter);

/* items.s: money, ammo, items, AI shopping */
#define SHOP_ROWS (NUM_WEAPONS + NUM_ITEMS)            /* weapons, then items */
const char *row_name(unsigned char r);
long row_price(unsigned char r);
unsigned char row_bundle(unsigned char r);
unsigned int row_qty(unsigned char player, unsigned char r);
unsigned int row_max(unsigned char r);
void row_add(unsigned char player, unsigned char r, int n);
unsigned char row_for_sale(unsigned char r);
void stock_new_game(void);
void stock_new_round(void);
void record_gain(unsigned char player, long gain);
void record_kill(Player *shooter, Player *victim);
int  shield_absorb(unsigned char player, int dmg);      /* returns damage left */
unsigned char use_item(unsigned char player, unsigned char item);
unsigned char can_auto_defend(unsigned char player);
void auto_defend_ai(unsigned char player);
void ai_defend(unsigned char player);   /* each AI turn: drone, shield */
extern unsigned char dr_on[MAX_PLAYERS];  /* drone.s: drone up */
void ai_shop(unsigned char player);
unsigned char weapon_usable(unsigned char player, unsigned char w);
unsigned char next_weapon(unsigned char player, unsigned char w);   /* next one with ammo */
void use_ammo(unsigned char player);
unsigned char tracer_shot(unsigned char player);       /* 1 = draw a trail this shot */
unsigned char parachute_save(unsigned char player, unsigned int fall);   /* 1 = no damage */
unsigned char ai_pick_weapon(unsigned char player, const unsigned char *favourites);

/* main.c */
unsigned char read_input(void);          /* IN_* code from keyboard or joystick */
void wait_release(void);
void text_screen(void);

/* ui.s: text-mode screens */
enum { SYS_CONTINUE, SYS_MASS_KILL, SYS_QUIT };
void stats_screen(void);
unsigned char round_end_screen(void);    /* 1 = go shopping */
void shop_all(unsigned char humans);
unsigned char inventory_screen(unsigned char player, unsigned char defense);   /* 1 = drive */
void auto_defense_phase(void);
void help_screen(void);
unsigned char system_menu(void);

#endif
