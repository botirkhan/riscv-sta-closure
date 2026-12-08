#!/usr/bin/env python3
"""qor_flow.py - synthesis + multi-corner STA matrix, parsed into QoR records.

For every RTL variant: Yosys (slang frontend) maps sta_top onto the SKY130
sky130_fd_sc_hd library (tt corner, ABC script flow/abc_delay.script: map,
buffer, up/down-size against the clock target), then OpenROAD repair_design
(flow/repair.tcl) fixes max fanout / transition / capacitance on the nets ABC
cannot see (port or flop straight to many flop pins). OpenSTA times that netlist at the
tt / ss / ff corners under each constraint set (C0, C1, C2). Every run is
parsed into one record: setup WNS/TNS and violating endpoints, hold WNS/TNS,
unconstrained endpoints, critical-path start/end, clock skew, power, plus the
synthesis area and cell counts.

Runs where Yosys and OpenSTA live (the LibreLane container in CI):
  python3 scripts/qor_flow.py --pdk-root ~/.ciel --period 20 [25 ...]
Output: build/qor/results.json, build/qor/<run>/*.rpt, netlists
Standard library only (the container has no pandas).
"""
import argparse
import functools
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

print = functools.partial(print, flush=True)  # noqa: A001

ROOT = Path(__file__).resolve().parent.parent
TOP = "sta_top"
RTL = ["rtl/core/riscv_pkg.sv", "rtl/core/alu.sv", "rtl/core/branch_unit.sv",
       "rtl/core/control_unit.sv", "rtl/core/forwarding_unit.sv",
       "rtl/core/hazard_unit.sv", "rtl/core/imm_gen.sv", "rtl/core/pipe_reg.sv",
       "rtl/core/regfile.sv", "rtl/core/csr_unit.sv", "rtl/core/riscv_core.sv",
       "rtl/soc/clint.sv", "rtl/asic/sta_top.sv"]
VARIANTS = {"base": [], "r1": ["OPT_FWD_ID"], "r1_r2": ["OPT_FWD_ID", "OPT_NARROW_FLUSH"],
            "r1_r2_r3": ["OPT_FWD_ID", "OPT_NARROW_FLUSH", "OPT_FAST_LOAD"]}
SETS = {"c0": ["sdc/c0_clocks.sdc"],
        "c1": ["sdc/c0_clocks.sdc", "sdc/c1_io.sdc"],
        "c2": ["sdc/c0_clocks.sdc", "sdc/c1_io.sdc", "sdc/c2_exceptions.sdc"]}
CORNERS = {"tt": "sky130_fd_sc_hd__tt_025C_1v80.lib",
           "ss": "sky130_fd_sc_hd__ss_100C_1v60.lib",
           "ff": "sky130_fd_sc_hd__ff_n40C_1v95.lib"}
DONT_USE = ["*lpflow*", "*probe*", "*clkdly*", "*_bleeder*", "*_tap*", "*fill*", "*decap*",
            "*diode*", "*conb*", "*dlygate*", "*clkbuf_16*"]


def run(cmd, env=None, timeout=3600):
    p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                       env=env, timeout=timeout, cwd=ROOT)
    return p.returncode, p.stdout


def tool(*names):
    for n in names:
        if shutil.which(n):
            return n
    sys.exit(f"none of {names} on PATH")


# ----------------------------------------------------------------- synthesis
def synth(variant, period, lib, out):
    out.mkdir(parents=True, exist_ok=True)
    defines = " ".join(f"-D {d}" for d in VARIANTS[variant])
    dont = " ".join(f"-dont_use {d}" for d in DONT_USE)
    files = " ".join(RTL)
    net = out / "netlist.v"
    ys = f"""
read_slang {defines} --top {TOP} {files}
hierarchy -check -top {TOP}
synth -flatten -top {TOP}
opt_clean -purge
dfflibmap -liberty {lib} {dont}
opt
abc -liberty {lib} -D {int(period * 1000)} -script flow/abc_delay.script -constr {out}/abc.constr {dont}
opt_clean -purge
hilomap -singleton -hicell sky130_fd_sc_hd__conb_1 HI -locell sky130_fd_sc_hd__conb_1 LO
setundef -zero
insbuf -buf sky130_fd_sc_hd__buf_2 A X
opt_clean -purge
check
tee -o {out}/area.rpt stat -liberty {lib}
write_verilog -noattr -noexpr -nohex -nodec {net}
"""
    (out / "synth.ys").write_text(ys)
    (out / "abc.constr").write_text("set_driving_cell sky130_fd_sc_hd__buf_2\nset_load 0.017\n")
    t0 = time.time()
    rc, log = run([tool("yosys"), "-m", "slang", "-s", str(out / "synth.ys")])
    (out / "synth.log").write_text(log)
    if rc:
        sys.exit(f"yosys failed for {variant}:\n{log[-4000:]}")
    area = parse_area((out / "area.rpt").read_text())
    area["synth_s"] = round(time.time() - t0, 1)
    return net, area


def parse_area(txt):
    a = {}
    m = re.search(r"Chip area for (?:top )?module '\\?\S+':\s*([\d.]+)", txt)
    a["area_um2"] = float(m.group(1)) if m else None
    m = re.search(r"Number of cells:?\s+(\d+)", txt) or re.search(r"^\s*(\d+)\s+\S+\s+cells\s*$", txt, re.M)
    a["cells"] = int(m.group(1)) if m else None
    seq = 0
    for ln in txt.splitlines():
        mm = re.match(r"\s*(\d+)\s+\S+\s+sky130_fd_sc_hd__(\w+)", ln)
        if mm and re.match(r"(df|edf|sdf|dl)", mm.group(2)):
            seq += int(mm.group(1))
    a["flops"] = seq
    return a


# ----------------------------------------------------------------- repair
def repair(net, lib, pdk, period, out):
    ref = Path(pdk) / "sky130A/libs.ref/sky130_fd_sc_hd"
    rep = out / "netlist_repaired.v"
    env = dict(os.environ, RP_TLEF=str(ref / "techlef/sky130_fd_sc_hd__nom.tlef"),
               RP_LEF=str(ref / "lef/sky130_fd_sc_hd.lef"), RP_LIB=str(lib), RP_NETLIST=str(net),
               RP_OUT=str(rep), RP_SDC=" ".join(SETS["c1"]), RP_PERIOD=str(period),
               RP_DONT_USE=" ".join(DONT_USE))
    rc, log = run([tool("openroad"), "-no_init", "-exit", "flow/repair.tcl"], env=env)
    (out / "repair.log").write_text(log)
    if rc or "### done" not in log:
        sys.exit(f"repair failed:\n{log[-4000:]}")
    info = {}
    secs = split_sections(log)
    for k in ("before", "after"):
        t = secs.get(k, "")
        m = re.search(r"worst slack max\s+" + NUM, t)
        info[f"repair_{k}_wns_tt"] = float(m.group(1)) if m else None
        for drv in ("slew", "capacitance", "fanout"):
            m = re.search(rf"max {drv} violation count\s+(\d+)", t, re.I)
            info[f"repair_{k}_{drv}_viol"] = int(m.group(1)) if m else None
    m = re.search(r"Design area\s+([\d.]+)\s*u\^2\s+([\d.]+)%", log)
    info["area_repaired_um2"] = float(m.group(1)) if m else None
    m = re.findall(r"Inserted (\d+) (?:input |output )?buffers", log)
    info["repair_buffers"] = sum(int(x) for x in m) if m else None
    m = re.search(r"Resized (\d+) instances", log)
    info["repair_resized"] = int(m.group(1)) if m else None
    return rep, info


# ----------------------------------------------------------------- STA
def sta(net, lib, sdcs, period, out):
    out.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, STA_LIB=str(lib), STA_NETLIST=str(net), STA_TOP=TOP,
               STA_SDC=" ".join(sdcs), STA_PERIOD=str(period))
    rc, log = run([tool("sta", "openroad"), "-no_init", "-exit", "flow/sta.tcl"], env=env)
    (out / "sta.log").write_text(log)
    secs = split_sections(log)
    for k, v in secs.items():
        (out / f"{k}.rpt").write_text(v)
    if rc or "end" not in secs:
        sys.exit(f"sta failed ({out}):\n{log[-4000:]}")
    return parse_sta(secs)


def split_sections(log):
    secs, cur = {}, None
    for ln in log.splitlines():
        m = re.match(r"### (\w+)\s*$", ln)
        if m:
            cur = m.group(1)
            secs[cur] = ""
        elif cur:
            secs[cur] += ln + "\n"
    return secs


NUM = r"(-?\d+(?:\.\d+)?(?:[eE][-+]?\d+)?)"


def parse_ends(txt):
    slacks = []
    for ln in txt.splitlines():
        t = ln.split()
        if len(t) >= 4 and not ln.startswith(("Endpoint", "---", "Startpoint")):
            vals = [x for x in t[1:] if re.fullmatch(NUM, x)]
            if len(vals) >= 3:
                slacks.append(float(vals[-1]))
    neg = [s for s in slacks if s < 0]
    return len(neg), round(sum(neg), 3)


def parse_sta(secs):
    r = {}
    cs = secs.get("check_setup", "")
    r["check_setup"] = {m.group(2): int(m.group(1))
                        for m in re.finditer(r"There (?:is|are) (\d+) ([a-z][a-z ]+?)\.", cs)}
    r["unconstrained_endpoints"] = r["check_setup"].get("unconstrained endpoints",
                                   r["check_setup"].get("unconstrained endpoint", 0))
    s = secs.get("summary", "")
    m = re.search(r"^tns\b.*?" + NUM + r"\s*$", s, re.M)
    r["setup_tns"] = float(m.group(1)) if m else None
    m = re.search(r"worst slack max\s+" + NUM, s)
    r["setup_wns"] = float(m.group(1)) if m else None
    m = re.search(r"worst slack min\s+" + NUM, s)
    r["hold_wns"] = float(m.group(1)) if m else None
    for k in ("max_slew", "max_capacitance", "max_fanout"):
        m = re.search(rf"drv {k} (\d+)", s)
        r[f"drv_{k}"] = int(m.group(1)) if m else None
    r["setup_viol_endpoints"], tns = parse_ends(secs.get("setup_ends", ""))
    if r["setup_tns"] is None:
        r["setup_tns"] = tns
    r["hold_viol_endpoints"], r["hold_tns"] = parse_ends(secs.get("hold_ends", ""))
    sp = secs.get("setup_paths", "")
    m = re.search(r"Startpoint: (\S+)", sp)
    r["crit_start"] = m.group(1) if m else None
    m = re.search(r"Endpoint: (\S+)", sp)
    r["crit_end"] = m.group(1) if m else None
    m = re.search(r"Path Group: (\S+)", sp)
    r["crit_group"] = m.group(1) if m else None
    m = re.search(NUM + r"\s+data arrival time", sp)
    r["crit_arrival"] = float(m.group(1)) if m else None
    sk = secs.get("skew", "")
    vals = [float(x) for x in re.findall(r"^\s*" + NUM + r"\s+setup skew", sk, re.M)]
    if not vals:
        vals = [float(m.group(1)) for m in re.finditer(r"skew\s*" + NUM, sk)]
    r["clock_skew"] = max(vals) if vals else 0.0
    pw = secs.get("power", "")
    m = re.search(r"^Total\s+" + r"\s+".join([NUM] * 4), pw, re.M)
    r["power_mw"] = round(float(m.group(4)) * 1e3, 4) if m else None
    return r


# ----------------------------------------------------------------- main
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--pdk-root", default=os.environ.get("PDK_ROOT", str(Path.home() / ".ciel")))
    ap.add_argument("--period", type=float, nargs="+", required=True, help="core clock target(s), ns")
    ap.add_argument("--variants", default=",".join(VARIANTS))
    ap.add_argument("--sets", default=",".join(SETS))
    ap.add_argument("--corners", default=",".join(CORNERS))
    ap.add_argument("--out", default="build/qor")
    a = ap.parse_args()

    libdir = Path(a.pdk_root) / "sky130A/libs.ref/sky130_fd_sc_hd/lib"
    out = ROOT / a.out
    out.mkdir(parents=True, exist_ok=True)
    rc, ver = run([tool("yosys"), "-V"])
    tools = {"yosys": ver.strip()}
    rc, ver = run([tool("sta", "openroad"), "-version"])
    tools["sta"] = ver.strip().splitlines()[-1] if ver.strip() else "?"
    print(f"tools: {tools}")

    for period in a.period:
        records = []
        for v in a.variants.split(","):
            sd = out / f"{v}_p{period:g}"
            net, area = synth(v, period, libdir / CORNERS["tt"], sd)
            net, rep = repair(net, libdir / CORNERS["ss"], a.pdk_root, period, sd)
            area.update(rep)
            print(f"synth+repair {v} @ {period:g} ns: {area}")
            for s in a.sets.split(","):
                for c in a.corners.split(","):
                    rd = sd / f"{s}_{c}"
                    r = sta(net, libdir / CORNERS[c], SETS[s], period, rd)
                    rec = {"variant": v, "defines": VARIANTS[v], "set": s, "corner": c,
                           "lib": CORNERS[c], "period_ns": period, **area, **r,
                           "rpt_dir": str(rd.relative_to(ROOT)).replace("\\", "/")}
                    records.append(rec)
                    print(f"  {v:6s} {s} {c}: setup WNS {r['setup_wns']} TNS {r['setup_tns']} "
                          f"viol {r['setup_viol_endpoints']} | hold WNS {r['hold_wns']} "
                          f"viol {r['hold_viol_endpoints']} | unconstr {r['unconstrained_endpoints']} "
                          f"| drv {r['drv_max_slew']}/{r['drv_max_capacitance']}/{r['drv_max_fanout']} "
                          f"| {r['crit_start']} -> {r['crit_end']}")
        res = out / f"results_p{period:g}.json"
        json.dump({"tools": tools, "records": records}, open(res, "w"), indent=2)
        print(f"wrote {res.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
