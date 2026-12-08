#!/usr/bin/env python3
"""elf2hex.py - turn a 32-bit RISC-V ELF into a $readmemh image for ram_dp.

Copies every PT_LOAD segment (file bytes; .bss is NOLOAD and left to the
firmware to clear) into a word array based at RAM_BASE, and reports the
section sizes the README quotes. No binutils needed, so the same script runs
with the GCC build in CI and the clang (zig cc) build on Windows.

    python scripts/elf2hex.py fw.elf fw.hex [--words 2048] [--json sizes.json]
"""
import argparse
import json
import struct
import sys

RAM_BASE = 0x8000_0000


def read_elf(path):
    data = open(path, "rb").read()
    if data[:4] != b"\x7fELF" or data[4] != 1 or data[5] != 1:
        sys.exit(f"{path}: not a 32-bit little-endian ELF")
    (e_type, e_machine, _, e_entry, e_phoff, e_shoff, _, _, e_phentsize,
     e_phnum, e_shentsize, e_shnum, e_shstrndx) = struct.unpack_from(
        "<HHIIIIIHHHHHH", data, 16)
    if e_machine != 243:
        sys.exit(f"{path}: not RISC-V (e_machine={e_machine})")
    segs = []
    for i in range(e_phnum):
        p_type, p_offset, p_vaddr, p_paddr, p_filesz, p_memsz, p_flags, _ = \
            struct.unpack_from("<IIIIIIII", data, e_phoff + i * e_phentsize)
        if p_type == 1 and p_filesz:
            segs.append((p_paddr, data[p_offset:p_offset + p_filesz]))
    sections = {}
    if e_shnum:
        shdrs = [struct.unpack_from("<IIIIIIIIII", data, e_shoff + i * e_shentsize)
                 for i in range(e_shnum)]
        stroff = shdrs[e_shstrndx][4]
        for sh in shdrs:
            name_off, sh_type, flags, addr, off, size = sh[:6]
            end = data.index(b"\0", stroff + name_off)
            name = data[stroff + name_off:end].decode()
            if flags & 0x2 and size:          # SHF_ALLOC
                sections[name] = size
    return e_entry, segs, sections


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("elf")
    ap.add_argument("hex")
    ap.add_argument("--words", type=int, default=2048)
    ap.add_argument("--json")
    a = ap.parse_args()

    entry, segs, sections = read_elf(a.elf)
    if entry != RAM_BASE:
        sys.exit(f"entry 0x{entry:08x} != reset PC 0x{RAM_BASE:08x}")
    mem = bytearray(a.words * 4)
    top = 0
    for addr, blob in segs:
        off = addr - RAM_BASE
        if off < 0 or off + len(blob) > len(mem):
            sys.exit(f"segment 0x{addr:08x}+{len(blob)} outside RAM")
        mem[off:off + len(blob)] = blob
        top = max(top, off + len(blob))
    nwords = (top + 3) // 4
    with open(a.hex, "w") as f:
        for i in range(nwords):
            f.write("%08x\n" % struct.unpack_from("<I", mem, 4 * i)[0])

    text = sum(v for k, v in sections.items() if k.startswith(".text"))
    rodata = sum(v for k, v in sections.items() if k.startswith(".rodata"))
    datas = sum(v for k, v in sections.items() if k.startswith(".data") or k.startswith(".sdata"))
    bss = sum(v for k, v in sections.items() if "bss" in k)
    sizes = {"text": text, "rodata": rodata, "data": datas, "bss": bss,
             "image_bytes": top, "ram_bytes": a.words * 4}
    if a.json:
        json.dump(sizes, open(a.json, "w"), indent=2)
    print("elf2hex: %d words  text=%d rodata=%d data=%d bss=%d" %
          (nwords, text, rodata, datas, bss))


if __name__ == "__main__":
    main()
