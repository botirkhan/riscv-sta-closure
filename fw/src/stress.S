/* stress.S - uint32_t reg_stress(uint32_t iters)
 * Keeps all 15 caller-saved registers t0-t6, a0-a7 live and changing on
 * every instruction, then folds them into one hash. Run once with
 * interrupts off and once with a fast timer interrupt: the hashes match only
 * if every trap saves/restores state exactly and the interrupted
 * instruction is neither lost nor run twice. */
    .section .text
    .globl reg_stress
reg_stress:
    mv      a7, a0                   /* loop counter */
    li      t0, 0x01234567
    li      t1, 0x89abcdef
    li      t2, 0x13579bdf
    li      t3, 0x2468ace0
    li      t4, 0x0f1e2d3c
    li      t5, 0x4b5a6978
    li      t6, 0x7c6d5e4f
    li      a0, 0x31415926
    li      a1, 0x27182818
    li      a2, 0x16180339
    li      a3, 0x14142135
    li      a4, 0x17320508
    li      a5, 0x22360679
    li      a6, 0x0badf00d
1:  add     t0, t0, t1
    add     t1, t1, t2
    sub     t2, t2, t3
    add     t3, t3, t4
    xor     t4, t4, t0
    add     t5, t5, t4
    slli    a6, t5, 3
    add     t6, t6, a6
    add     a0, a0, t6
    srli    a6, a0, 7
    add     a1, a1, a6
    sub     a2, a2, a1
    add     a3, a3, a2
    add     a4, a4, a3
    xor     a5, a5, a4
    add     t0, t0, a5
    addi    a7, a7, -1
    bnez    a7, 1b
    /* fold */
    add     a0, a0, t0
    add     a0, a0, t1
    add     a0, a0, t2
    add     a0, a0, t3
    add     a0, a0, t4
    add     a0, a0, t5
    add     a0, a0, t6
    add     a0, a0, a1
    add     a0, a0, a2
    add     a0, a0, a3
    add     a0, a0, a4
    add     a0, a0, a5
    add     a0, a0, a6
    ret
