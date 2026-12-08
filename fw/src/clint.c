/* clint.c - 64-bit machine timer on a 32-bit hart */
#include "platform.h"

uint64_t clint_mtime(void)
{
    uint32_t hi, lo;
    do {                                   /* re-read if lo wrapped into hi */
        hi = REG32(CLINT_MTIME + 4);
        lo = REG32(CLINT_MTIME);
    } while (REG32(CLINT_MTIME + 4) != hi);
    return ((uint64_t)hi << 32) | lo;
}

void clint_set_cmp(uint64_t t)
{
    /* write order from the privileged spec: never let a transient
       {new lo, old hi} value fire a spurious interrupt */
    REG32(CLINT_MTIMECMP + 4) = 0xffffffffu;
    REG32(CLINT_MTIMECMP)     = (uint32_t)t;
    REG32(CLINT_MTIMECMP + 4) = (uint32_t)(t >> 32);
}
