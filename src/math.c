/*
 * math.c - small integer math for the 6502
 */
#include "game64.h"

#pragma code-name ("CODE2")        /* $8000-$83FF */

const unsigned char bit_mask[8] = { 0x80, 0x40, 0x20, 0x10, 0x08, 0x04, 0x02, 0x01 };
const unsigned int row40[25] = {
    0, 40, 80, 120, 160, 200, 240, 280, 320, 360, 400, 440, 480,
    520, 560, 600, 640, 680, 720, 760, 800, 840, 880, 920, 960
};

unsigned int rnd_state = 0x1D2Bu;   /* used by rnd(), rnd_n() in fastmath.s */

void rnd_seed(unsigned int s)
{
    rnd_state = s ? s : 0x1D2Bu;
}

int isin(int deg)
{
    while (deg < 0) deg += 360;
    while (deg >= 360) deg -= 360;
    if (deg <= 90) return sin_tab[deg];
    if (deg <= 180) return sin_tab[180 - deg];
    if (deg <= 270) return -(int)sin_tab[deg - 180];
    return -(int)sin_tab[360 - deg];
}

int icos(int deg)
{
    return isin(deg + 90);
}

/* isqrt32: fastmath.s */
