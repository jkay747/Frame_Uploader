import AppKit

/// Draws the morning screen for a frame of any size and shape: the date, then the day's events and the
/// Kay2-dos, side by side on a landscape frame and one above the other on an upright one.
enum MorningCardRenderer {
    static let tvSize = CGSize(width: 3840, height: 2160)

    static func render(_ agenda: MorningAgenda, style: HostCardStyle, size: CGSize = tvSize) -> CGImage? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else {
            return nil
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        draw(agenda, style: style, size: size)
        return rep.cgImage
    }

    static func data(_ agenda: MorningAgenda, style: HostCardStyle, size: CGSize = tvSize, type: NSBitmapImageRep.FileType) -> Data? {
        guard let image = render(agenda, style: style, size: size) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: type, properties: type == .jpeg ? [.compressionFactor: 0.92] : [:])
    }

    // MARK: - Drawing

    /// Measured from the top left, in pixels. `unit` is 1 on a 4K TV.
    private static func draw(_ agenda: MorningAgenda, style: HostCardStyle, size: CGSize) {
        let portrait = size.height > size.width
        let unit = portrait
            ? min(size.width / 2160, size.height / 3840)
            : min(size.width / 3840, size.height / 2160)
        let margin = 200 * unit
        style.background.setFill()
        NSRect(origin: .zero, size: size).fill()

        var top = 170 * unit
        top += text(agenda.date, font: .systemFont(ofSize: 150 * unit, weight: .bold), color: style.heading,
                    x: margin, top: top, width: size.width - margin * 2, canvas: size)
        top += 10 * unit
        top += text(agenda.heading, font: .systemFont(ofSize: 76 * unit, weight: .medium), color: style.accent,
                    x: margin, top: top, width: size.width - margin * 2, canvas: size)
        top += 90 * unit

        let bottom = size.height - 130 * unit
        let gap = 160 * unit
        let count = CGFloat(max(agenda.sections.count, 1))
        for (index, section) in agenda.sections.enumerated() {
            let area: NSRect
            if portrait {
                // Each one starts right under the last, with an equal share of what's left.
                let left = count - CGFloat(index)
                let height = (bottom - top - gap * (left - 1)) / left
                area = NSRect(x: margin, y: top, width: size.width - margin * 2, height: height)
            } else {
                let width = (size.width - margin * 2 - gap * (count - 1)) / count
                area = NSRect(x: margin + CGFloat(index) * (width + gap), y: top, width: width, height: bottom - top)
            }
            let end = draw(section, in: area, style: style, unit: unit, canvas: size)
            if portrait { top = end + gap }
        }
    }

    /// `area` is measured from the top left too. Returns where the section ended.
    private static func draw(_ section: MorningAgenda.Section, in area: NSRect, style: HostCardStyle, unit: CGFloat, canvas: CGSize) -> CGFloat {
        var top = area.minY
        top += text(section.title.uppercased(), font: .systemFont(ofSize: 50 * unit, weight: .semibold), color: style.accent,
                    x: area.minX, top: top, width: area.width, canvas: canvas, kern: 5 * unit)
        top += 18 * unit
        fill(NSRect(x: area.minX, y: top, width: area.width, height: max(2, 4 * unit)), style.accent.withAlphaComponent(0.5), canvas: canvas)
        top += 34 * unit

        // Every row gets the same height, as large as fits up to a comfortable size.
        let lines = CGFloat(section.rows.count) + (section.note == nil ? 0 : 0.7)
        let rowHeight = min(190 * unit, (area.maxY - top) / max(lines, 1))
        let fontSize = min(72 * unit, rowHeight * 0.42)
        let titleFont = NSFont.systemFont(ofSize: fontSize, weight: .medium)
        let detailFont = NSFont.systemFont(ofSize: fontSize * 0.68, weight: .regular)
        let leadFont = NSFont.monospacedDigitSystemFont(ofSize: fontSize * 0.82, weight: .regular)
        let leadWidth = section.rows
            .map { width(of: $0.lead, font: leadFont) }
            .max() ?? 0

        for row in section.rows {
            var x = area.minX
            let middle = top + rowHeight / 2
            if leadWidth > 0 {
                line(row.lead, font: leadFont, color: style.body, x: x, middle: middle, width: leadWidth, canvas: canvas)
                x += leadWidth + 36 * unit
            }
            if let color = row.color {
                let bar = NSRect(x: x, y: top + rowHeight * 0.14, width: 12 * unit, height: rowHeight * 0.72)
                fill(bar, nsColor(color), canvas: canvas, radius: 6 * unit)
                x += 12 * unit + 32 * unit
            } else {
                let side = fontSize * 0.8
                checkbox(NSRect(x: x, y: middle - side / 2, width: side, height: side), style: style, unit: unit, canvas: canvas)
                x += side + 34 * unit
            }
            let room = area.maxX - x
            let title = (row.isStarred ? "★ " : "") + row.title
            let detailColor = row.isLate ? lateColor(style) : style.body
            if row.color == nil {
                // A task's "Late" or "Today" sits at the right end of its line.
                var titleWidth = room
                if let detail = row.detail {
                    let labelWidth = width(of: detail, font: detailFont)
                    line(detail, font: detailFont, color: detailColor, x: area.maxX - labelWidth, middle: middle, width: labelWidth, canvas: canvas)
                    titleWidth -= labelWidth + 30 * unit
                }
                line(title, font: titleFont, color: style.heading, x: x, middle: middle, width: titleWidth, canvas: canvas)
            } else if let detail = row.detail {
                line(title, font: titleFont, color: style.heading, x: x, middle: top + rowHeight * 0.34, width: room, canvas: canvas)
                line(detail, font: detailFont, color: detailColor, x: x, middle: top + rowHeight * 0.72, width: room, canvas: canvas)
            } else {
                line(title, font: titleFont, color: style.heading, x: x, middle: middle, width: room, canvas: canvas)
            }
            top += rowHeight
        }
        if let note = section.note {
            let font = NSFont.systemFont(ofSize: section.rows.isEmpty ? 64 * unit : fontSize * 0.8, weight: .regular)
            line(note, font: font, color: style.body, x: area.minX, middle: top + rowHeight * 0.35, width: area.width, canvas: canvas)
            top += rowHeight * 0.7
        }
        return top
    }

    private static func lateColor(_ style: HostCardStyle) -> NSColor {
        style == .light
            ? NSColor(srgbRed: 0.75, green: 0.13, blue: 0.10, alpha: 1)
            : NSColor(srgbRed: 1.0, green: 0.50, blue: 0.42, alpha: 1)
    }

    private static func nsColor(_ rgb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }

    // MARK: Top-left coordinates to AppKit's bottom-left ones

    private static func flip(_ rect: NSRect, _ canvas: CGSize) -> NSRect {
        NSRect(x: rect.minX, y: canvas.height - rect.maxY, width: rect.width, height: rect.height)
    }

    private static func fill(_ rect: NSRect, _ color: NSColor, canvas: CGSize, radius: CGFloat = 0) {
        color.setFill()
        NSBezierPath(roundedRect: flip(rect, canvas), xRadius: radius, yRadius: radius).fill()
    }

    private static func checkbox(_ rect: NSRect, style: HostCardStyle, unit: CGFloat, canvas: CGSize) {
        // Inset by half the line, so the outline stays inside and lines up with the heading's rule.
        let lineWidth = max(2, 6 * unit)
        let box = flip(rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2), canvas)
        let path = NSBezierPath(roundedRect: box, xRadius: rect.width * 0.22, yRadius: rect.width * 0.22)
        path.lineWidth = lineWidth
        style.accent.setStroke()
        path.stroke()
    }

    private static func attributed(_ string: String, font: NSFont, color: NSColor, kern: CGFloat = 0) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        // An event or task title can hold line breaks; each one gets a single line here.
        let single = string.split(whereSeparator: \.isNewline).joined(separator: " ")
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        // Even a kern of 0 changes the width: it turns off the font's own spacing.
        if kern != 0 { attributes[.kern] = kern }
        return NSAttributedString(string: single, attributes: attributes)
    }

    /// The room a line needs, measured exactly as it's drawn, with a little to spare so rounding never cuts it.
    private static func width(of string: String, font: NSFont) -> CGFloat {
        guard !string.isEmpty else { return 0 }
        return ceil(attributed(string, font: font, color: .black).size().width + font.pointSize * 0.08)
    }

    /// One line with its top at `top`, cut short with … if it's too long. Returns its height.
    @discardableResult
    private static func text(_ string: String, font: NSFont, color: NSColor, x: CGFloat, top: CGFloat, width: CGFloat, canvas: CGSize, kern: CGFloat = 0) -> CGFloat {
        let text = attributed(string, font: font, color: color, kern: kern)
        let height = ceil(text.size().height)
        text.draw(with: flip(NSRect(x: x, y: top, width: max(width, 1), height: height), canvas), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        return height
    }

    /// One line centred on `middle`.
    private static func line(_ string: String, font: NSFont, color: NSColor, x: CGFloat, middle: CGFloat, width: CGFloat, canvas: CGSize) {
        let height = ceil(attributed(string, font: font, color: color).size().height)
        text(string, font: font, color: color, x: x, top: middle - height / 2, width: width, canvas: canvas)
    }
}
