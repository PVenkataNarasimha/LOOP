"""Builds the LOOP wordmark ("l", an infinity in place of "oo", "p") from Great Vibes.

Outputs normalized path commands used by the app, the launcher icon and the splash.
Run: PYTHONPATH=../tools/pylib python scripts/logo/make_logo.py
"""
import json, sys
from fontTools.ttLib import TTFont
from fontTools.pens.recordingPen import RecordingPen
from fontTools.pens.transformPen import TransformPen
from fontTools.pens.boundsPen import BoundsPen

FONT = sys.argv[1] if len(sys.argv) > 1 else 'scripts/logo/GreatVibes-Regular.ttf'
f = TTFont(FONT)
gs = f.getGlyphSet()
cm = f.getBestCmap()
name = lambda c: cm[ord(c)]

def bounds(g, t=(1, 0, 0, 1, 0, 0)):
    b = BoundsPen(gs)
    gs[g].draw(TransformPen(b, t))
    return b.bounds

rec = RecordingPen()
x = 0
# "l"
gs[name('l')].draw(TransformPen(rec, (1, 0, 0, 1, x, 0)))
x += f['hmtx'][name('l')][0]
rec.value.append(('glyph', ()))
# Infinity sized to cover "oo".
o = bounds(name('o'))
ow = f['hmtx'][name('o')][0]
inf = bounds(name('∞'))
tx0, tx1 = x + o[0] + 5, x + ow + o[2] - 5
ty0, ty1 = o[1] - 2, o[3] + 6
sx = (tx1 - tx0) / (inf[2] - inf[0])
sy = (ty1 - ty0) / (inf[3] - inf[1])
skew = 0.22  # lean like the script letters
cy = (ty0 + ty1) / 2
# Shear around the middle of the infinity: x' = x + skew*(y - cy)
a, b, c, d, e, ff = sx, 0, 0, sy, tx0 - inf[0] * sx, ty0 - inf[1] * sy
t = (a, b, skew * d, d, e + skew * (ff - cy), ff)
gs[name('∞')].draw(TransformPen(rec, t))
x += 2 * ow
rec.value.append(('glyph', ()))
# "p"
gs[name('p')].draw(TransformPen(rec, (1, 0, 0, 1, x, 0)))

bp = BoundsPen(None)
for op, args in rec.value:
    if op != 'glyph':
        getattr(bp, op)(*args)
x0, y0, x1, y1 = bp.bounds
w, h = x1 - x0, y1 - y0
# Normalize: origin top-left, y down, unit = height.
def P(pt):
    return [round((pt[0] - x0) / h, 5), round((y1 - pt[1]) / h, 5)]

cmds = []
for op, args in rec.value:
    if op == 'moveTo':
        cmds.append(['M', *P(args[0])])
    elif op == 'lineTo':
        cmds.append(['L', *P(args[0])])
    elif op == 'qCurveTo':
        pts = list(args)
        # Expand TrueType implied on-curve points.
        offs, end = pts[:-1], pts[-1]
        for i, q in enumerate(offs):
            nxt = end if i == len(offs) - 1 else ((q[0] + offs[i + 1][0]) / 2, (q[1] + offs[i + 1][1]) / 2)
            cmds.append(['Q', *P(q), *P(nxt)])
    elif op == 'curveTo':
        cmds.append(['C', *P(args[0]), *P(args[1]), *P(args[2])])
    elif op == 'closePath':
        cmds.append(['Z'])
    elif op == 'glyph':
        cmds.append(['G'])
    elif op == 'endPath':
        pass
out = {'aspect': round(w / h, 5), 'cmds': cmds}
json.dump(out, open('scripts/logo/wordmark.json', 'w'))
print('aspect', out['aspect'], 'commands', len(cmds))
