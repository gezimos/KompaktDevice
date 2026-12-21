#!/usr/bin/env python3
"""Make Mudita's prebuilt meink.ko (built for 4.19) loadable by a 5.10 kernel.

meink.ko only imports 45 exported symbols and has no kernel struct layout of
its own beyond `struct module`, so three things are rewritten:

  vermagic            the 5.10 build's, copied from one of its own modules
  __versions          every CRC, from the 5.10 build's Module.symvers
  this_module         resized to the 5.10 `struct module`, with the init and
                      exit pointers (relocations) moved to the new offsets

The kernel must be built without CONFIG_CFI_CLANG, CONFIG_SHADOW_CALL_STACK
and CONFIG_LTO_CLANG: the blob was compiled with none of them.

usage: port-meink.py meink.ko out.ko --symvers Module.symvers \
           --vermagic-from meink_hal.ko --pahole module.offsets
"""
import argparse
import re
import struct
import sys

SHDR = struct.Struct("<IIQQQQIIQQ")  # name type flags addr off size link info align entsize
EHDR_SHOFF, EHDR_SHENTSIZE, EHDR_SHNUM, EHDR_SHSTRNDX = 0x28, 0x3A, 0x3C, 0x3E
R_AARCH64_ABS64 = 257


class Elf:
    def __init__(self, data):
        self.d = bytearray(data)
        if self.d[:4] != b"\x7fELF" or self.d[4] != 2 or self.d[5] != 1:
            sys.exit("not a little-endian ELF64")
        self.shoff = struct.unpack_from("<Q", self.d, EHDR_SHOFF)[0]
        self.shnum = struct.unpack_from("<H", self.d, EHDR_SHNUM)[0]
        strndx = struct.unpack_from("<H", self.d, EHDR_SHSTRNDX)[0]
        self.sh = [list(SHDR.unpack_from(self.d, self.shoff + i * SHDR.size))
                   for i in range(self.shnum)]
        stroff = self.sh[strndx][4]
        self.names = {}
        for i, s in enumerate(self.sh):
            end = self.d.index(b"\0", stroff + s[0])
            self.names[self.d[stroff + s[0]:end].decode()] = i

    def sec(self, name):
        if name not in self.names:
            sys.exit(f"no section {name}")
        return self.names[name]

    def read(self, name):
        s = self.sh[self.sec(name)]
        return bytes(self.d[s[4]:s[4] + s[5]])

    def replace(self, name, data, align=8):
        """Put new contents at the end of the file and repoint the header."""
        i = self.sec(name)
        pad = -len(self.d) % max(align, self.sh[i][8])
        self.d += b"\0" * pad
        self.sh[i][4] = len(self.d)
        self.sh[i][5] = len(data)
        self.d += data

    def write_headers(self):
        for i, s in enumerate(self.sh):
            SHDR.pack_into(self.d, self.shoff + i * SHDR.size, *s)

    def bytes(self):
        self.write_headers()
        return bytes(self.d)


def symvers(path):
    crcs = {}
    for line in open(path):
        f = line.rstrip("\n").split("\t")
        if len(f) >= 2:
            crcs[f[1]] = int(f[0], 16)
    return crcs


def vermagic_of(path):
    m = re.search(rb"vermagic=([^\0]+)\0", Elf(open(path, "rb").read()).read(".modinfo"))
    if not m:
        sys.exit(f"{path}: no vermagic")
    return m.group(1)


def pahole_offsets(path):
    """offsets and size of struct module: `key=value` lines (module-offsets/) or `pahole -C module`."""
    txt = open(path).read()
    kv = dict(re.findall(r"^(init|exit|name|size)=(\d+)$", txt, re.M))
    if len(kv) == 4:
        return {k: int(v) for k, v in kv.items()}
    off = {}
    for key, pat in (("init", r"\(\*init\)\(void\);\s*/\*\s*(\d+)"),
                     ("exit", r"\(\*exit\)\(void\);\s*/\*\s*(\d+)"),
                     ("name", r"char\s+name\[\d+\];\s*/\*\s*(\d+)"),
                     ("size", r"/\*\s*size:\s*(\d+)")):
        m = re.search(pat, txt)
        if not m:
            sys.exit(f"{path}: no {key} in struct module")
        off[key] = int(m.group(1))
    return off


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("src")
    ap.add_argument("dst")
    ap.add_argument("--symvers", required=True)
    ap.add_argument("--vermagic-from", required=True, help="a .ko built with the target kernel")
    ap.add_argument("--pahole", required=True, help="module.offsets from module-offsets/, or the output of: pahole -C module vmlinux")
    a = ap.parse_args()

    elf = Elf(open(a.src, "rb").read())
    off = pahole_offsets(a.pahole)

    # vermagic
    info = elf.read(".modinfo")
    new = b"vermagic=" + vermagic_of(a.vermagic_from) + b"\0"
    info, n = re.subn(rb"vermagic=[^\0]*\0", lambda _: new, info)
    if n != 1:
        sys.exit("no vermagic in .modinfo")
    elf.replace(".modinfo", info, 1)

    # __versions: 64-byte entries, an 8-byte CRC and a 56-byte name
    crcs = symvers(a.symvers)
    ver = bytearray(elf.read("__versions"))
    missing = []
    for i in range(0, len(ver), 64):
        name = ver[i + 8:i + 64].split(b"\0")[0].decode()
        if name not in crcs:
            missing.append(name)
            continue
        struct.pack_into("<Q", ver, i, crcs[name])
    if missing:
        sys.exit("not exported by the target kernel: " + " ".join(missing))
    elf.replace("__versions", bytes(ver))

    # this_module: the name at its new offset, init and exit relocations moved
    tm = elf.read(".gnu.linkonce.this_module")
    old_name = tm[24:80]
    new_tm = bytearray(off["size"])
    new_tm[off["name"]:off["name"] + len(old_name)] = old_name
    elf.replace(".gnu.linkonce.this_module", bytes(new_tm), 64)

    symtab = elf.sh[elf.sec(".symtab")]
    strtab = elf.sh[elf.sec(".strtab")]
    ri = elf.sec(".rela.gnu.linkonce.this_module")
    rs = elf.sh[ri]
    moved = 0
    for o in range(rs[4], rs[4] + rs[5], 24):
        r_off, r_info, r_add = struct.unpack_from("<QQq", elf.d, o)
        if r_info & 0xffffffff != R_AARCH64_ABS64:
            sys.exit("unexpected relocation in this_module")
        sym = symtab[4] + (r_info >> 32) * 24
        nm_off = struct.unpack_from("<I", elf.d, sym)[0]
        nm = elf.d[strtab[4] + nm_off:elf.d.index(b"\0", strtab[4] + nm_off)].decode()
        field = {"init_module": "init", "cleanup_module": "exit"}.get(nm)
        if not field:
            sys.exit(f"unexpected symbol {nm} in this_module")
        struct.pack_into("<Q", elf.d, o, off[field])
        moved += 1
    if moved != 2:
        sys.exit("expected the init and exit relocations")

    open(a.dst, "wb").write(elf.bytes())
    print(f"{a.dst}: vermagic {vermagic_of(a.dst).decode()}, "
          f"{len(ver) // 64} CRCs, struct module {off['size']} bytes "
          f"(init {off['init']}, exit {off['exit']}, name {off['name']})")


if __name__ == "__main__":
    main()
