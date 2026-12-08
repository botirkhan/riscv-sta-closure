# Synthesis, SDC & STA Closure Study for an RV32I Core

[![sta-closure](https://github.com/botirkhan/riscv-sta-closure/actions/workflows/ci.yml/badge.svg)](https://github.com/botirkhan/riscv-sta-closure/actions/workflows/ci.yml)

This project takes the 5-stage RV32I core from my [riscv-baremetal-boot](https://github.com/botirkhan/riscv-baremetal-boot) project and closes timing on it in the SkyWater 130 nm library (`sky130_fd_sc_hd`), working at the RTL and constraint level:

- **Three SDC sets** that each add a layer of constraints. C0 has clocks only. C1 adds I/O budgets, uncertainty, drive/load and DRV limits. C2 adds false and multicycle paths.
- **Three RTL timing fixes**, each behind a define. Every fix is checked to be **cycle-exact** against the original core by running firmware on all of them.
- **Multi-corner STA** with Yosys (slang frontend), an OpenROAD `repair_design` pre-placement pass and OpenSTA at the ss / tt / ff corners. A Python parser turns every report into a QoR table and plots.
- **A CI timing gate.** The build fails on a negative setup or hold WNS at any corner, on new violating endpoints, or on new unconstrained endpoints.
- **A Vivado cross-check.** Each RTL variant is placed and routed out of context on an Artix-7.

The flow is pre-CTS with ideal clocks and no parasitics. It is a logic-level timing study, not a sign-off-grade physical flow.

## Results

### RTL fixes: register-to-register timing (C0, ss_100C_1v60)

| Variant | What changed | Worst reg-to-reg arrival | Slack @ 7 ns | Area (µm²) | Cells | Power, ss (mW) |
|---|---|---:|---:|---:|---:|---:|
| `base` | original core | 6.784 ns | **−0.096** (2 endpoints) | 124,150 | 17,356 | 89.4 |
| `r1` | R1: forwarding select computed in ID, registered into ID/EX | 6.265 ns | +0.464 | 125,515 | 17,789 | 89.2 |
| `r1_r2` | + R2: flush clears only valid + ctrl bits of IF/ID and ID/EX | 5.989 ns | +0.726 | 123,232 | 17,241 | 86.5 |
| `r1_r2_r3` | + R3: byte/half load alignment as a lane mux merged into the WB mux | **5.876 ns** | **+0.839** | 123,292 | 17,093 | **81.3** |

Overall, the worst internal path is **13.4 % shorter** (6.784 → 5.876 ns). Power at the ss corner drops by 9.0 %, with 0.7 % less area. All four variants run the same firmware with identical cycle, instruction, trap, IRQ and UART counts.

### Constraint layers at the 10.5 ns sign-off clock

From [docs/qor.md](docs/qor.md); the C0/C1/C2 rows are for `base`:

| Step | ss setup WNS (ns) | Violating endpoints | Unconstrained endpoints | Note |
|---|---:|---:|---:|---|
| C0 clocks only | +3.404 | 0 | 364 | Every I/O path is unconstrained, so it looks clean but isn't |
| C1 + I/O budgets | −4.154 | 32 | 1 | Combinational debug feed-through `dbg_reg_addr → dbg_reg_data` |
| C2 + false/multicycle | +0.295 | 0 | 1 | Debug ports set as false paths; `mtime` gets a multicycle path (setup 4 / hold 3, prescaler 4) |
| C2, `r1_r2_r3` | **+0.171** (tt +1.545, ff +2.081) | 0 | 1 | **Gate passes at all three corners; hold ≥ +0.182 ns** |

The one unconstrained endpoint left is the forwarded `mem_clk` output port.

### Full-I/O clock sweep (C2, ss, setup WNS in ns)

| Variant | 7 ns | 9 ns | 10 ns | 11 ns |
|---|---:|---:|---:|---:|
| `base` | −0.755 | −0.155 | +0.145 | +0.445 |
| `r1` | −0.997 | −0.397 | −0.097 | +0.203 |
| `r1_r2` | −0.947 | −0.347 | −0.047 | +0.253 |
| `r1_r2_r3` | −0.879 | −0.279 | +0.021 | +0.321 |

With the full I/O budget, the limiting path is not inside the core. It runs from `dmem_rdata` into MEM/WB, and the SRAM-style budget gives it only 30 % of the cycle. On that input path, R1 costs about 0.24 ns of slack (+0.295 → +0.053 ns at 10.5 ns), and R2 + R3 win back about half of it (+0.171 ns). So I signed off at **10.5 ns (95 MHz)**, where every variant passes. The 7 ns result above is the register-to-register (core-internal) figure. The way to fix the I/O-limited path is to register the read data, but that adds a pipeline cycle, so it is left out of this cycle-exact study.

![WNS by step](docs/img/qor_wns.png)
![TNS by step](docs/img/qor_tns.png)

### Vivado cross-check (Artix-7 xc7a100t-1, OOC place + route, 10 ns)

| Variant | WNS (ns) | Failing endpoints | Fmax (MHz) | LUTs | FFs | Logic levels |
|---|---:|---:|---:|---:|---:|---:|
| `base` | −0.444 | 127 / 3939 | 95.7 | 1758 | 1053 | 12 |
| `r1` | +0.199 | 0 | 102.0 | 1710 | 1047 | 14 |
| `r1_r2` | +0.614 | 0 | 106.5 | 1738 | 1047 | 8 |
| `r1_r2_r3` | +0.520 | 0 | 105.5 | 1749 | 1047 | 8 |

The FPGA reaches the same conclusion independently. `base` fails on the ID/EX flush-reset path, and R1 + R2 move it to **106.5 MHz (+11 %)**. Details: [docs/fpga_xcheck.md](docs/fpga_xcheck.md).

### Functional sign-off

- **xsim (Vivado 2026.1):** **32/32** runs pass (4 variants × 8 seeds, 13 firmware self-tests each, 416 checks). All variants are cycle-exact: 1,018,257 cycles and 716,812 instructions each. [docs/xsim/test_results.md](docs/xsim/test_results.md)
- **Mutation testing:** **9/9** injected bugs are caught, including one per RTL fix (`BUG_FWDID_OLD_STAGE`, `BUG_FLUSH_VALID_ONLY`, `BUG_FASTLOAD_LANE`). [docs/xsim/mutation_results.md](docs/xsim/mutation_results.md)
- **CI:** Verilator plus riscv64 gcc run the same matrix on every push.

## Layout

| Path | Contents |
|---|---|
| `rtl/core`, `rtl/soc` | RV32I core with the `OPT_FWD_ID` / `OPT_NARROW_FLUSH` / `OPT_FAST_LOAD` defines, and the CLINT, RAM and UART |
| `rtl/asic/sta_top.sv` | Synthesis top: core + CLINT, with registered `rst`/`ce` and external imem/dmem ports |
| `sdc/` | `c0_clocks.sdc`, `c1_io.sdc`, `c2_exceptions.sdc` |
| `flow/` | ABC delay script, OpenROAD repair (`repair.tcl`), OpenSTA report script (`sta.tcl`) |
| `scripts/qor_flow.py` | Synthesis → repair → STA for variants × SDC sets × corners × periods |
| `scripts/qor_report.py` | Report parser: `qor/qor.csv`, `qor/results.json`, `docs/qor.md`, plots |
| `scripts/check_qor.py` + `qor/gate.json` | CI timing gate |
| `scripts/run_func_regression.py` | Firmware regression, cycle-exact compare, mutants (xsim or Verilator) |
| `scripts/fpga_xcheck.py`, `fpga/` | Vivado OOC cross-check |

## Running

The QoR flow runs inside the LibreLane image, which provides Yosys + slang, OpenROAD and OpenSTA, with the PDK from `ciel` (as in CI):

```sh
ciel enable --pdk-family sky130 8afc8346a57fe1ab7934ba5a6056ea8b43078e71
docker run --rm --user "$(id -u):$(id -g)" -v "$PWD:$PWD" -w "$PWD" \
  -v "$HOME/.ciel:$HOME/.ciel" -e PDK_ROOT="$HOME/.ciel" -e HOME=/tmp \
  ghcr.io/librelane/librelane:3.0.17 python3 scripts/qor_flow.py --period 7 9 10 10.5 11
python scripts/qor_report.py && python scripts/check_qor.py
```

To run the functional regression on Windows with Vivado, use `run_sim.bat`. Use `quick_sim.bat` for a single seed.

## License

MIT
