"""Renders scripts/logo/wordmark.json to PNGs (preview and legacy launcher icons)."""
import json, sys
from PIL import Image, ImageChops, ImageDraw

W = json.load(open('scripts/logo/wordmark.json'))

def contours(scale, ox, oy):
    glyphs = [[]]
    cs, cur, pen = glyphs[0], None, (0, 0)
    def pt(x, y): return (ox + x * scale, oy + y * scale)
    for c in W['cmds']:
        op = c[0]
        if op == 'G':
            cs = []; glyphs.append(cs)
        elif op == 'M':
            cur = [pt(*c[1:3])]; cs.append(cur); pen = (c[1], c[2])
        elif op == 'L':
            cur.append(pt(*c[1:3])); pen = (c[1], c[2])
        elif op == 'Q':
            (x0, y0), (x1, y1), (x2, y2) = pen, c[1:3], c[3:5]
            for i in range(1, 9):
                t = i / 8
                cur.append(pt((1-t)**2*x0 + 2*(1-t)*t*x1 + t*t*x2, (1-t)**2*y0 + 2*(1-t)*t*y1 + t*t*y2))
            pen = (x2, y2)
        elif op == 'C':
            (x0, y0), (x1, y1), (x2, y2), (x3, y3) = pen, c[1:3], c[3:5], c[5:7]
            for i in range(1, 13):
                t = i / 12; u = 1 - t
                cur.append(pt(u**3*x0 + 3*u*u*t*x1 + 3*u*t*t*x2 + t**3*x3, u**3*y0 + 3*u*u*t*y1 + 3*u*t*t*y2 + t**3*y3))
            pen = (x3, y3)
    return glyphs

def render(size, height_frac, fg, bg, ss=4):
    S = size * ss
    h = S * height_frac
    w = h * W['aspect']
    mask = Image.new('1', (S, S), 0)
    for g in contours(h, (S - w) / 2, (S - h) / 2):
        gm = Image.new('1', (S, S), 0)
        for c in g:
            m = Image.new('1', (S, S), 0)
            ImageDraw.Draw(m).polygon(c, fill=1)
            gm = ImageChops.logical_xor(gm, m)
        mask = ImageChops.logical_or(mask, gm)
    mask = mask.convert('L')
    mask = mask.resize((size, size), Image.LANCZOS)
    img = Image.new('RGBA', (size, size), bg)
    img.paste(Image.new('RGBA', (size, size), fg), (0, 0), mask)
    return img

if __name__ == '__main__':
    render(int(sys.argv[2]) if len(sys.argv) > 2 else 512, 0.45, (235, 235, 235, 255), (20, 20, 20, 255)).save(sys.argv[1])
