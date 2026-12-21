#!/usr/bin/env python3
"""The modules first-stage init loads before it can mount anything. MediaTek's 5.10 config builds the
eMMC stack, clocks, pinctrl and PMIC as modules; this phone has no vendor_boot to carry them, so they
go into the boot ramdisk under /lib/modules/<release>/, which Android's init loads in a normal boot.

  boot-modules.py <kernel out dir> <staging dir> <release> <module>...

Writes <staging>/lib/modules/<release>/: the named modules and their `depends=` (debug info stripped),
modules.load (dependencies first) and the depmod files.
"""
import os, shutil, subprocess, sys

out, stage, release, *names = sys.argv[1:]

mods = {}
for d, _, fs in os.walk(out):
    if any(x in d for x in ('modules-top', 'vendor-modules', 'module-offsets')):
        continue
    for f in fs:
        if f.endswith('.ko'):
            p = os.path.join(d, f)
            info = subprocess.run(['modinfo', '-0', p], capture_output=True, text=True).stdout.split('\0')
            dep = [x for i in info if i.startswith('depends=') for x in i[8:].split(',') if x]
            mods[f[:-3].replace('-', '_')] = (p, [x.replace('-', '_') for x in dep])

order = []


def add(n):
    if n not in order:
        for d in mods[n][1]:
            add(d)
        order.append(n)


for n in names:
    add(n.replace('-', '_'))

dest = os.path.join(stage, 'lib/modules', release)
shutil.rmtree(stage, ignore_errors=True)
os.makedirs(dest)
for n in order:
    subprocess.run(['llvm-strip', '--strip-debug', '-o', os.path.join(dest, os.path.basename(mods[n][0])), mods[n][0]], check=True)
open(os.path.join(dest, 'modules.load'), 'w').write(''.join(os.path.basename(mods[n][0]) + '\n' for n in order))
subprocess.run(['depmod', '-b', stage, release], check=True, stderr=subprocess.DEVNULL)
print('%d modules (%d named): %s' % (len(order), len(names), ' '.join(order)))
