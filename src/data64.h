/*
 * data64.h - generated tables (tools/gen_data.py)
 */
#ifndef DATA64_H
#define DATA64_H

#define NUM_TANKS 6
#define TANK_MAX_H 11

typedef struct {
    unsigned char turret_x, turret_y, turret_len;
    unsigned char left_base, right_base;
    unsigned char w, h;
} TankInfo;

extern const TankInfo tank_info[NUM_TANKS];
extern const unsigned char tank_body[NUM_TANKS][TANK_MAX_H][3];
extern const unsigned char tank_solid[NUM_TANKS][TANK_MAX_H][3];
extern const unsigned char sin_tab[91];   /* sin(0..90 deg) * 256, capped at 255 */
extern const unsigned char circ_tab[65];  /* sqrt(1 - (t/64)^2) * 256, capped at 255 */

#endif
