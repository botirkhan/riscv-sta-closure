/* platform.h - memory map shared by QEMU `virt` and the RV32I SoC */
#ifndef PLATFORM_H
#define PLATFORM_H
#include <stdint.h>

#define FINISHER_BASE   0x00100000u   /* sifive_test on QEMU */
#define FINISH_PASS     0x5555u
#define FINISH_FAIL     0x3333u       /* | (code << 16) */

#define CLINT_MTIMECMP  0x02004000u
#define CLINT_MTIME     0x0200BFF8u

#define UART_BASE       0x10000000u   /* ns16550a */
#define UART_THR        0
#define UART_DLL        0
#define UART_DLM        1
#define UART_LCR        3
#define UART_LSR        5
#define UART_LSR_THRE   0x20u

#ifndef UART_DIV
#define UART_DIV        8             /* SoC: bit time = PRESCALE * UART_DIV clocks */
#endif
#ifndef TICK
#define TICK            400           /* timer period in mtime units */
#endif

#define REG32(a)  (*(volatile uint32_t *)(uintptr_t)(a))
#define REG8(a)   (*(volatile uint8_t  *)(uintptr_t)(a))

/* uart.c */
void uart_init(uint32_t divisor);
void uart_putc(char c);
void uart_puts(const char *s);

/* clint.c */
uint64_t clint_mtime(void);
void     clint_set_cmp(uint64_t t);

/* kprintf.c: %c %s %d %u %x with optional 0-pad width */
void kprintf(const char *fmt, ...);

/* trap.c */
extern volatile uint32_t g_ticks, g_tick_period, g_tick_limit;
extern volatile uint32_t g_last_cause, g_last_epc, g_expect_trap, g_trap_count;
uint32_t trap_handler(uint32_t mcause, uint32_t mepc, uint32_t *frame);
void     platform_exit(int failures);

/* stress.S */
uint32_t reg_stress(uint32_t iters);

/* libgcc_rv32i.c */
void *memset(void *d, int c, unsigned n);
void *memcpy(void *d, const void *s, unsigned n);
#endif
