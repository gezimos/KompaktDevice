#!/usr/bin/env python3
"""Stages modules with their dependencies for load.sh.

  boot-modules.py <kernel out dir> <staging dir> <release> <module>...

Writes <staging>/lib/modules/<release>/: the named modules and their `depends=` (debug info stripped),
modules.load (dependencies first) and the depmod files. Named modules this build does not build as modules are skipped.
"""
import os, shutil, subprocess, sys

out, stage, release, *names = sys.argv[1:]


def names_in(listing):
    return {os.path.basename(l.strip())[:-3].replace('-', '_'): l.strip() for l in open(os.path.join(out, listing))}


builtin = names_in('modules.builtin')
mods = {}
for n, rel in names_in('modules.order').items():    # this build's modules, not .ko files left from older ones
    p = os.path.join(out, rel)
    info = subprocess.run(['modinfo', '-0', p], capture_output=True, text=True).stdout.split('\0')
    dep = [x for i in info if i.startswith('depends=') for x in i[8:].split(',') if x]
    mods[n] = (p, [x.replace('-', '_') for x in dep])

order = []


def add(n):
    if n in builtin or n not in mods:    # built in, or built in as separate objects
        return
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
