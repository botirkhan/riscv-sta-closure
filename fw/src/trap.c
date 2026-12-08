/* trap.c - C side of the machine-mode trap handler */
#include "platform.h"
#include "csr.h"

volatile uint32_t g_ticks, g_tick_period, g_tick_limit;
volatile uint32_t g_last_cause, g_last_epc, g_expect_trap, g_trap_count;

void platform_exit(int failures)
{
    REG32(FINISHER_BASE) = failures ? (FINISH_FAIL | ((uint32_t)failures << 16))
                                    : FINISH_PASS;
    for (;;)
        __asm__ volatile ("wfi");
}

uint32_t trap_handler(uint32_t mcause, uint32_t mepc, uint32_t *frame)
{
    (void)frame;
    g_trap_count++;

    if (mcause & MCAUSE_INT) {
        if ((mcause & 0xff) == 7) {                     /* machine timer */
            g_ticks++;
            g_last_cause = mcause;
            if (g_ticks >= g_tick_limit)
                csr_clear(mie, MIE_MTIE);               /* stop ticking */
            else
                clint_set_cmp(clint_mtime() + g_tick_period);
            return mepc;                                /* resume the interrupted instruction */
        }
    } else if (g_expect_trap) {
        /* a self-test planted this exception: record it and skip the
           faulting 4-byte instruction */
        g_expect_trap = 0;
        g_last_cause  = mcause;
        g_last_epc    = mepc;
        return mepc + 4;
    }

    kprintf("FATAL: unexpected trap mcause=0x%08x mepc=0x%08x\n", mcause, mepc);
    platform_exit(0xff);
    return mepc;
}
