# Mutation results (xsim, on `r1_r2_r3`)

**9/9 injected bugs caught.** A mutant is caught when a run does not reach the pass code or the UART transcript differs from `tests/expected_uart.txt`.

| Mutant | Injected bug | Caught | Seed | First failure |
|---|---|---|---:|---|
| `BUG_FWDID_OLD_STAGE` | R1: ID compares against EX/MEM + MEM/WB (today's stages) instead of ID/EX + EX/MEM | yes | 0 | FAIL: line 1: expected 'boot: rv32i bare-metal firmware' got '<missing>' |
| `BUG_FLUSH_VALID_ONLY` | R2: redirect clears only ID/EX.valid, leaving ctrl (reg_write, mem_write) live | yes | 0 | TIMEOUT: line 1: expected 'boot: rv32i bare-metal firmware' got '<missing>' |
| `BUG_FASTLOAD_LANE` | R3: byte loads read lane 3-offset instead of lane offset | yes | 0 | FAIL: line 1: expected 'boot: rv32i bare-metal firmware' got 'ntoobvr : i23erabtem-f lawmri' |
| `BUG_MEPC_NEXT` | exception saves mepc = PC+4 instead of the faulting PC | yes | 0 | FAIL: [FAIL] 05 ecall_trap: mcause/mepc wrong (got 0x0000000b) |
| `BUG_MRET_NO_MIE` | MRET does not restore mstatus.MIE from MPIE | yes | 0 | TIMEOUT: [FAIL] 08 mret_restores_mie: mstatus after mret (got 0x00001880) |
| `BUG_CSRRC_SET` | CSRRC/CSRRCI set bits instead of clearing them | yes | 0 | TIMEOUT: [FAIL] 03 csr_rw_rs_rc_imm: CSR op mismatch, bitmask (got 0x0000002c) |
| `BUG_IRQ_NO_SQUASH` | interrupted instruction still commits (runs twice after MRET) | yes | 0 | FAIL: [FAIL] 10 irq_during_reg_stress: hash differs from no-irq run (got 0x00112983) |
| `BUG_SB_LANE` | SB always writes byte lane 0 | yes | 0 | FAIL: line 1: expected 'boot: rv32i bare-metal firmware' got '?????????????????????????????????????{?5???{?=????{?????{??????????????????????{=????{=????{=5???{ |
| `BUG_UART_THRE` | UART LSR.THRE reads 1 while a byte is still shifting out | yes | 0 | PASS: line 1: expected 'boot: rv32i bare-metal firmware' got 'o 3 rmafmrioig6 t e+daa)b 6 t,tko082' |
