;
; game.inc - C structure offsets, constants and macros for weapons.s and
;            items.s
;
; The offsets follow the C structures in game64.h, weapons.h and data64.h;
; text.c checks them at compile time (SAME_SIZE), so a change to a
; structure breaks the build instead of the game.
;

; ---- field ----------------------------------------------------------
FIELD_COLS  = 160                       ; terrain columns (2 logical px each)
FIELD_ROWS  = 184
FIELD_W     = 320                       ; logical width
PIX_SKY     = 0
PIX_GROUND  = 2
PIX_FX      = 3
CRAM        = $D800                     ; colour RAM
VIC_BORDER  = $D020
VIC_SPR_COL = $D027                     ; + sprite number

COL_BLACK   = 0
COL_WHITE   = 1
COL_RED     = 2
COL_CYAN    = 3
COL_YELLOW  = 7
COL_ORANGE  = 8
COL_BROWN   = 9
COL_LRED    = 10
COL_LGREEN  = 13
COL_LBLUE   = 14

; ---- Player (game64.h), 17 bytes --------------------------------------
PL_SIZE     = 17
PL_TANK     = 0
PL_ALIVE    = 1
PL_FALLING  = 2                         ; 1 falling, 2 under a parachute
PL_KILLS    = 3
PL_X        = 4                         ; int, top-left of the tank
PL_Y        = 6
PL_ANGLE    = 8
PL_POWER    = 10
PL_LIMIT    = 12                        ; int power_limit (health)
PL_WEAPON   = 14
PL_WINS     = 15
PL_AI       = 16
MAX_PLAYERS = 8
MAX_POWER   = 1000
MIN_POWER   = 200

; ---- Game (game64.h) --------------------------------------------------
G_NPLAYERS  = 8 * PL_SIZE               ; 136
G_ACTIVE    = 137
G_WIND      = 138                       ; signed char
G_WALL_MODE = 140
G_ACTIVE_WALL = 141
G_ROUNDS    = 142
G_ROUND     = 143
G_CASH      = 187                       ; long initial_cash
G_UNLIMITED = 191

; ---- TankInfo (data64.h), 7 bytes --------------------------------------
TI_TURRET_X = 0
TI_TURRET_Y = 1
TI_TURRET_LEN = 2
TI_LEFT_BASE = 3
TI_RIGHT_BASE = 4
TI_W        = 5
TI_H        = 6

; ---- Weapon (weapons.h), 5 bytes: name, kind, radius, param ------------
W_RADIUS    = 3
W_PARAM     = 4
NUM_WEAPONS = 18

; ---- Proj (weapons.h), 23 bytes -----------------------------------------
P_SIZE      = 23
P_VX        = 8
P_X         = 12
P_Y         = 14
P_TICKS     = 20
P_EVENTS    = 22
PS_FLY      = 0                         ; proj_step results
PS_HIT      = 1
PS_GONE     = 2
PH_NONE     = 0                         ; proj_step collision tests
PH_LINE     = 1
PH_POINT    = 2

; ---- weapon kinds and wall modes (weapons.h, game64.h) ------------------
WK_SAND     = 1
WK_ROLLER   = 2
WK_DIGGER   = 3
WK_FUNKY    = 4
WK_NAPALM   = 5
WK_MIRV     = 6
WK_LASER    = 7
WK_PLASMA   = 8
WALL_CONCRETE = 1
WALL_PADDED = 2
WALL_SPRING = 4
WALL_WRAP   = 5
WALL_RANDOM = 6
WALL_ERRATIC = 7

PIX_TRAIL   = 1
VIC_SPR_ENA = $D015
G_TICK      = 40

; ---- macros -------------------------------------------------------------

; 16-bit copy: d = s
.macro  mov16   d, s
        lda s
        sta d
        lda s+1
        sta d+1
.endmacro

; 16-bit increment (macros use unnamed labels: a named one would end the
; scope of the caller's @labels)
.macro  inc16   v
        inc v
        bne :+
        inc v+1
:
.endmacro

; push a 16-bit variable on the C stack
.macro  pushv   v
        lda v
        ldx v+1
        jsr pushax
.endmacro

; signed 16-bit compare: afterwards N = 1 when va < vb
.macro  slt16   va, vb
        lda va
        cmp vb
        lda va+1
        sbc vb+1
        bvc :+
        eor #$80
:
.endmacro
