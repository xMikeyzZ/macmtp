#!/usr/bin/env python3
"""Draws the app icon: the logo's M on its grid of character cells, running down like paint.

Writes the layers of App/Resources/AppIcon.icon. Only needed after changing the drawing below.
"""
from pathlib import Path

CELL_W, CELL_H = 84, 84
# One row per blue. X = paint; the legs run down to different lengths, as in the logo.
ART = [
    ("XX...XX", "#00D7FF"),
    ("XXX.XXX", "#00D7FF"),
    ("XXXXXXX", "#00AFFF"),
    ("XX.X.XX", "#00AFFF"),
    ("XX...XX", "#0087FF"),
    ("XX...XX", "#0087FF"),
    ("X.....X", "#1573E6"),
    ("......X", "#1573E6"),
]
out = Path(__file__).resolve().parent.parent / "App/Resources/AppIcon.icon/Assets"
left = (1024 - CELL_W * 7) / 2
top = (1024 - CELL_H * len(ART)) / 2
parts = []
for y, (line, color) in enumerate(ART):
    x = 0
    while x < len(line):
        if line[x] != "X":
            x += 1
            continue
        end = x
        while end < len(line) and line[end] == "X":
            end += 1
        # Half a unit of overlap below hides the seam between two bands.
        below = 0.5 if y + 1 < len(ART) and all(c == "X" for c in ART[y + 1][0][x:end]) else 0
        parts.append(f'<rect x="{left + x * CELL_W:g}" y="{top + y * CELL_H:g}" width="{(end - x) * CELL_W}" '
                     f'height="{CELL_H + below:g}" fill="{color}"/>')
        x = end
(out / "drip.svg").write_text('<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">\n'
                              + "\n".join(parts) + "\n</svg>\n")
