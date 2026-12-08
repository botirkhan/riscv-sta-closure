/* start.S - reset entry (crt0) for RV32I, machine mode.
 * QEMU `virt` (-bios none) and the SoC both start here at 0x8000_0000. */
    .section .text.init, "ax"
    .globl _start
_start:
    /* global pointer first, with relaxation off so `la gp` is not itself
       rewritten into a gp-relative access */
    .option push
    .option norelax
    la      gp, __global_pointer$
    .option pop

    la      sp, __stack_top          /* full-descending, 16-byte aligned */

    la      t0, trap_entry           /* direct-mode trap vector */
    csrw    mtvec, t0
    csrw    mie, zero                /* no interrupt sources enabled */
    csrci   mstatus, 0x8             /* MIE = 0 */

#ifndef BUG_FW_NO_BSS_CLEAR
    /* zero .bss: RAM powers up with garbage on real hardware */
    la      t0, __bss_start
    la      t1, __bss_end
1:  bgeu    t0, t1, 2f
    sw      zero, 0(t0)
    addi    t0, t0, 4
    j       1b
2:
#endif

    /* .data is linked and loaded in place (LMA == VMA, image runs from RAM),
       so there is nothing to copy */

    call    main
    /* main returns the number of failed tests */
    call    platform_exit
3:  wfi
    j       3b
