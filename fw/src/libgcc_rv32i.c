/* libgcc_rv32i.c - the runtime helpers an RV32I (no M extension) build
 * needs, written with shifts and adds only so the image links with
 * -nostdlib and no toolchain libgcc. Division follows the RISC-V M
 * semantics: x/0 = -1 (all ones), x%0 = x, INT_MIN/-1 = INT_MIN. */
#include <stdint.h>

uint32_t __mulsi3(uint32_t a, uint32_t b)
{
    uint32_t r = 0;
    while (b) {
        if (b & 1u)
            r += a;
        a <<= 1;
        b >>= 1;
    }
    return r;
}

static uint32_t udivmod(uint32_t n, uint32_t d, uint32_t *rem)
{
    uint32_t q = 0, r = 0;
    if (d == 0) {
        *rem = n;
        return 0xffffffffu;
    }
    for (int i = 31; i >= 0; i--) {
        r = (r << 1) | ((n >> i) & 1u);
        if (r >= d) {
            r -= d;
            q |= 1u << i;
        }
    }
    *rem = r;
    return q;
}

uint32_t __udivsi3(uint32_t n, uint32_t d) { uint32_t r; return udivmod(n, d, &r); }
uint32_t __umodsi3(uint32_t n, uint32_t d) { uint32_t r; udivmod(n, d, &r); return r; }

int32_t __divsi3(int32_t n, int32_t d)
{
    uint32_t r, q;
    if (d == 0)
        return -1;
    q = udivmod(n < 0 ? 0u - (uint32_t)n : (uint32_t)n,
                d < 0 ? 0u - (uint32_t)d : (uint32_t)d, &r);
    return ((n < 0) != (d < 0)) ? (int32_t)(0u - q) : (int32_t)q;
}

int32_t __modsi3(int32_t n, int32_t d)
{
    uint32_t r;
    if (d == 0)
        return n;
    udivmod(n < 0 ? 0u - (uint32_t)n : (uint32_t)n,
            d < 0 ? 0u - (uint32_t)d : (uint32_t)d, &r);
    return n < 0 ? (int32_t)(0u - r) : (int32_t)r;
}

void *memset(void *d, int c, unsigned n)
{
    volatile uint8_t *p = d;      /* volatile: stop the compiler turning */
    while (n--)                   /* this loop back into a memset call  */
        *p++ = (uint8_t)c;
    return d;
}

void *memcpy(void *d, const void *s, unsigned n)
{
    volatile uint8_t *p = d;
    const uint8_t *q = s;
    while (n--)
        *p++ = *q++;
    return d;
}
