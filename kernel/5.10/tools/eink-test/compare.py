#!/usr/bin/env python3
"""Compare two display test runs: compare.py <run a> <run b>. Exit 1 if they differ.

Android decides when frames come, so the exact bytes of each step are not repeatable.
What is, and is checked:
  tables   every waveform table the driver uploaded, by waveform, temperature band,
           frame count and dial settings, from its log: the same key, the same table
  steps    each step's kinds of transfer and refresh modes, leaving out temperature reads
           and table uploads, which follow the clock and the temperature (the tables are
           judged above); "shifted" when a step's work landed in its neighbour in one run
  state    the e-ink settings read back after each step
For information, not judged: steps whose transfers were byte-identical, steps whose screen
(what Android handed the driver) differed, and how many distinct images both runs sent.
"""
import re
import sys
from collections import defaultdict

SKIP = {'restore'}                      # housekeeping: the panel may or may not have powered off by then
NOISE = {'20', '21', '22', '40'}        # table uploads and temperature reads


def tables(run):
    """A dial change re-uploads the current waveform before it logs the new dials, so an
    upload directly followed by a dial line belongs to those dials."""
    t, dial, last = defaultdict(set), '?', None
    for line in open(run + '/dmesg.log', errors='replace'):
        m = re.search(r'kompakt-wf: (gu16=\d+ du4=\d+ a2frames=\d+ gl16trim=\d+)', line)
        if m:
            dial = m.group(1)
            if last:
                t[last[0] + (dial,)].add(last[1])
            last = None
            continue
        m = re.search(r'kompakt-eink: upload (\S+) band (\d+) N=(\d+) crc=([0-9a-f]+)', line)
        if m:
            if last:
                t[last[0] + (last[2],)].add(last[1])
            last = ((m.group(1), int(m.group(2)), int(m.group(3))), m.group(4), dial)
    if last:
        t[last[0] + (last[2],)].add(last[1])
    return t


def spi(run):
    """Steps in order; per step the transfers, and the signature: command bytes and refresh modes."""
    order, raw, sig, cur = [], {}, {}, None
    for line in open(run + '/spi.log'):
        f = line.split()
        if line.startswith('#') or len(f) < 3:
            continue
        if f[1] == 'm':
            cur = f[2]
            order.append(cur)
            raw[cur], sig[cur] = [], (set(), set())
            continue
        if cur is None:
            continue
        raw[cur].append(tuple(f[1:]))
        if f[1] == 'w' and len(f) > 4 and f[4][:2] not in NOISE:
            sig[cur][0].add(f[4][:2])
            if f[4][:2] == '12':
                sig[cur][1].add(f[4][2:4])
    return order, raw, sig


def states(run):
    screen, rest, cur = {}, defaultdict(list), None
    for line in open(run + '/state.log'):
        if not line.startswith('  '):
            cur = line.strip()
        elif cur and line.strip().startswith('screen='):
            screen[cur] = line.strip()[7:]
        elif cur:
            rest[cur].append(line.strip())
    return screen, rest


def union(*sigs):
    return (set().union(*(s[0] for s in sigs)), set().union(*(s[1] for s in sigs)))


def main(a, b):
    bad = 0

    ta, tb = tables(a), tables(b)
    both = [k for k in ta if k in tb]
    for k in both:
        if ta[k] != tb[k]:
            print('table %s band %d N=%d (%s): %s / %s' % (*k, sorted(ta[k]), sorted(tb[k])))
            bad += 1
    print('tables: %d in both runs, %d differ (%d only in %s, %d only in %s)'
          % (len(both), sum(ta[k] != tb[k] for k in both), len(set(ta) - set(tb)), a,
             len(set(tb) - set(ta)), b))

    oa, ra, sa = spi(a)
    ob, rb, sb = spi(b)
    if oa != ob:
        print('steps: the runs have different steps')
        return 1
    exact = shifted = 0
    for i, step in enumerate(oa):
        if step in SKIP:
            continue
        exact += ra[step] == rb[step]
        if sa[step] == sb[step]:
            continue
        near = [s for s in oa[max(i - 1, 0):i + 2] if s not in SKIP]
        if union(*(sa[s] for s in near)) == union(*(sb[s] for s in near)):
            shifted += 1
            continue
        print('step %s: commands %s modes %s / commands %s modes %s'
              % (step, sorted(sa[step][0]), sorted(sa[step][1]), sorted(sb[step][0]), sorted(sb[step][1])))
        bad += 1
    print('steps: %d, %d shifted into a neighbour, %d byte-identical'
          % (len(oa) - len(SKIP & set(oa)), shifted, exact))

    (ca, xa), (cb, xb) = states(a), states(b)
    for step in oa:
        if step not in SKIP and xa.get(step) != xb.get(step):
            print('state after %s: %s / %s' % (step, ' | '.join(xa.get(step, [])), ' | '.join(xb.get(step, []))))
            bad += 1
    print('screens: %d of %d steps had the same screen in both runs'
          % (sum(ca.get(s) == cb.get(s) for s in oa), len(oa)))

    ia = {(r[1], r[2]) for s in oa for r in ra[s] if len(r) > 3 and r[0] == 'w' and r[3][:2] == '10'}
    ib = {(r[1], r[2]) for s in ob for r in rb[s] if len(r) > 3 and r[0] == 'w' and r[3][:2] == '10'}
    print('images: %d distinct in %s, %d in %s, %d in both' % (len(ia), a, len(ib), b, len(ia & ib)))

    print('%d difference(s)' % bad if bad else 'no differences')
    return 1 if bad else 0


if __name__ == '__main__':
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1], sys.argv[2]))
