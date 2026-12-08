/* trap_entry.S - save caller-saved state, call the C handler, MRET.
 * The C handler follows the ABI, so callee-saved s0-s11 are preserved by
 * it; we only need ra, t0-t6 and a0-a7 (16 registers). */
    .section .text
    .globl trap_entry
    .balign 4
trap_entry:
    addi    sp, sp, -80
    sw      ra,  0(sp)
    sw      t0,  4(sp)
    sw      t1,  8(sp)
    sw      t2, 12(sp)
    sw      a0, 16(sp)
    sw      a1, 20(sp)
    sw      a2, 24(sp)
    sw      a3, 28(sp)
    sw      a4, 32(sp)
    sw      a5, 36(sp)
    sw      a6, 40(sp)
    sw      a7, 44(sp)
    sw      t3, 48(sp)
    sw      t4, 52(sp)
    sw      t5, 56(sp)
    sw      t6, 60(sp)

    csrr    a0, mcause
    csrr    a1, mepc
    mv      a2, sp
    call    trap_handler             /* returns the PC to resume at */
    csrw    mepc, a0

    lw      ra,  0(sp)
    lw      t0,  4(sp)
#ifdef BUG_FW_TRAP_FRAME
    lw      t1,  4(sp)               /* mutant: restores t1 from t0's slot */
#else
    lw      t1,  8(sp)
#endif
    lw      t2, 12(sp)
    lw      a0, 16(sp)
    lw      a1, 20(sp)
    lw      a2, 24(sp)
    lw      a3, 28(sp)
    lw      a4, 32(sp)
    lw      a5, 36(sp)
    lw      a6, 40(sp)
    lw      a7, 44(sp)
    lw      t3, 48(sp)
    lw      t4, 52(sp)
    lw      t5, 56(sp)
    lw      t6, 60(sp)
    addi    sp, sp, 80
    mret
