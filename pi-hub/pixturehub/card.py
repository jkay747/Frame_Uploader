"""Draws the morning screen. The look follows PixtureFrame/Morning/MorningCardRenderer.swift."""

import io
import math
import unicodedata

SIZE = (3840, 2160)
FONTS = "/usr/share/fonts/opentype/inter/Inter-{}.otf"
MARGIN, GAP = 200, 160

# Background, headings, text, accent, late
STYLES = {
    "light": ("#f5f2eb", "#1a1a1a", "#474747", "#b86b38", "#bf211a"),
    "dark": ("#141414", "#ffffff", "#d1d1d1", "#edc26b", "#ff806b"),
    "warm": ("#33261f", "#faf0db", "#e0d1bd", "#f2a866", "#ff806b"),
}


def _plain(text):
    """One line, without emoji: the font has none, and would draw boxes."""
    def drawable(c):
        kind = unicodedata.category(c)
        if kind in ("So", "Sk"):  # Symbols: ° and ™ are fine.
            return ord(c) < 0x2190
        return kind not in ("Cf", "Cn", "Co", "Cs") and (kind != "Mn" or unicodedata.combining(c))

    text = "".join(c for c in text if drawable(c) or c.isspace())
    return " ".join(text.split())


def _mix(a, b, share):
    pairs = [(int(a[i:i + 2], 16), int(b[i:i + 2], 16)) for i in (1, 3, 5)]
    return tuple(round(x * share + y * (1 - share)) for x, y in pairs)


def draw(agenda, style="light"):
    """The agenda (see morning.make_agenda) as a JPEG for a 4K TV."""
    from PIL import Image, ImageDraw, ImageFont

    background, heading, body, accent, late = STYLES[style]
    image = Image.new("RGB", SIZE, background)
    canvas = ImageDraw.Draw(image)

    def font(weight, size):
        return ImageFont.truetype(FONTS.format(weight), round(size))

    def line(text, face, color, x, middle, width):
        """One line centred on `middle`, cut short with … if it's too long."""
        text = _plain(text)
        if face.getlength(text) > width:
            low, high = 0, len(text)
            while low < high:
                half = (low + high + 1) // 2
                if face.getlength(text[:half].rstrip() + "…") <= width:
                    low = half
                else:
                    high = half - 1
            text = text[:low].rstrip() + "…"
        canvas.text((x, middle), text, font=face, fill=color, anchor="lm")

    width = SIZE[0] - 2 * MARGIN
    line(agenda["date"], font("Bold", 150), heading, MARGIN, 260, width)
    line(agenda["heading"], font("Medium", 76), accent, MARGIN, 415, width)

    sections = agenda["sections"]
    each = (width - GAP * (len(sections) - 1)) // len(sections)
    for number, section in enumerate(sections):
        left = MARGIN + number * (each + GAP)
        right, top = left + each, 560
        x, title_font = left, font("SemiBold", 50)
        for letter in section["title"].upper():
            canvas.text((x, top + 30), letter, font=title_font, fill=accent, anchor="lm")
            x += title_font.getlength(letter) + 5
        canvas.rectangle((left, top + 78, right, top + 81), fill=_mix(accent, background, 0.5))
        top += 116

        # Every row gets the same height, as large as fits up to a comfortable size.
        rows, notes = section["rows"], section["notes"]
        height = min(190, (SIZE[1] - 130 - top) / max(len(rows) + 0.7 * len(notes), 1))
        size = min(72, height * 0.42)
        name, detail, lead = font("Medium", size), font("Regular", size * 0.68), font("Regular", size * 0.82)
        lead_width = max((lead.getlength(row["lead"]) for row in rows), default=0)
        for row in rows:
            x, middle = left, top + height / 2
            if lead_width:
                line(row["lead"], lead, body, x, middle, lead_width + 1)
                x += lead_width + 36
            title_middle, title_right = middle, right
            if row["color"]:
                canvas.rounded_rectangle((x, top + height * 0.14, x + 12, top + height * 0.86), 6, fill=row["color"])
                x += 44
                if row["detail"]:
                    title_middle = top + height * 0.34
                    line(row["detail"], detail, body, x, top + height * 0.72, right - x)
            else:
                side = size * 0.8
                canvas.rounded_rectangle((x, middle - side / 2, x + side, middle + side / 2), side * 0.22, outline=accent, width=6)
                x += side + 34
                if row["starred"]:
                    _star(canvas, x + size * 0.42, middle, size * 0.46, accent)
                    x += size * 1.1
                if row["detail"]:
                    label = detail.getlength(row["detail"])
                    line(row["detail"], detail, late if row["late"] else body, right - label, middle, label + 1)
                    title_right -= label + 30
            line(row["title"], name, heading, x, title_middle, title_right - x)
            top += height
        for note in notes:
            line(note, font("Regular", size * 0.8 if rows else 58), body, left, top + height * 0.35, each)
            top += height * 0.7

    data = io.BytesIO()
    image.save(data, "JPEG", quality=92)
    return data.getvalue()


def _star(canvas, x, y, radius, color):
    points = []
    for corner in range(10):
        reach, angle = radius * (0.42 if corner % 2 else 1), math.pi * (corner / 5 - 0.5)
        points.append((x + reach * math.cos(angle), y + reach * math.sin(angle)))
    canvas.polygon(points, fill=color)
