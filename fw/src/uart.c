/* uart.c - polled ns16550 transmit driver */
#include "platform.h"

void uart_init(uint32_t divisor)
{
    REG8(UART_BASE + UART_LCR) = 0x80;                 /* DLAB = 1 */
    REG8(UART_BASE + UART_DLL) = divisor & 0xff;
    REG8(UART_BASE + UART_DLM) = (divisor >> 8) & 0xff;
    REG8(UART_BASE + UART_LCR) = 0x03;                 /* 8N1, DLAB = 0 */
}

void uart_putc(char c)
{
    if (c == '\n')
        uart_putc('\r');
    while (!(REG8(UART_BASE + UART_LSR) & UART_LSR_THRE))
        ;                                              /* wait for THR empty */
    REG8(UART_BASE + UART_THR) = (uint8_t)c;
}

void uart_puts(const char *s)
{
    while (*s)
        uart_putc(*s++);
}
