#!/usr/bin/env python3
"""Draw the cover and the thumbnail that renoise.com shows for Clippy, and the
icons of the dialog.

Run it from the repository root: `python3 art/make_art.py`. It writes
art/cover.svg and art/thumbnail.svg, and renders them to cover.png (600x350)
and thumbnail.png (120x45) in the tool folder. The sizes come from
docs/publishing.md. It renders art/undo.svg to the icon files in Icons/. With
`icons` as its argument it draws only those.

It needs ImageMagick with librsvg (`magick`). The text looks best with the
Inter font installed. Without it, another sans-serif font is used.

The mascot follows the drawing in src/ui/mascot.lua, so the art and the tool
show the same character.
"""
import math
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ART = ROOT / "art"
BUNDLE = next(ROOT.glob("*.xrnx"))

INK = "#1e2028"
CREAM = "#f7f0db"
RED = "#e84e42"
GREY = "#3c404a"
BACK = "#1b1d21"
ORANGE = "#ec963c"
FONT = "Inter, 'Noto Sans', 'DejaVu Sans', sans-serif"


def shade(color, amount):
    """Mix a colour with white (amount > 0) or black (amount < 0)."""
    out = []
    for c in color:
        out.append(int(c + (255 - c) * amount) if amount >= 0 else int(c * (1 + amount)))
    return "#%02x%02x%02x" % tuple(out)


def polar(cx, cy, radius, angle):
    return cx + math.cos(angle) * radius, cy + math.sin(angle) * radius


def arc(cx, cy, radius, start, end):
    x1, y1 = polar(cx, cy, radius, start)
    x2, y2 = polar(cx, cy, radius, end)
    return "M %.2f %.2f A %.2f %.2f 0 0 1 %.2f %.2f" % (x1, y1, radius, radius, x2, y2)


def mascot(x, y, scale, color=(84, 196, 164), level=0.62, look=(0.6, 0.1)):
    """The level meter with a face. `x`, `y` is the top left of its body."""
    w, h = 112, 68
    px, py = w / 2, 62
    span = math.radians(44)
    up = -math.pi / 2
    parts = ['<g transform="translate(%.2f %.2f) scale(%.3f)">' % (x, y, scale)]
    parts.append('<ellipse cx="%.1f" cy="73" rx="52" ry="5.2" fill="#000" opacity="0.3"/>' % px)
    parts.append('<rect x="0" y="0" width="%d" height="%d" rx="8" fill="%s" stroke="%s" stroke-width="2"/>'
                 % (w, h, shade(color, 0), shade(color, -0.5)))
    parts.append('<rect x="8" y="7" width="%d" height="46" rx="5" fill="%s"/>' % (w - 16, CREAM))
    parts.append('<path d="%s" fill="none" stroke="%s" stroke-width="1.6"/>'
                 % (arc(px, py, 44, up - span, up + span * 0.4), GREY))
    parts.append('<path d="%s" fill="none" stroke="%s" stroke-width="4"/>'
                 % (arc(px, py, 44, up + span * 0.4, up + span), RED))
    for i in range(7):
        angle = up - span + 2 * span * i / 6
        x1, y1 = polar(px, py, 44, angle)
        x2, y2 = polar(px, py, 49, angle)
        parts.append('<line x1="%.2f" y1="%.2f" x2="%.2f" y2="%.2f" stroke="%s" stroke-width="1.6"/>'
                     % (x1, y1, x2, y2, RED if i >= 5 else GREY))
    angle = up + (level - 0.5) * 2 * span
    x1, y1 = polar(px, py, 10, angle)
    x2, y2 = polar(px, py, 46, angle)
    parts.append('<line x1="%.2f" y1="%.2f" x2="%.2f" y2="%.2f" stroke="#96241c" stroke-width="2.2" '
                 'stroke-linecap="round"/>' % (x1, y1, x2, y2))
    parts.append('<path d="M %.1f 53 A 8 8 0 0 1 %.1f 53 Z" fill="%s"/>' % (px - 8, px + 8, shade(color, -0.45)))
    for ex in (23, w - 23):
        r = 6.5
        ey = 42
        parts.append('<circle cx="%.1f" cy="%.1f" r="%.2f" fill="%s"/>' % (ex, ey, r + 1.3, INK))
        parts.append('<circle cx="%.1f" cy="%.1f" r="%.2f" fill="#fafafa"/>' % (ex, ey, r))
        pupil = r * 0.5
        cx, cy = ex + look[0] * r * 0.38, ey - look[1] * r * 0.38
        parts.append('<circle cx="%.2f" cy="%.2f" r="%.2f" fill="%s"/>' % (cx, cy, pupil, INK))
        parts.append('<circle cx="%.2f" cy="%.2f" r="%.2f" fill="#fafafa"/>'
                     % (cx - pupil * 0.35, cy - pupil * 0.35, pupil * 0.32))
    mouth = 5
    parts.append('<path d="%s" fill="none" stroke="%s" stroke-width="2.2" stroke-linecap="round"/>'
                 % (arc(px, 61.5 - mouth * 0.7, mouth, math.pi * 0.2, math.pi * 0.8), INK))
    parts.append("</g>")
    return "\n".join(parts)


def text(x, y, content, size, weight=400, color="#ffffff", anchor="start"):
    return ('<text x="%.1f" y="%.1f" font-family="%s" font-size="%.1f" font-weight="%d" fill="%s" '
            'text-anchor="%s">%s</text>' % (x, y, FONT, size, weight, color, anchor, content))


def block(x, y, w, title, detail, picture):
    """One device of the plan, as the dialog draws it: a dashed orange block."""
    h = 44
    parts = [
        '<rect x="%.1f" y="%.1f" width="%d" height="%d" rx="6" fill="#3a2c20" stroke="%s" '
        'stroke-width="1.4" stroke-dasharray="5 3.5"/>' % (x, y, w, h, ORANGE),
        '<path d="%s" transform="translate(%.1f %.1f)" fill="none" stroke="#ffb060" stroke-width="2" '
        'stroke-linecap="round" stroke-linejoin="round"/>' % (picture, x + 10, y + 10),
        text(x + 48, y + 20, title, 14.5, 700, "#ffc480"),
        text(x + 48, y + 36, detail, 11.5, 400, "#d89c62"),
    ]
    return "\n".join(parts)


def cover():
    wire_y = 289
    parts = [
        '<svg xmlns="http://www.w3.org/2000/svg" width="600" height="350" viewBox="0 0 600 350">',
        '<rect width="600" height="350" fill="%s"/>' % BACK,
        '<rect x="0" y="244" width="600" height="106" fill="#15171a"/>',
        mascot(34, 44, 2.35),
        # What the mascot says.
        '<rect x="322" y="34" width="250" height="60" rx="10" fill="#f4f1e8"/>',
        '<path d="M 322 72 L 304 86 L 328 84 Z" fill="#f4f1e8"/>',
        text(338, 59, "It looks like your master", 15.5, 500, INK),
        text(338, 80, "is clipping.", 15.5, 500, INK),
        text(320, 158, "Clippy", 60, 800),
        text(322, 186, "A mix and master assistant", 16.5, 400, "#c8ccd4"),
        text(322, 208, "for Renoise", 16.5, 400, "#c8ccd4"),
        # The plan: a chain of devices on a wire.
        '<line x1="30" y1="%d" x2="566" y2="%d" stroke="#ffffff" stroke-opacity="0.28" stroke-width="2"/>'
        % (wire_y, wire_y),
        '<path d="M 560 %d L 570 %d L 560 %d" fill="none" stroke="#ffffff" stroke-opacity="0.45" '
        'stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>' % (wire_y - 7, wire_y, wire_y + 7),
        '<circle cx="30" cy="%d" r="4" fill="#ffffff" fill-opacity="0.45"/>' % wire_y,
        block(52, wire_y - 22, 156, "High-pass", "below 80 Hz", "M 0 22 C 8 22 10 4 18 4 L 30 4"),
        block(222, wire_y - 22, 156, "EQ", "cut 323 Hz by 6 dB", "M 0 8 L 9 8 C 13 8 13 22 16 22 C 19 22 19 8 23 8 L 30 8"),
        block(392, wire_y - 22, 156, "Limiter", "peaks at -1 dB", "M 0 24 L 12 4 L 30 4"),
        "</svg>",
    ]
    return "\n".join(parts)


def thumbnail():
    parts = [
        '<svg xmlns="http://www.w3.org/2000/svg" width="120" height="45" viewBox="0 0 120 45">',
        '<rect width="120" height="45" fill="%s"/>' % BACK,
        mascot(5, 5, 0.46),
        text(62, 29.5, "Clippy", 16.5, 800),
        "</svg>",
    ]
    return "\n".join(parts)


def undo():
    """A round arrow that runs back, for "go back to what I proposed". It is white
    on nothing: Renoise gives an icon the colour of its theme."""
    cx = cy = 12
    radius, start = 7.6, math.radians(205)
    tip = polar(cx, cy, radius, start)
    end = polar(cx, cy, radius, start + math.radians(285))
    along = (math.sin(start), -math.cos(start))
    out = (math.cos(start), math.sin(start))
    head = [
        (tip[0] + along[0] * 6.4, tip[1] + along[1] * 6.4),
        (tip[0] + out[0] * 5.2, tip[1] + out[1] * 5.2),
        (tip[0] - out[0] * 5.2, tip[1] - out[1] * 5.2),
    ]
    return (
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24">'
        '<path d="M %.2f %.2f A %.2f %.2f 0 1 1 %.2f %.2f" fill="none" stroke="#fff"'
        ' stroke-width="3" stroke-linecap="round"/>'
        '<path d="M %s Z" fill="#fff"/></svg>'
        % (*tip, radius, radius, *end, " L ".join("%.2f %.2f" % point for point in head))
    )


def icons():
    """Icons/<Name>.png, and the large version that Renoise takes for a zoomed window."""
    folder = BUNDLE / "Icons"
    folder.mkdir(exist_ok=True)
    source = ART / "undo.svg"
    source.write_text(undo() + "\n")
    for suffix, size in (("", 14), ("@4x", 56)):
        target = folder / ("ClippyUndo%s.png" % suffix)
        subprocess.run(["magick", "-background", "none", "-density", "1200", str(source),
                        "-resize", "%dx%d!" % (size, size), "-strip", str(target)], check=True)
        print("wrote", target.relative_to(ROOT))


def pictures():
    for name, svg, size in (("cover", cover(), "600x350"), ("thumbnail", thumbnail(), "120x45")):
        source = ART / (name + ".svg")
        source.write_text(svg + "\n")
        target = BUNDLE / (name + ".png")
        subprocess.run(["magick", "-background", "none", "-density", "192", str(source),
                        "-resize", size + "!", "-strip", str(target)], check=True)
        print("wrote", target.relative_to(ROOT))


if __name__ == "__main__":
    icons()
    if sys.argv[1:] != ["icons"]:
        pictures()
