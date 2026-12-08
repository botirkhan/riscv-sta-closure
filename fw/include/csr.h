/* csr.h - Zicsr access macros */
#ifndef CSR_H
#define CSR_H
#define csr_read(csr) ({ uint32_t __v; \
    __asm__ volatile ("csrr %0, " #csr : "=r"(__v) :: "memory"); __v; })
#define csr_write(csr, v) \
    __asm__ volatile ("csrw " #csr ", %0" :: "rK"(v) : "memory")
#define csr_set(csr, v) \
    __asm__ volatile ("csrs " #csr ", %0" :: "rK"(v) : "memory")
#define csr_clear(csr, v) \
    __asm__ volatile ("csrc " #csr ", %0" :: "rK"(v) : "memory")
#define csr_swap(csr, v) ({ uint32_t __o; \
    __asm__ volatile ("csrrw %0, " #csr ", %1" : "=r"(__o) : "r"(v) : "memory"); __o; })

#define MSTATUS_MIE   (1u << 3)
#define MSTATUS_MPIE  (1u << 7)
#define MSTATUS_MPP   (3u << 11)
#define MIE_MTIE      (1u << 7)
#define MIP_MTIP      (1u << 7)
#define MCAUSE_INT    0x80000000u
#endif
