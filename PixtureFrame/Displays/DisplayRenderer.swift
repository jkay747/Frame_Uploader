import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension PhotoProcessor {
    /// Draws a photo for any display: its canvas size, shape and file format.
    /// The Samsung Frame has its own tuned path, `makeTVImage`.
    func makeImage(from data: Data, spec: RenderSpec, adjustment: PhotoAdjustment = PhotoAdjustment()) throws -> RenderedImage {
        if spec == .samsungFrame {
            let (jpeg, mode) = try makeTVImage(from: data, adjustment: adjustment)
            return .jpeg(jpeg, mode: mode)
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw PhotoProcessingError.unreadableImage
        }
        // Small canvases need far fewer pixels than the TV; three times the long side leaves room for a crop.
        let longest = Int(max(spec.size.width, spec.size.height))
        let image = try ImageLoader.image(from: source, maxPixelSize: min(longest * 3, 12_000))
        var detection = image
        if max(image.width, image.height) > Self.detectionPixelSize {
            detection = try ImageLoader.image(from: source, maxPixelSize: Self.detectionPixelSize)
        }
        let photoSize = CGSize(width: image.width, height: image.height)
        let canvas: CGSize
        let mode: FitMode
        if spec.keepsShape {
            // The whole photo, at its own shape: a crop to its own aspect is the full frame.
            let scale = min(1, 3840 / max(photoSize.width, photoSize.height))
            canvas = CGSize(width: (photoSize.width * scale).rounded(), height: (photoSize.height * scale).rounded())
            mode = .smartCrop
        } else {
            canvas = spec.size
            mode = Self.fitMode(for: photoSize, canvas: canvas, adjustment: adjustment)
        }
        // A keep-shape render ignores any hand-placed crop, which was made for the TV's 16:9.
        let used = spec.keepsShape ? PhotoAdjustment() : adjustment
        let (rendered, usedMode) = try render(image, detectionImage: detection, outputSize: canvas, adjustment: used, mode: mode)

        switch spec.format {
        case .jpeg(let quality):
            var jpeg = try jpegData(rendered, quality: quality)
            if let maxBytes = spec.maxBytes {
                for lower in [quality - 0.07, quality - 0.15, 0.6] where jpeg.count > maxBytes && lower > 0.3 {
                    jpeg = try jpegData(rendered, quality: lower)
                }
            }
            return RenderedImage(payload: jpeg, viewable: jpeg, fileExtension: "jpg", mode: usedMode)

        case .spectra6(let rotation):
            let dithered = try Spectra6.dither(rendered)
            let native = Spectra6.rotate(dithered, clockwise: rotation)
            let buffer: Data
            if native.width == Spectra6.panelWidth, native.height == Spectra6.panelHeight {
                buffer = Spectra6.pack(native)
            } else if native.width == Spectra6.largeWidth, native.height == Spectra6.largeHeight {
                buffer = Spectra6.packLarge(native)
            } else {
                throw Spectra6Error.wrongSize(native.width, native.height)
            }
            let preview = try Spectra6.previewImage(dithered)
            let png = try pngData(preview)
            return RenderedImage(payload: buffer, viewable: png, fileExtension: "bin", mode: usedMode)
        }
    }

    /// A small picture of exactly what a display will show, dithering included.
    func makeDisplayPreview(from image: CGImage, spec: RenderSpec, adjustment: PhotoAdjustment = PhotoAdjustment(), maxSide: CGFloat = 480) throws -> CGImage {
        let shape = spec.keepsShape ? CGSize(width: image.width, height: image.height) : spec.size
        let scale = min(1, maxSide / max(shape.width, shape.height))
        let size = CGSize(width: (shape.width * scale).rounded(), height: (shape.height * scale).rounded())
        let mode = Self.fitMode(for: CGSize(width: image.width, height: image.height), canvas: size, adjustment: adjustment)
        let (rendered, _) = try render(image, detectionImage: image, outputSize: size, adjustment: adjustment, mode: mode)
        if case .spectra6 = spec.format {
            return try Spectra6.previewImage(Spectra6.dither(rendered))
        }
        return rendered
    }

    /// Fill or fit for a display of any shape. Photos the same way round as the screen are cropped
    /// to fill it, unless their shapes are very different (a panorama on a 4:3 frame); others are
    /// shown whole over a blurred copy, as on the TV.
    static func fitMode(for photo: CGSize, canvas: CGSize, adjustment: PhotoAdjustment) -> FitMode {
        switch adjustment.fit {
        case .smartCrop: return .smartCrop
        case .blurredBackground: return .blurredBackground
        case .automatic:
            if adjustment.crop != nil { return .smartCrop }
            guard photo.width > 0, photo.height > 0, canvas.width > 0, canvas.height > 0 else { return .smartCrop }
            let photoAspect = photo.width / photo.height
            let canvasAspect = canvas.width / canvas.height
            let sameWayRound = (photoAspect >= 1) == (canvasAspect >= 1)
            let mismatch = max(photoAspect, canvasAspect) / min(photoAspect, canvasAspect)
            return sameWayRound && mismatch < 1.8 ? .smartCrop : .blurredBackground
        }
    }

    func pngData(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw PhotoProcessingError.renderFailed
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw PhotoProcessingError.renderFailed }
        return data as Data
    }
}

enum Spectra6Error: LocalizedError {
    case wrongSize(Int, Int)

    var errorDescription: String? {
        switch self {
        case .wrongSize(let width, let height):
            return String(localized: "The E Ink picture came out \(width) × \(height); a Fraimic needs 1600 × 1200 (13.3\") or 1440 × 2560 (31.5\").")
        }
    }
}

/// The six-colour E Ink Spectra 6 panel in the Fraimic 13.3" canvas.
///
/// The frame does no processing of its own: the app dithers the photo to six inks and packs them
/// in the panel's native order. The layout was worked out on real frames by the open-source Home
/// Assistant integration (github.com/kristofferR/ha-fraimic-eink, `image_convert.py`): two halves,
/// bottom half first; within each half, columns left to right, each column bottom-up, two
/// vertically adjacent pixels per byte, the first in the high nibble.
enum Spectra6 {
    static let panelWidth = 1600
    static let panelHeight = 1200
    /// The 31.5" canvas (EL315 panel), natively portrait.
    static let largeWidth = 1440
    static let largeHeight = 2560
    static let standardBufferSize = 960_000
    static let largeBufferSize = 2_304_000

    /// A picture reduced to palette positions (0 black, 1 white, 2 yellow, 3 red, 4 blue, 5 green).
    struct Indexed {
        var width: Int
        var height: Int
        var pixels: [UInt8]
    }

    /// How each ink actually looks, measured by the integration's authors. Dithering against these
    /// (not pure primaries) keeps skies and skin from turning garish.
    static let palette: [(r: Float, g: Float, b: Float)] = [
        (0x00, 0x00, 0x00),
        (0xFF, 0xFF, 0xFF),
        (0xF0, 0xE0, 0x50),
        (0xA0, 0x20, 0x20),
        (0x50, 0x80, 0xB8),
        (0x60, 0x80, 0x50),
    ]
    /// The panel's code for each palette position. Code 4 is unused.
    static let panelCodes: [UInt8] = [0x0, 0x1, 0x2, 0x3, 0x5, 0x6]

    /// Floyd–Steinberg dithering, serpentine, in linear light, matched in OKLab.
    static func dither(_ image: CGImage) throws -> Indexed {
        let width = image.width
        let height = image.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let drewOK: Bool = rgba.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drewOK else { throw PhotoProcessingError.renderFailed }

        // A tiny, muted gamut: lift contrast and saturation first, as Fraimic's own converter does.
        let contrast: Float = 1.15
        let saturation: Float = 1.25
        var linear = [Float](repeating: 0, count: width * height * 3)
        for i in 0..<(width * height) {
            var r = Float(rgba[i * 4]) / 255
            var g = Float(rgba[i * 4 + 1]) / 255
            var b = Float(rgba[i * 4 + 2]) / 255
            let luma = 0.299 * r + 0.587 * g + 0.114 * b
            r = luma + (r - luma) * saturation
            g = luma + (g - luma) * saturation
            b = luma + (b - luma) * saturation
            r = (r - 0.5) * contrast + 0.5
            g = (g - 0.5) * contrast + 0.5
            b = (b - 0.5) * contrast + 0.5
            linear[i * 3] = toLinear(clamp(r))
            linear[i * 3 + 1] = toLinear(clamp(g))
            linear[i * 3 + 2] = toLinear(clamp(b))
        }

        let paletteLinear = palette.map { (toLinear($0.r / 255), toLinear($0.g / 255), toLinear($0.b / 255)) }
        let paletteLab = paletteLinear.map { oklab($0.0, $0.1, $0.2) }

        var indices = [UInt8](repeating: 1, count: width * height)
        for y in 0..<height {
            let leftToRight = y % 2 == 0
            let step = leftToRight ? 1 : -1
            var x = leftToRight ? 0 : width - 1
            for _ in 0..<width {
                let i = (y * width + x) * 3
                let r = clamp(linear[i]), g = clamp(linear[i + 1]), b = clamp(linear[i + 2])
                let lab = oklab(r, g, b)
                var best = 0
                var bestDistance = Float.greatestFiniteMagnitude
                for (index, candidate) in paletteLab.enumerated() {
                    let dl = lab.0 - candidate.0, da = lab.1 - candidate.1, db = lab.2 - candidate.2
                    let distance = dl * dl + da * da + db * db
                    if distance < bestDistance {
                        bestDistance = distance
                        best = index
                    }
                }
                indices[y * width + x] = UInt8(best)
                let chosen = paletteLinear[best]
                let errors = (r - chosen.0, g - chosen.1, b - chosen.2)
                // Floyd–Steinberg weights, mirrored on right-to-left rows.
                spread(errors, to: x + step, y, 7.0 / 16, &linear, width, height)
                spread(errors, to: x - step, y + 1, 3.0 / 16, &linear, width, height)
                spread(errors, to: x, y + 1, 5.0 / 16, &linear, width, height)
                spread(errors, to: x + step, y + 1, 1.0 / 16, &linear, width, height)
                x += step
            }
        }
        return Indexed(width: width, height: height, pixels: indices)
    }

    /// Turns the picture clockwise by 0, 90, 180 or 270 degrees.
    static func rotate(_ image: Indexed, clockwise degrees: Int) -> Indexed {
        let w = image.width, h = image.height
        switch ((degrees % 360) + 360) % 360 {
        case 90:
            var out = [UInt8](repeating: 1, count: w * h)
            // (x, y) moves to (h - 1 - y, x) in an h-wide picture.
            for y in 0..<h { for x in 0..<w { out[x * h + (h - 1 - y)] = image.pixels[y * w + x] } }
            return Indexed(width: h, height: w, pixels: out)
        case 180:
            return Indexed(width: w, height: h, pixels: image.pixels.reversed())
        case 270:
            var out = [UInt8](repeating: 1, count: w * h)
            // (x, y) moves to (y, w - 1 - x) in an h-wide picture.
            for y in 0..<h { for x in 0..<w { out[(w - 1 - x) * h + y] = image.pixels[y * w + x] } }
            return Indexed(width: h, height: w, pixels: out)
        default:
            return image
        }
    }

    /// The panel buffer: 960,000 bytes for 1600 × 1200.
    static func pack(_ image: Indexed) -> Data {
        let width = image.width, height = image.height
        let half = height / 2
        var out = [UInt8]()
        out.reserveCapacity(width * height / 2)
        for (top, bottom) in [(half, height), (0, half)] { // bottom half first
            for x in 0..<width {
                var y = bottom - 1
                while y > top {
                    let high = panelCodes[Int(image.pixels[y * width + x])]
                    let low = panelCodes[Int(image.pixels[(y - 1) * width + x])]
                    out.append(high << 4 | low)
                    y -= 2
                }
            }
        }
        return Data(out)
    }

    /// The 31.5" panel buffer: 2,304,000 bytes for a native 1440 × 2560 portrait picture.
    ///
    /// Ported from the Home Assistant integration's `_pack_el315` (MIT, verified on real frames). The
    /// picture is flipped upside down and split in two 1280-row halves, bottom half first. Each half is
    /// regrouped into 720 strips, strip r holding pixel columns 2r and 2r+1 of every row in turn
    /// (2,560 pixels). Each strip is cut into four 800-pixel controller blocks; the fourth has only
    /// 160 real pixels and is padded with white. Blocks are written one after another (4 per half,
    /// 288,000 bytes each), two pixels per byte, the first in the high nibble.
    static func packLarge(_ image: Indexed) -> Data {
        let width = largeWidth, height = largeHeight
        let halfRows = height / 2          // 1280
        let blockRows = width / 2          // 720
        let blockPixels = 800
        let white = panelCodes[1]
        var out = [UInt8]()
        out.reserveCapacity(largeBufferSize)
        for half in 0..<2 {
            for ic in 0..<4 {
                let realPixels = ic == 3 ? 160 : blockPixels
                let start = ic * blockPixels
                for r in 0..<blockRows {
                    var nibbles = [UInt8](repeating: white, count: blockPixels)
                    for k in 0..<realPixels {
                        // Position in the 2,560-pixel strip: row y of the half, column 2r + c.
                        let index = start + k
                        let yInHalf = index / 2
                        let column = 2 * r + index % 2
                        // Flipped picture: row (half * 1280 + yInHalf) counts from the bottom.
                        let flippedRow = half * halfRows + yInHalf
                        let row = height - 1 - flippedRow
                        nibbles[k] = panelCodes[Int(image.pixels[row * width + column])]
                    }
                    for pair in stride(from: 0, to: blockPixels, by: 2) {
                        out.append(nibbles[pair] << 4 | nibbles[pair + 1])
                    }
                }
            }
        }
        return Data(out)
    }

    /// What the panel will show, in its real ink colours.
    static func previewImage(_ image: Indexed) throws -> CGImage {
        var rgba = [UInt8](repeating: 255, count: image.width * image.height * 4)
        for (i, index) in image.pixels.enumerated() {
            let colour = palette[Int(index)]
            rgba[i * 4] = UInt8(colour.r)
            rgba[i * 4 + 1] = UInt8(colour.g)
            rgba[i * 4 + 2] = UInt8(colour.b)
        }
        let data = Data(rgba) as CFData
        guard let provider = CGDataProvider(data: data),
              let result = CGImage(
                  width: image.width,
                  height: image.height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: image.width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              )
        else {
            throw PhotoProcessingError.renderFailed
        }
        return result
    }

    // MARK: - Colour helpers

    private static func clamp(_ value: Float) -> Float { min(max(value, 0), 1) }

    private static func toLinear(_ value: Float) -> Float {
        value <= 0.04045 ? value / 12.92 : powf((value + 0.055) / 1.055, 2.4)
    }

    private static func oklab(_ r: Float, _ g: Float, _ b: Float) -> (Float, Float, Float) {
        let l = cbrtf(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrtf(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrtf(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return (
            0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        )
    }

    private static func spread(
        _ error: (Float, Float, Float),
        to x: Int,
        _ y: Int,
        _ weight: Float,
        _ linear: inout [Float],
        _ width: Int,
        _ height: Int
    ) {
        guard x >= 0, x < width, y < height else { return }
        let i = (y * width + x) * 3
        linear[i] += error.0 * weight
        linear[i + 1] += error.1 * weight
        linear[i + 2] += error.2 * weight
    }
}
