#!/usr/bin/env python3
"""Checks that the bootloader can apply a dtbo.img. LK applies it to its own device tree too, and panics in a loop if that fails.

Usage: check-dtbo.py <dtbo.img> <lk.img> [<base dtb or boot dtb>...]
  FDTOVERLAY=<path> if fdtoverlay is not in PATH (m fdtoverlay, or the kernel's scripts/dtc)
"""
import os
import shutil
import struct
import subprocess
import sys
import tempfile

FDT = b'\xd0\x0d\xfe\xed'


def fail(why):
    sys.exit(f'DTBO_FAILED {why}')


def fdts(data):
    """Every device tree inside an image."""
    out, i = [], data.find(FDT)
    while i >= 0:
        size = struct.unpack_from('>I', data, i + 4)[0] if i + 8 <= len(data) else 0
        if 1000 < size <= len(data) - i:
            out.append(data[i:i + size])
            i += size
        else:
            i += 4
        i = data.find(FDT, i)
    return out


if len(sys.argv) < 3:
    sys.exit(__doc__)
tool = os.environ.get('FDTOVERLAY') or shutil.which('fdtoverlay')
if not tool or not os.access(tool, os.X_OK):
    fail('no fdtoverlay: set FDTOVERLAY')

dtbo = open(sys.argv[1], 'rb').read()
if struct.unpack_from('>I', dtbo, 0)[0] != 0xD7B7AB1E:
    fail(f'{sys.argv[1]} is not a dtbo image')
overlays = fdts(dtbo)
if len(overlays) != 1:
    fail(f'{len(overlays)} overlays in {sys.argv[1]}, expected 1')

with tempfile.TemporaryDirectory() as tmp:
    ov = os.path.join(tmp, 'overlay.dtb')
    with open(ov, 'wb') as f:
        f.write(overlays[0])
    for path in sys.argv[2:]:
        bases = fdts(open(path, 'rb').read())
        if not bases:
            fail(f'no device tree in {path}')
        for n, base in enumerate(bases):
            b = os.path.join(tmp, 'base.dtb')
            with open(b, 'wb') as f:
                f.write(base)
            r = subprocess.run([tool, '-i', b, '-o', os.path.join(tmp, 'out.dtb'), ov],
                               capture_output=True, text=True)
            if r.returncode:
                fail(f'the overlay does not apply to tree {n} of {path}: {(r.stderr or r.stdout).strip()[:200]}')
            print(f'applies to tree {n} of {os.path.basename(path)} ({len(base)} bytes)')
print('DTBO_OK')
