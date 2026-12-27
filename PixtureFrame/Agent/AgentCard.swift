import AppKit

/// An agent's answer, drawn as a picture of any size and shape: the question small at the top, the answer
/// as large as fits.
struct AgentCard {
    var question: String
    var answer: String
    /// "ChatGPT · 4:05 PM · weather.gov"
    var footer: String

    struct Colors {
        var background: NSColor
        var answer: NSColor
        var question: NSColor
        var accent: NSColor

        init(_ style: HostCardStyle) {
            background = style.background
            answer = style.heading
            question = style.body
            accent = style.accent
        }

        /// Pure black, white and red: colours a Fraimic's E Ink has, so the text isn't speckled.
        static let eInk: Colors = {
            var colors = Colors(.light)
            colors.background = NSColor(deviceRed: 1, green: 1, blue: 1, alpha: 1)
            colors.answer = NSColor(deviceRed: 0, green: 0, blue: 0, alpha: 1)
            colors.question = colors.answer
            colors.accent = NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1)
            return colors
        }()
    }

    func image(size: CGSize, colors: Colors) -> CGImage? {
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
        draw(size: size, colors: colors)
        return rep.cgImage
    }

    /// Lays out from the top down, with the origin at the bottom left.
    private func draw(size: CGSize, colors: Colors) {
        let unit = min(size.width, size.height) / 1000
        let margin = 90 * unit
        let width = size.width - margin * 2
        colors.background.setFill()
        NSRect(origin: .zero, size: size).fill()
        colors.accent.setFill()
        NSRect(x: 0, y: 0, width: 16 * unit, height: size.height).fill()

        let footerText = text(footer, size: 28 * unit, weight: .regular, color: colors.question)
        let footerHeight = height(footerText, width: width, limit: 40 * unit)
        draw(footerText, in: NSRect(x: margin, y: margin * 0.7, width: width, height: footerHeight))

        var top = size.height - margin
        let questionText = text("“\(question)”", size: 42 * unit, weight: .medium, color: colors.accent)
        // Two lines at most.
        let questionHeight = height(questionText, width: width, limit: 108 * unit)
        draw(questionText, in: NSRect(x: margin, y: top - questionHeight, width: width, height: questionHeight))
        top -= questionHeight + 40 * unit

        let available = top - margin * 0.7 - footerHeight - 40 * unit
        var fontSize = 96 * unit
        let smallest = 30 * unit
        var body = text(answer, size: fontSize, weight: .semibold, color: colors.answer)
        while fontSize > smallest, height(body, width: width) > available {
            fontSize -= 2 * unit
            body = text(answer, size: fontSize, weight: .semibold, color: colors.answer)
        }
        let bodyHeight = height(body, width: width, limit: available)
        // Short answers sit in the middle of the space.
        let y = top - bodyHeight - max(0, (available - bodyHeight) * 0.4)
        draw(body, in: NSRect(x: margin, y: y, width: width, height: bodyHeight))
    }

    private func text(_ string: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let lines = string.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = size * 0.1
            paragraph.paragraphSpacing = size * 0.25
            // A bullet's wrapped lines sit under its text.
            if line.hasPrefix("• ") { paragraph.headIndent = size * 0.6 }
            result.append(NSAttributedString(string: line + (index < lines.count - 1 ? "\n" : ""), attributes: [
                .font: NSFont.systemFont(ofSize: size, weight: weight),
                .foregroundColor: color,
                .paragraphStyle: paragraph,
            ]))
        }
        return result
    }

    private func height(_ text: NSAttributedString, width: CGFloat, limit: CGFloat = .greatestFiniteMagnitude) -> CGFloat {
        let size = NSSize(width: width, height: .greatestFiniteMagnitude)
        return min(limit, ceil(text.boundingRect(with: size, options: [.usesLineFragmentOrigin, .usesFontLeading]).height))
    }

    /// Text that doesn't fit ends in "…".
    private func draw(_ text: NSAttributedString, in rect: NSRect) {
        text.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
    }
}
