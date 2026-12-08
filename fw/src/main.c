/* main.c - boot self-test for the RV32I SoC and QEMU `virt`
 *
 * Each test prints "[PASS] NN name" or "[FAIL] NN name: detail". Lines that
 * start with "info:" carry platform-specific numbers (cycle counts, tick
 * counts, image size) and are left out when the UART transcripts of QEMU
 * and the RTL core are compared. main() returns the number of failures;
 * start.S passes it to the test finisher. */
#include "platform.h"
#include "csr.h"

extern char _start[], __data_start[], __data_end[], __bss_start[], __bss_end[], _end[];
extern char __stack_top[];

static int failures, tests;

static void report(int ok, const char *name, const char *detail, uint32_t got)
{
    tests++;
    if (ok) {
        kprintf("[PASS] %02u %s\n", (uint32_t)tests, name);
    } else {
        failures++;
        kprintf("[FAIL] %02u %s: %s (got 0x%08x)\n", (uint32_t)tests, name, detail, got);
    }
}

/* ------------------------------------------------------------ 01 bss/data */
static volatile uint32_t bss_words[32];   /* volatile: a never-written static
                                              would be folded to 0 by the compiler */
static volatile uint32_t data_word = 0x12345678u;
static volatile uint8_t  data_bytes[4] = { 0xde, 0xad, 0xbe, 0xef };

static void test_bss_data(void)
{
    uint32_t bad = 0;
    for (int i = 0; i < 32; i++)
        bad |= bss_words[i];
    int ok = (bad == 0) && data_word == 0x12345678u &&
             data_bytes[0] == 0xde && data_bytes[3] == 0xef;
    report(ok, "bss_zero_data_init", "bss not zero or data not initialised",
           bad ? bad : data_word);
}

/* ------------------------------------------------------------ 02 stack */
static uint32_t depth(uint32_t n)
{
    volatile uint32_t pad[4] = { n, n + 1, n + 2, n + 3 };
    if (n == 0)
        return pad[3];
    return depth(n - 1) + pad[0];
}

static void test_stack(void)
{
    uint32_t sp;
    __asm__ volatile ("mv %0, sp" : "=r"(sp));
    int ok = (sp & 0xf) == 0 && sp < (uint32_t)__stack_top &&
             sp > (uint32_t)_end && depth(20) == 213;
    report(ok, "stack_aligned_recursion", "bad sp or recursion", sp);
}

/* ------------------------------------------------------------ 03 csr ops */
static void test_csr_ops(void)
{
    uint32_t v, old, err = 0;
    csr_write(mscratch, 0xa5a5f00fu);
    if (csr_read(mscratch) != 0xa5a5f00fu) err |= 1;
    csr_set(mscratch, 0x00000ff0u);
    if (csr_read(mscratch) != 0xa5a5fffful) err |= 2;
    csr_clear(mscratch, 0xa0a000f0u);
    if (csr_read(mscratch) != 0x0505ff0fu) err |= 4;
    old = csr_swap(mscratch, 0x11111111u);
    if (old != 0x0505ff0fu || csr_read(mscratch) != 0x11111111u) err |= 8;
    __asm__ volatile ("csrrwi %0, mscratch, 0x1f" : "=r"(v));        /* imm forms */
    if (v != 0x11111111u) err |= 16;
    __asm__ volatile ("csrrci %0, mscratch, 0x05" : "=r"(v));
    __asm__ volatile ("csrrsi %0, mscratch, 0x00" : "=r"(v));        /* read only */
    if (v != 0x1au) err |= 32;
    v = csr_read(misa);
    if ((v >> 30) != 1 || !(v & (1u << 8))) err |= 64;                /* RV32, I */
    if (csr_read(mhartid) != 0) err |= 128;
    report(err == 0, "csr_rw_rs_rc_imm", "CSR op mismatch, bitmask", err);
}

/* ------------------------------------------------------------ 04 counters */
static void test_counters(void)
{
    uint32_t c0 = csr_read(mcycle), i0 = csr_read(minstret);
    for (volatile int i = 0; i < 100; i++)
        ;
    uint32_t c1 = csr_read(mcycle), i1 = csr_read(minstret);
    uint64_t t0 = clint_mtime();
    for (volatile int i = 0; i < 100; i++)
        ;
    uint64_t t1 = clint_mtime();
    int ok = (c1 - c0) > 0 && (i1 - i0) > 0 && t1 > t0;
    report(ok, "mcycle_minstret_mtime", "counter did not advance", c1 - c0);
    kprintf("info: 100-iteration loop: %u cycles, %u instret\n", c1 - c0, i1 - i0);
}

/* ------------------------------------------------------------ 05-08 traps */
static void test_ecall(void)
{
    uint32_t at;
    g_expect_trap = 1;
    __asm__ volatile ("la %0, 1f\n1: ecall" : "=r"(at) :: "memory");
    int ok = !g_expect_trap && g_last_cause == 11 && g_last_epc == at;
    report(ok, "ecall_trap", "mcause/mepc wrong", g_last_cause);
}

static void test_ebreak(void)
{
    uint32_t at;
    g_expect_trap = 1;
    __asm__ volatile ("la %0, 1f\n1: ebreak" : "=r"(at) :: "memory");
    int ok = !g_expect_trap && g_last_cause == 3 && g_last_epc == at;
    report(ok, "ebreak_trap", "mcause/mepc wrong", g_last_cause);
}

static void test_illegal(void)
{
    uint32_t at, err = 0;
    g_expect_trap = 1;
    __asm__ volatile ("la %0, 1f\n1: .word 0x00000000" : "=r"(at) :: "memory");
    if (g_expect_trap || g_last_cause != 2 || g_last_epc != at) err |= 1;
    g_expect_trap = 1;                         /* CSR 0x7c0 does not exist */
    __asm__ volatile ("la %0, 1f\n1: csrr zero, 0x7c0" : "=r"(at) :: "memory");
    if (g_expect_trap || g_last_cause != 2 || g_last_epc != at) err |= 2;
    report(err == 0, "illegal_insn_and_csr", "no trap or wrong mepc, bitmask", err);
}

static void test_mret(void)
{
    uint32_t st;
    csr_set(mstatus, MSTATUS_MPP | MSTATUS_MPIE);   /* return to M, MIE <- 1 */
    csr_clear(mstatus, MSTATUS_MIE);
    __asm__ volatile ("la t0, 1f\n csrw mepc, t0\n mret\n 1:" ::: "t0", "memory");
    st = csr_read(mstatus);
    csr_clear(mstatus, MSTATUS_MIE);
    int ok = (st & MSTATUS_MIE) && (st & MSTATUS_MPIE);
    report(ok, "mret_restores_mie", "mstatus after mret", st);
}

/* ------------------------------------------------------------ 09 timer */
static int run_ticks(uint32_t period, uint32_t limit)
{
    g_ticks = 0;
    g_tick_period = period;
    g_tick_limit = limit;
    clint_set_cmp(clint_mtime() + period);
    csr_set(mie, MIE_MTIE);
    csr_set(mstatus, MSTATUS_MIE);
    for (uint32_t spin = 0; g_ticks < limit && spin < 200000; spin++)
        __asm__ volatile ("wfi");
    csr_clear(mstatus, MSTATUS_MIE);
    csr_clear(mie, MIE_MTIE);
    return g_ticks == limit;
}

static void test_timer_irq(void)
{
    int ok = run_ticks(TICK, 5) && g_last_cause == (MCAUSE_INT | 7);
    report(ok, "timer_irq_5_ticks", "ticks or mcause wrong", g_ticks);
}

/* ------------------------------------------------------------ 10 irq stress */
static void test_irq_stress(void)
{
    const uint32_t iters = 500;
    uint32_t ref = reg_stress(iters), got = ref, rounds = 0;
    g_ticks = 0;
    g_tick_period = TICK;
    g_tick_limit = 0xffffffffu;
    clint_set_cmp(clint_mtime() + g_tick_period);
    csr_set(mie, MIE_MTIE);
    csr_set(mstatus, MSTATUS_MIE);
    /* repeat until at least 8 interrupts have hit the loop, so the test
       does not depend on how fast the platform runs (QEMU vs RTL) */
    while (g_ticks < 8 && rounds < 1000 && got == ref) {
        got = reg_stress(iters);
        rounds++;
    }
    csr_clear(mstatus, MSTATUS_MIE);
    csr_clear(mie, MIE_MTIE);
    uint32_t n = g_ticks;
    report(got == ref && n >= 8, "irq_during_reg_stress", "hash differs from no-irq run", got);
    kprintf("info: %u timer interrupts over %u reg_stress rounds\n", n, rounds);
}

/* ------------------------------------------------------------ 11 bytes */
static void test_byte_half(void)
{
    static volatile uint32_t w;
    volatile uint8_t  *b = (volatile uint8_t *)&w;
    volatile uint16_t *h = (volatile uint16_t *)&w;
    volatile int8_t   *sb = (volatile int8_t *)&w;
    volatile int16_t  *sh = (volatile int16_t *)&w;
    uint32_t err = 0;
    w = 0;
    b[0] = 0x11; b[1] = 0x22; b[2] = 0x83; b[3] = 0xf4;
    if (w != 0xf4832211u) err |= 1;
    if (sb[2] != (int8_t)0x83 || b[2] != 0x83) err |= 2;
    h[1] = 0x8001;
    if (w != 0x80012211u) err |= 4;
    if (sh[1] != (int16_t)0x8001 || h[1] != 0x8001) err |= 8;
    report(err == 0, "byte_half_load_store", "lane/extension mismatch, bitmask", w);
}

/* ------------------------------------------------------------ 12 march */
static uint32_t march_buf[128];

static void test_march(void)
{
    uint32_t err = 0;
    for (int i = 0; i < 128; i++)
        march_buf[i] = (uint32_t)&march_buf[i] ^ 0x5a5a5a5au;
    for (int i = 0; i < 128; i++) {
        if (march_buf[i] != ((uint32_t)&march_buf[i] ^ 0x5a5a5a5au)) err++;
        march_buf[i] = ~march_buf[i];
    }
    for (int i = 127; i >= 0; i--)
        if (march_buf[i] != ~((uint32_t)&march_buf[i] ^ 0x5a5a5a5au)) err++;
    for (int bit = 0; bit < 32; bit++) {
        march_buf[bit] = 1u << bit;
        if (march_buf[bit] != (1u << bit)) err++;
    }
    report(err == 0, "ram_march_512b", "mismatching words", err);
}

/* ------------------------------------------------------------ 13 sw math */
struct mvec { int32_t a, b, prod, quot, rem; };
static const struct mvec mv[] = {
    {          7,   3,          21,          2,  1 },
    {         -7,   3,         -21,         -2, -1 },
    {          7,  -3,         -21,         -2,  1 },
    {     100000, 300,    30000000,        333, 100 },
    {    -123457,  -7,      864199,      17636, -5 },
    {          5,   0,           0,         -1,  5 },     /* RISC-V div-by-0 */
    { (int32_t)0x80000000, -1, (int32_t)0x80000000, (int32_t)0x80000000, 0 },
};

static void test_sw_math(void)
{
    uint32_t err = 0;
    for (unsigned i = 0; i < sizeof mv / sizeof mv[0]; i++) {
        volatile int32_t a = mv[i].a, b = mv[i].b;
        if ((uint32_t)a * (uint32_t)b != (uint32_t)mv[i].prod) err |= 1u << (3 * i);
        if (a / b != mv[i].quot) err |= 2u << (3 * i);
        if (a % b != mv[i].rem)  err |= 4u << (3 * i);
    }
    volatile uint32_t u = 0xfffffff0u, d = 10;
    if (u / d != 429496728u || u % d != 0u) err |= 1u << 30;
    report(err == 0, "rv32i_soft_mul_div", "vector mismatch, bitmask", err);
}

int main(void)
{
    uart_init(UART_DIV);
    kprintf("\nboot: rv32i bare-metal firmware\n");
    kprintf("info: image %u bytes (text+rodata+data), bss %u bytes, stack top 0x%08x\n",
            (uint32_t)(__data_end - _start), (uint32_t)(__bss_end - __bss_start),
            (uint32_t)__stack_top);

    test_bss_data();
    test_stack();
    test_csr_ops();
    test_counters();
    test_ecall();
    test_ebreak();
    test_illegal();
    test_mret();
    test_timer_irq();
    test_irq_stress();
    test_byte_half();
    test_march();
    test_sw_math();

    kprintf("info: %u traps taken\n", g_trap_count);
    kprintf("RESULT: %u/%u tests passed\n", (uint32_t)(tests - failures), (uint32_t)tests);
    return failures;
}
