#!/usr/bin/env python3
"""fonts.py REGULAR.ttf BOLD.ttf OUT_DIR [MONO.ttf]
Turns fonts into smooth bitmaps for panel.lua and desktop.lua: OUT/<r|b|m><size>.fnt; m is for the desktop's terminal and editor.
File: line height, ascent, count (2 bytes); per glyph: code point (2), width, height, x+64, y, advance; then width*height alpha bytes."""
import sys, os, struct
from PIL import Image, ImageDraw, ImageFont
SIZES = [12, 13, 14, 16, 18, 20, 22, 24, 28, 32, 36, 44, 56]
CHARS = ''.join(map(chr, range(33, 127))) + 'ąćęłńóśźżĄĆĘŁŃÓŚŹŻ×·…–→←↑↓✓°§•éüöäß−'
os.makedirs(sys.argv[3], exist_ok=True)
for face, path in zip('rbm', sys.argv[1:3] + sys.argv[4:5]):
    for size in SIZES if face != 'm' else [14, 16, 18, 20, 24]:
        f = ImageFont.truetype(path, size)
        asc, desc = f.getmetrics()
        glyphs = []
        for ch in ' ' + CHARS:
            adv = round(f.getlength(ch))
            x0, y0, x1, y1 = f.getbbox(ch)
            w, h = (max(0, x1 - x0), max(0, y1 - y0)) if ch != ' ' else (0, 0)
            im = Image.new('L', (max(1, w), max(1, h)))
            ImageDraw.Draw(im).text((-x0, -y0), ch, font=f, fill=255)
            glyphs.append(struct.pack('>HBBBBB', ord(ch), w, h, x0 + 64, max(0, y0), adv) + (im.tobytes() if w * h else b''))
        open(f'{sys.argv[3]}/{face}{size}.fnt', 'wb').write(struct.pack('>BBH', asc + desc, asc, len(glyphs)) + b''.join(glyphs))
