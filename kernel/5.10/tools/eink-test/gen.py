#!/usr/bin/env python3
# The display test's content: three one-screen pages and a sleep picture, into the directory given.
import sys

HEAD = ('<!DOCTYPE html><html><head><meta name="viewport" content="width=device-width,initial-scale=1,'
        'user-scalable=no"><style>html,body{margin:0;height:100%;overflow:hidden;background:#fff;'
        'font-family:sans-serif}div{box-sizing:border-box}</style></head><body>')
TAIL = '</body></html>'

TEXT = ('<div style="padding:12px">'
        '<h1 style="margin:0 0 8px">Display test</h1>'
        '<p style="font-size:18px;margin:0 0 8px">The quick brown fox jumps over the lazy dog. 0123456789</p>'
        '<p style="font-size:14px;margin:0 0 8px">Pack my box with five dozen liquor jugs. Sphinx of black '
        'quartz, judge my vow. How vexingly quick daft zebras jump.</p>'
        '<p style="font-size:10px;margin:0 0 8px">Small print: the five boxing wizards jump quickly; '
        'jackdaws love my big sphinx of quartz.</p>'
        '<p style="font-size:16px;color:#777;margin:0 0 8px">Grey text on white, as a secondary line.</p>'
        '<div style="background:#000;color:#fff;padding:10px;font-size:16px;margin:0 0 8px">White on black</div>'
        '<div style="background:#bbb;color:#333;padding:10px;font-size:16px">Dark grey on light grey</div>'
        '</div>')

STEPS = ''.join('<div style="flex:1;background:#%02x%02x%02x"></div>' % ((v * 17,) * 3) for v in range(16))
GREY = ('<div style="display:flex;height:22%">' + STEPS + '</div>'
        '<div style="height:22%;background:linear-gradient(to right,#000,#fff)"></div>'
        '<div style="height:22%;background:linear-gradient(to bottom,#fff,#000)"></div>'
        '<div style="height:34%;background:radial-gradient(circle,#fff 0,#888 45%,#000 100%)"></div>')


def stripes(px, angle):
    return ('background:repeating-linear-gradient(%ddeg,#000 0,#000 %dpx,#fff %dpx,#fff %dpx)'
            % (angle, px, px, 2 * px))


FINE = ''.join('<div style="height:12%%;%s"></div>' % stripes(px, a)
               for px in (1, 2, 4) for a in (0, 90)) + \
    '<div style="height:28%;padding:6px;font-size:8px;line-height:9px">' + \
    'Tiny text, line after line, to show how fine strokes survive each waveform. ' * 12 + '</div>'

W, H = 480, 800


def sleep_raw():
    out = bytearray(W * H * 4)
    for y in range(H):
        for x in range(W):
            v = (x * 255 // (W - 1)) if y < H // 2 else (0 if (x // 8 + y // 8) % 2 else 255)
            i = (y * W + x) * 4
            out[i:i + 4] = bytes((v, v, v, 0xff))
    return bytes(out)


d = sys.argv[1]
for name, body in (('text', TEXT), ('grey', GREY), ('fine', FINE)):
    open('%s/%s.html' % (d, name), 'w').write(HEAD + body + TAIL)
open(d + '/sleep.raw', 'wb').write(sleep_raw())
