#!/usr/bin/env python3
"""run_func_regression.py - functional sign-off for the timing fixes.

The timing fixes (R1 OPT_FWD_ID, R2 OPT_NARROW_FLUSH, R3 OPT_FAST_LOAD) must not change what the
core does. Every RTL variant boots the same firmware images (13 self-tests,
timer interrupts, UART driver) on soc_top, and the script checks that
  * every run passes (pass code + UART transcript == tests/expected_uart.txt)
  * every variant takes exactly the same number of cycles, retires the same
    instructions and takes the same traps as the baseline, per seed
    (the fixes are meant to be cycle-exact)
  * injected bugs (core mutants + broken versions of each fix) are caught.

Every seed rebuilds the firmware with a different UART divisor and timer
period and powers the RAM up with a different garbage pattern.

Examples
  python scripts/run_func_regression.py --sim xsim --cc zig --seeds 8
  python scripts/run_func_regression.py --sim verilator --cc gcc --seeds 8
Outputs: docs/test_results.md, docs/mutation_results.md,
         reports/regression.json, reports/junit.xml
"""
import argparse
import functools
import json
import os
import random
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

print = functools.partial(print, flush=True)  # noqa: A001 - live logs

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build"
VIVADO_BIN = Path(os.environ.get("VIVADO_BIN", r"C:\AMDDesignTools\2026.1\Vivado\bin"))

RTL = ["rtl/core/riscv_pkg.sv", "rtl/core/alu.sv", "rtl/core/branch_unit.sv",
       "rtl/core/control_unit.sv", "rtl/core/forwarding_unit.sv",
       "rtl/core/hazard_unit.sv", "rtl/core/imm_gen.sv", "rtl/core/pipe_reg.sv",
       "rtl/core/regfile.sv", "rtl/core/csr_unit.sv", "rtl/core/riscv_core.sv",
       "rtl/soc/ram_dp.sv", "rtl/soc/uart16550_tx.sv", "rtl/soc/clint.sv",
       "rtl/soc/soc_top.sv",
       "tb/tb_soc.sv"]
FW_SRC = ["fw/src/start.S", "fw/src/trap_entry.S", "fw/src/stress.S",
          "fw/src/main.c", "fw/src/trap.c", "fw/src/uart.c", "fw/src/clint.c",
          "fw/src/kprintf.c", "fw/src/libgcc_rv32i.c"]

VARIANTS = {                       # name -> defines
    "base":  [],
    "r1":    ["OPT_FWD_ID"],
    "r1_r2": ["OPT_FWD_ID", "OPT_NARROW_FLUSH"],
    "r1_r2_r3": ["OPT_FWD_ID", "OPT_NARROW_FLUSH", "OPT_FAST_LOAD"],
}
FINAL = "r1_r2_r3"

# Mutants run on the final variant. The first two break the timing fixes.
RTL_MUTANTS = {
    "BUG_FWDID_OLD_STAGE": "R1: ID compares against EX/MEM + MEM/WB (today's stages) instead of ID/EX + EX/MEM",
    "BUG_FLUSH_VALID_ONLY": "R2: redirect clears only ID/EX.valid, leaving ctrl (reg_write, mem_write) live",
    "BUG_FASTLOAD_LANE": "R3: byte loads read lane 3-offset instead of lane offset",
    "BUG_MEPC_NEXT":     "exception saves mepc = PC+4 instead of the faulting PC",
    "BUG_MRET_NO_MIE":   "MRET does not restore mstatus.MIE from MPIE",
    "BUG_CSRRC_SET":     "CSRRC/CSRRCI set bits instead of clearing them",
    "BUG_IRQ_NO_SQUASH": "interrupted instruction still commits (runs twice after MRET)",
    "BUG_SB_LANE":       "SB always writes byte lane 0",
    "BUG_UART_THRE":     "UART LSR.THRE reads 1 while a byte is still shifting out",
}

DEFAULT_CFG = {"uart_div": 8, "tick": 400}   # the canonical image


def run(cmd, cwd=None, timeout=900, env=None):
    p = subprocess.run(cmd, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                       text=True, timeout=timeout, env=env)
    return p.returncode, p.stdout


# ----------------------------------------------------------------- firmware
def build_fw(cc, out_dir, uart_div, tick, defines=()):
    out_dir.mkdir(parents=True, exist_ok=True)
    elf = out_dir / "fw.elf"
    flags = ["-Os", "-ffreestanding", "-nostdlib", "-fno-pic", "-mcmodel=medany",
             "-Wall", "-Wextra", "-g", f"-I{ROOT / 'fw/include'}",
             "-T", str(ROOT / "fw/link.ld"), "-Wl,--gc-sections",
             f"-DUART_DIV={uart_div}", f"-DTICK={tick}"] + [f"-D{d}" for d in defines]
    if cc == "gcc":
        cmd = ["riscv64-unknown-elf-gcc", "-march=rv32i_zicsr", "-mabi=ilp32"]
    else:   # clang through `python -m ziglang cc` (pip install ziglang)
        cmd = [sys.executable, "-m", "ziglang", "cc", "-target", "riscv32-freestanding-none",
               "-mcpu=generic_rv32+zicsr"]
    rc, out = run(cmd + flags + ["-o", str(elf)] + [str(ROOT / s) for s in FW_SRC])
    if rc:
        sys.exit(f"firmware build failed:\n{out}")
    hexf = out_dir / "fw.hex"
    rc, out = run([sys.executable, str(ROOT / "scripts/elf2hex.py"), str(elf), str(hexf),
                   "--json", str(out_dir / "sizes.json")])
    if rc:
        sys.exit(f"elf2hex failed:\n{out}")
    return elf, hexf, json.load(open(out_dir / "sizes.json"))


# ----------------------------------------------------------------- simulators
def build_sim(sim, defines=()):
    tag = "_".join(d.lower() for d in defines) or "clean"
    wd = BUILD / f"{sim}_{tag}"
    if wd.exists():
        shutil.rmtree(wd)
    wd.mkdir(parents=True)
    srcs = [str(ROOT / f) for f in RTL]
    if sim == "xsim":
        dflags = sum((["-d", d] for d in defines), [])
        rc, out = run([str(VIVADO_BIN / "xvlog.bat"), "-sv"] + dflags + srcs, cwd=wd)
        if rc:
            sys.exit(f"xvlog failed:\n{out}")
        rc, out = run([str(VIVADO_BIN / "xelab.bat"), "tb_soc", "-s", "snap",
                       "-timescale", "1ns/1ps"], cwd=wd)
        if rc:
            sys.exit(f"xelab failed:\n{out}")
    else:
        dflags = [f"-D{d}" for d in defines]
        rc, out = run(["verilator", "--binary", "--timing", "-j", "0", "-O2",
                       "-Wno-fatal", "-Wno-lint", "-Wno-style", "--top-module", "tb_soc",
                       "-Mdir", str(wd / "obj_dir")] + dflags + srcs, cwd=wd, timeout=1800)
        if rc:
            sys.exit(f"verilator failed:\n{out}")
    return wd


def run_sim(sim, wd, hexf, uart_div, fill, run_dir, maxcyc):
    run_dir.mkdir(parents=True, exist_ok=True)
    log = run_dir / "uart_rtl.log"
    plus = {"HEX": hexf.as_posix(), "FILL": fill, "UART_DIV": uart_div,
            "MAXCYC": maxcyc, "UART_LOG": log.as_posix()}
    t0 = time.time()
    if sim == "xsim":
        # xsim.bat splits arguments on '=' and ',', so pass them in a file
        opts = run_dir / "opts.txt"
        opts.write_text("-R\n" + "".join(f"-testplusarg {k}={v}\n" for k, v in plus.items()))
        rc, out = run([str(VIVADO_BIN / "xsim.bat"), "snap", "-f", str(opts)], cwd=wd,
                      timeout=1800)
    else:
        rc, out = run([str(wd / "obj_dir" / "Vtb_soc")] + [f"+{k}={v}" for k, v in plus.items()],
                      cwd=run_dir, timeout=1800)
    wall = time.time() - t0
    (run_dir / "sim.log").write_text(out[-200_000:])
    m = re.search(r"TBSTAT (.*)", out)
    stat = {"status": "NO_TBSTAT"}
    if m:
        for kv in m.group(1).split():
            k, v = kv.split("=", 1)
            stat[k] = v if k in ("status", "code") else int(v)
    stat["wall_s"] = round(wall, 2)
    uart = log.read_text(errors="replace") if log.exists() else ""
    return stat, uart


def run_qemu(elf, run_dir):
    run_dir.mkdir(parents=True, exist_ok=True)
    try:
        p = subprocess.run(["qemu-system-riscv32", "-machine", "virt", "-bios", "none",
                            "-kernel", str(elf), "-nographic", "-no-reboot"],
                           stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                           stderr=subprocess.STDOUT, timeout=60)
        out, rc = p.stdout.decode(errors="replace"), p.returncode
    except subprocess.TimeoutExpired as e:
        out, rc = (e.stdout or b"").decode(errors="replace"), "TIMEOUT"
    (run_dir / "uart_qemu.log").write_text(out)
    return rc, out


def run_gdb(elf, run_dir):
    """Boot under QEMU's gdbstub, stop at main and at the first trap."""
    run_dir.mkdir(parents=True, exist_ok=True)
    q = subprocess.Popen(["qemu-system-riscv32", "-machine", "virt", "-bios", "none",
                          "-kernel", str(elf), "-nographic", "-no-reboot", "-S",
                          "-gdb", "tcp::1234"],
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL)
    time.sleep(1.0)
    script = run_dir / "smoke.gdb"
    script.write_text("\n".join([
        "set pagination off", "set confirm off",
        "target remote :1234",
        "printf \"RESET_PC=0x%08x\\n\", $pc",
        "break main", "continue",
        "printf \"AT_MAIN pc=0x%08x sp=0x%08x\\n\", $pc, $sp",
        "stepi 4",
        "break trap_handler", "continue",
        "printf \"AT_TRAP mcause=0x%x mepc=0x%08x\\n\", $a0, $a1",
        "bt 2",
        "kill", "quit"]) + "\n")
    rc, out = run(["gdb-multiarch", "-batch", "-x", str(script), str(elf)], timeout=120)
    q.kill()
    (run_dir / "gdb.log").write_text(out)
    m_reset = re.search(r"RESET_PC=0x([0-9a-f]+)", out)
    m_main = re.search(r"AT_MAIN pc=0x([0-9a-f]+) sp=0x([0-9a-f]+)", out)
    m_trap = re.search(r"AT_TRAP mcause=0x([0-9a-f]+) mepc=0x([0-9a-f]+)", out)
    ok = bool(m_main and m_trap and int(m_trap.group(1), 16) == 11)
    return {"ok": ok, "reset_pc": m_reset and "0x" + m_reset.group(1),
            "main_pc": m_main and "0x" + m_main.group(1),
            "first_trap_mcause": m_trap and int(m_trap.group(1), 16),
            "first_trap_mepc": m_trap and "0x" + m_trap.group(2)}


# ----------------------------------------------------------------- checking
def normalize(text):
    lines = []
    for ln in text.replace("\r", "").split("\n"):
        ln = ln.rstrip()
        if not ln or ln.startswith("info:"):
            continue
        lines.append(ln)
    return lines


def compare(lines, expected):
    """Return (#expected lines matched, first mismatch or None)."""
    good = 0
    for i, exp in enumerate(expected):
        got = lines[i] if i < len(lines) else "<missing>"
        if got != exp:
            return good, f"line {i + 1}: expected '{exp}' got '{got}'"
        good += 1
    if len(lines) > len(expected):
        return good, f"extra line: '{lines[len(expected)]}'"
    return good, None


def info_lines(text):
    return [ln.strip() for ln in text.replace("\r", "").split("\n") if ln.startswith("info:")]


def seed_cfg(seed):
    if seed == 0:
        return dict(DEFAULT_CFG)
    r = random.Random(seed * 7919)
    return {"uart_div": r.randint(4, 12), "tick": r.randrange(300, 901, 20)}


# ----------------------------------------------------------------- main
def boot(a, wd, seed, rd, expected, fw_defines=()):
    cfg = seed_cfg(seed)
    elf, hexf, sizes = build_fw(a.cc, rd, cfg["uart_div"], cfg["tick"], fw_defines)
    stat, uart = run_sim(a.sim, wd, hexf, cfg["uart_div"], seed + 1, rd, a.maxcyc)
    lines = normalize(uart)
    good, err = compare(lines, expected)
    ok = stat.get("status") == "PASS" and err is None and stat.get("frame_err", 1) == 0
    return {"seed": seed, **cfg, "fill": seed + 1, "sizes": sizes, "rtl": stat,
            "lines_ok": good, "err": err,
            "fw_tests_passed": sum(1 for ln in lines if ln.startswith("[PASS]")),
            "info": info_lines(uart), "ok": ok, "uart": lines}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sim", choices=["xsim", "verilator"], default="xsim")
    ap.add_argument("--cc", choices=["zig", "gcc"], default="zig")
    ap.add_argument("--seeds", type=int, default=8, help="seed 0 = canonical image")
    ap.add_argument("--mutant-seeds", type=int, default=2)
    ap.add_argument("--maxcyc", type=int, default=3_000_000)
    ap.add_argument("--variants", default=",".join(VARIANTS))
    ap.add_argument("--no-mutants", action="store_true")
    a = ap.parse_args()
    variants = [v for v in a.variants.split(",") if v]

    expected = normalize((ROOT / "tests/expected_uart.txt").read_text())
    for d in (BUILD, ROOT / "docs", ROOT / "reports"):
        d.mkdir(exist_ok=True)
    t_start = time.time()

    results = {}
    for v in variants:
        print(f"== variant {v}: defines {VARIANTS[v] or '(none)'} ({a.sim})")
        wd = build_sim(a.sim, VARIANTS[v])
        runs = []
        for seed in range(a.seeds):
            r = boot(a, wd, seed, BUILD / "runs" / v / f"seed{seed}", expected)
            runs.append(r)
            s = r["rtl"]
            print(f"  seed {seed}: div={r['uart_div']:2d} tick={r['tick']} {s.get('status')} "
                  f"cycles={s.get('cycles')} instret={s.get('instret')} traps={s.get('traps')} "
                  f"irqs={s.get('irqs')} lines={r['lines_ok']}/{len(expected)}"
                  + ("" if r["ok"] else f"  FAIL {r['err']}"))
        results[v] = runs

    # cycle-exact check against the first variant (the baseline)
    ref = variants[0]
    equiv = {}
    for v in variants[1:]:
        diffs = []
        for r0, r1 in zip(results[ref], results[v]):
            for k in ("cycles", "instret", "traps", "irqs", "chars"):
                if r0["rtl"].get(k) != r1["rtl"].get(k):
                    diffs.append(f"seed{r0['seed']} {k} {r0['rtl'].get(k)} -> {r1['rtl'].get(k)}")
            if r0["uart"] != r1["uart"]:
                diffs.append(f"seed{r0['seed']} UART transcript differs")
        equiv[v] = diffs
        print(f"== {v} vs {ref}: " + ("cycle-exact on every seed" if not diffs else "; ".join(diffs[:5])))

    mutants = []
    if not a.no_mutants:
        for name, desc in RTL_MUTANTS.items():
            wd = build_sim(a.sim, VARIANTS[FINAL] + [name])
            caught, detail = None, ""
            for seed in range(a.mutant_seeds):
                r = boot(a, wd, seed, BUILD / "mutants" / name / f"seed{seed}", expected)
                if not r["ok"]:
                    fails = [ln for ln in r["uart"] if ln.startswith(("[FAIL]", "FATAL"))]
                    caught = seed
                    detail = f"{r['rtl'].get('status')}: " + (fails[0] if fails else (r["err"] or ""))
                    break
            mutants.append({"name": name, "desc": desc, "caught": caught is not None, "seed": caught,
                            "detail": "".join(c if 32 <= ord(c) < 127 else "?" for c in detail[:160])})
            print(f"mutant {name}: {'CAUGHT' if caught is not None else 'MISSED'} {detail[:120]}")

    elapsed = round(time.time() - t_start, 1)
    summary = write_reports(a, variants, results, equiv, mutants, expected, elapsed)
    ok = (summary["runs_passed"] == summary["runs_total"] and summary["cycle_exact"]
          and all(m["caught"] for m in mutants))
    print(f"== {'PASS' if ok else 'FAIL'}  runs {summary['runs_passed']}/{summary['runs_total']}  "
          f"cycle-exact {summary['cycle_exact']}  mutants {summary['mutants_caught']}/{len(mutants)}"
          f"  ({elapsed} s)")
    sys.exit(0 if ok else 1)


def write_reports(a, variants, results, equiv, mutants, expected, elapsed):
    allruns = [r for v in variants for r in results[v]]
    per = {}
    for v in variants:
        rs = results[v]
        per[v] = {"defines": VARIANTS[v], "runs": len(rs), "passed": sum(r["ok"] for r in rs),
                  "fw_tests_passed": sum(r["fw_tests_passed"] for r in rs),
                  "cycles": sum(r["rtl"].get("cycles", 0) for r in rs),
                  "instret": sum(r["rtl"].get("instret", 0) for r in rs),
                  "traps": sum(r["rtl"].get("traps", 0) for r in rs),
                  "irqs": sum(r["rtl"].get("irqs", 0) for r in rs),
                  "chars": sum(r["rtl"].get("chars", 0) for r in rs),
                  "frame_errors": sum(r["rtl"].get("frame_err", 0) for r in rs)}
    summary = {
        "sim": a.sim, "cc": a.cc, "seeds": a.seeds, "variants": variants,
        "runs_total": len(allruns), "runs_passed": sum(r["ok"] for r in allruns),
        "fw_tests_per_run": len([e for e in expected if e.startswith("[PASS]")]),
        "fw_tests_passed": sum(r["fw_tests_passed"] for r in allruns),
        "uart_lines_checked": sum(r["lines_ok"] for r in allruns),
        "cycle_exact": all(not d for d in equiv.values()),
        "equivalence_diffs": equiv, "per_variant": per,
        "mutants_caught": sum(m["caught"] for m in mutants), "mutants_total": len(mutants),
        "elapsed_s": elapsed,
    }
    slim = {v: [{k: r[k] for k in r if k != "uart"} for r in results[v]] for v in variants}
    json.dump({"summary": summary, "runs": slim, "mutants": mutants},
              open(ROOT / "reports/regression.json", "w"), indent=2)

    cc = "GCC" if a.cc == "gcc" else "clang (zig cc)"
    L = [f"# Functional results ({a.sim}, firmware built with {cc})", "",
         f"Generated by `scripts/run_func_regression.py` in {elapsed} s.", "",
         f"- Runs passed: **{summary['runs_passed']}/{summary['runs_total']}** "
         f"({len(variants)} RTL variants x {a.seeds} seeds; {summary['fw_tests_per_run']} firmware "
         f"self-tests per run, {summary['fw_tests_passed']} passed in total)",
         f"- Cycle-exact vs `{variants[0]}` (cycles, instructions, traps, IRQs, UART chars and transcript, "
         f"every seed): **{'yes' if summary['cycle_exact'] else 'NO'}**", "",
         "| Variant | Defines | Runs | Cycles | Instret | Traps | IRQs | UART chars | Frame errors |",
         "|---|---|---:|---:|---:|---:|---:|---:|---:|"]
    for v in variants:
        p = per[v]
        L.append(f"| `{v}` | {' '.join(p['defines']) or '(baseline)'} | {p['passed']}/{p['runs']} | "
                 f"{p['cycles']:,} | {p['instret']:,} | {p['traps']:,} | {p['irqs']:,} | "
                 f"{p['chars']:,} | {p['frame_errors']} |")
    for v, d in equiv.items():
        if d:
            L += ["", f"Differences `{v}` vs `{variants[0]}`:", ""] + [f"- {x}" for x in d[:20]]
    L += ["", f"## Per seed (`{variants[-1]}`)", "",
          "| Seed | UART div | Tick | RAM fill | Status | Cycles | Instret | CPI | Traps | IRQs |",
          "|---:|---:|---:|---:|---|---:|---:|---:|---:|---:|"]
    for r in results[variants[-1]]:
        s = r["rtl"]
        cpi = s.get("cycles", 0) / max(1, s.get("instret", 1))
        L.append(f"| {r['seed']} | {r['uart_div']} | {r['tick']} | {r['fill']} | "
                 f"{'PASS' if r['ok'] else 'FAIL'} | {s.get('cycles', 0):,} | {s.get('instret', 0):,} | "
                 f"{cpi:.3f} | {s.get('traps', 0)} | {s.get('irqs', 0)} |")
    (ROOT / "docs/test_results.md").write_text("\n".join(L) + "\n")

    M = [f"# Mutation results ({a.sim}, on `{FINAL}`)", "",
         f"**{summary['mutants_caught']}/{len(mutants)} injected bugs caught.** "
         "A mutant is caught when a run does not reach the pass code or the UART "
         "transcript differs from `tests/expected_uart.txt`.", "",
         "| Mutant | Injected bug | Caught | Seed | First failure |", "|---|---|---|---:|---|"]
    for m in mutants:
        M.append(f"| `{m['name']}` | {m['desc']} | {'yes' if m['caught'] else '**NO**'} | "
                 f"{'' if m['seed'] is None else m['seed']} | {m['detail'].replace('|', '/')} |")
    (ROOT / "docs/mutation_results.md").write_text("\n".join(M) + "\n")

    cases = []
    for v in variants:
        for r in results[v]:
            msg = "" if r["ok"] else f'<failure message="{r["err"] or r["rtl"].get("status")}"/>'
            cases.append(f'  <testcase classname="boot.{v}" name="seed{r["seed"]}">{msg}</testcase>')
    for v, d in equiv.items():
        msg = "" if not d else f'<failure message="{len(d)} differences vs baseline"/>'
        cases.append(f'  <testcase classname="equivalence" name="{v}">{msg}</testcase>')
    for m in mutants:
        msg = "" if m["caught"] else '<failure message="mutant not detected"/>'
        cases.append(f'  <testcase classname="mutation" name="{m["name"]}">{msg}</testcase>')
    nfail = sum("<failure" in c for c in cases)
    (ROOT / "reports/junit.xml").write_text(
        f'<?xml version="1.0"?>\n<testsuite name="riscv-sta-closure-func" tests="{len(cases)}" '
        f'failures="{nfail}">\n' + "\n".join(cases) + "\n</testsuite>\n")
    return summary


if __name__ == "__main__":
    main()
