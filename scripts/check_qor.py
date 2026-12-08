#!/usr/bin/env python3
"""check_qor.py - CI timing gate.

Reads qor/gate.json and the fresh build/qor/results_p*.json. Fails (exit 1) if
the signed-off configuration (variant + constraint set + period) has
  * negative setup or hold slack at any gated corner,
  * more unconstrained endpoints than allowed (the forwarded mem_clk port),
  * max slew / capacitance / fanout violations,
  * more violating setup endpoints than the committed snapshot
    (qor/results.json) anywhere in the matrix - a new violation.
"""
import glob
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def main():
    gate = json.load(open(ROOT / "qor/gate.json"))
    recs = []
    for f in glob.glob(str(ROOT / "build/qor/results_p*.json")):
        recs += json.load(open(f))["records"]
    if not recs:
        sys.exit("no build/qor results")
    key = lambda r: (r["variant"], r["set"], r["corner"], r["period_ns"])  # noqa: E731
    errs = []
    for c in gate["corners"]:
        m = [r for r in recs if key(r) == (gate["variant"], gate["set"], c, gate["period_ns"])]
        if not m:
            errs.append(f"missing run {gate['variant']}/{gate['set']}/{c}/{gate['period_ns']}")
            continue
        r = m[0]
        tag = f"{r['variant']} {r['set']} {c} @ {r['period_ns']:g} ns"
        if r["setup_wns"] is None or r["setup_wns"] < gate["min_setup_wns"]:
            errs.append(f"{tag}: setup WNS {r['setup_wns']}")
        if r["hold_wns"] is None or r["hold_wns"] < gate["min_hold_wns"]:
            errs.append(f"{tag}: hold WNS {r['hold_wns']}")
        if r["unconstrained_endpoints"] > gate["max_unconstrained"]:
            errs.append(f"{tag}: {r['unconstrained_endpoints']} unconstrained endpoints")
        for k in ("drv_max_slew", "drv_max_capacitance", "drv_max_fanout"):
            if (r.get(k) or 0) > 0:
                errs.append(f"{tag}: {k} = {r[k]}")
        print(f"{tag}: setup WNS {r['setup_wns']} hold WNS {r['hold_wns']} "
              f"unconstrained {r['unconstrained_endpoints']}")
    snap = ROOT / "qor/results.json"
    if snap.exists() and gate.get("no_new_violations", True):
        old = {key(r): r for r in json.load(open(snap))["records"]}
        for r in recs:
            o = old.get(key(r))
            if o and r["setup_viol_endpoints"] > o["setup_viol_endpoints"]:
                errs.append(f"{'/'.join(map(str, key(r)))}: violating endpoints "
                            f"{o['setup_viol_endpoints']} -> {r['setup_viol_endpoints']}")
    if errs:
        print("TIMING GATE FAILED:\n  " + "\n  ".join(errs))
        sys.exit(1)
    print("timing gate: PASS")


if __name__ == "__main__":
    main()
