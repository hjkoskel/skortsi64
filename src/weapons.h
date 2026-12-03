/*
 * weapons.h - weapon table, projectiles and effect helpers (shot.c, weapons.s)
 */
#ifndef WEAPONS_H
#define WEAPONS_H

#include "game64.h"

enum { WK_SIMPLE, WK_SAND, WK_ROLLER, WK_DIGGER, WK_FUNKY, WK_NAPALM, WK_MIRV, WK_LASER, WK_PLASMA };

typedef struct {
    const char *name;
    unsigned char kind;
    unsigned char radius;       /* blast radius, logical pixels */
    unsigned char param;        /* kind specific, see shot.c */
} Weapon;

extern const Weapon weapons[NUM_WEAPONS];

#define G_TICK   40             /* 3.92 px/t^2 * 0.2^2 * 256 */
#define MAX_DOTS 12

/* projectile state, positions in 1/256 logical pixels */
typedef struct {
    long px, py;
    int vx, dy;
    int x, y, prev_x, prev_y;
    unsigned int ticks;
    unsigned char events;
} Proj;

enum { PS_FLY, PS_HIT, PS_GONE };
enum { PH_NONE, PH_LINE, PH_POINT };   /* proj_step collision test */

extern int shot_wind;
extern unsigned char shot_wall;
extern int hit_x, hit_y;
extern unsigned char explode_fast;      /* short explosions for cluster weapons */

/* shot.c */
unsigned char *cell_color(unsigned char col, unsigned char row);   /* hot.s */
/* hot.s: projectile dots with save-under; dot_show takes its position and
   colour in dot_px, dot_py, dot_pc (the dot_draw macro fills them in) */
extern int dot_px, dot_py;
extern unsigned char dot_pc;
void dot_show(unsigned char i);
#define dot_draw(i, x, y, c) (dot_px = (x), dot_py = (y), dot_pc = (c), dot_show(i))
void dot_erase(unsigned char i);
void dots_erase(void);
/* hot.s: one physics tick of pr; new whole-pixel position in pm_x, pm_y */
extern int pm_x, pm_y;
void proj_move(Proj *pr);
unsigned char tank_at_pt(void);         /* hot.s: live tank pixel at (pt_x, pt_y)? */
void disc_fill(int x, int y, unsigned char r, unsigned char v);   /* hot.s */
void tank_center(const Player *p, int *x, int *y);
int  round_damage(const Player *p, int x, int y, unsigned char radius);
void apply_damage(unsigned char i, int dmg, Player *shooter);
void damage_players(int x, int y, unsigned char radius, Player *shooter,
                    const Player *immune, unsigned char scale10);
void drop_range(int xl, int xr, int ybot);
void color_box(int x, int y, unsigned char r, unsigned char color);   /* hot.s */
void brush(unsigned char c, unsigned char r);                         /* hot.s */
void explode_many(const int *xs, const int *ys, unsigned char n, unsigned char radius, Player *shooter);
void proj_init(Proj *pr, int x, int y, int vx, int dy);
/* fastmath.s: launch velocity of a shot -> ln_vx, ln_dy */
extern int ln_vx, ln_dy;
void launch(int power, int angle);
unsigned char proj_step(Proj *pr, unsigned char check_hits);   /* hot.s */
unsigned char proj_wall(Proj *pr);      /* shot.c, called by proj_step */
void update_tanks_top(void);

/* weapons.s */
void sand_bomb(int x, int y, Player *shooter);
void roller(int x, int y, int vx, const Weapon *w, Player *shooter);
void digger(int x, int y, const Weapon *w, Player *shooter);
void funky(int x, int y, const Weapon *w, Player *shooter);
void napalm(int x, int y, const Weapon *w, Player *shooter);
void fire_mirv(Player *p, const Weapon *w, Proj *main_shot);
void fire_laser(Player *p);
void fire_plasma(Player *p, const Weapon *w);

#endif
