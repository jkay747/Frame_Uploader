import Accelerate
import CoreGraphics
import Foundation
import Vision

/// What Smart Folders knows about one photo, worked out on this Mac from a small preview.
struct ImageAnalysis: Codable, Hashable, Sendable {
    /// A Vision feature print (revision 2), quantized to one byte per number to keep the index small.
    var vector: QuantizedVector
    /// Vision's scene labels ("beach", "sky", "dog") with their confidence, strongest first, at most 16.
    var labels: [String: Float]
    /// Faces Vision found.
    var faces: Int
    /// 0 for a black-and-white photo, rising with how colorful it is (about 0.3 for a vivid photo).
    var colorfulness: Float
    /// What the "skip boring photos" check looks at. Nil for photos indexed before it existed.
    var quality: PhotoQuality? = nil

    /// Labels that mean a photo shows people.
    static let peopleLabels: Set<String> = ["people", "adult", "child", "baby", "teen", "portrait", "selfie", "crowd", "wedding", "group"]
    /// Labels that mean a photo is a document or a picture of text rather than a picture to hang.
    static let documentLabels: Set<String> = [
        "document", "receipt", "screenshot", "text", "handwriting", "paper", "menu", "printed_page",
        "whiteboard", "blackboard", "diagram", "chart", "map", "invoice", "ticket", "license_plate",
    ]

    var hasPeople: Bool {
        faces > 0 || labels.contains { Self.peopleLabels.contains($0.key) && $0.value >= 0.3 }
    }

    var isDocument: Bool {
        labels.contains { Self.documentLabels.contains($0.key) && $0.value >= 0.3 }
    }

    var isBlackAndWhite: Bool { colorfulness < 0.05 }

    /// The labels as words, strongest first.
    var labelWords: [String] {
        labels.sorted { $0.value > $1.value }.map { ImageAnalyzer.displayName($0.key) }
    }
}

/// Measurements behind the "skip boring photos" check (see `BoringPhotoCheck`), from the same preview.
struct PhotoQuality: Codable, Hashable, Sendable {
    /// Vision's overall aesthetics score, -1 … 1. Nil before macOS 15, which doesn't have it.
    var appeal: Float?
    /// Vision's "utility photo" flag: a receipt, screenshot, whiteboard or parking-spot reminder.
    var isUtility: Bool
    /// The share of the frame covered by the largest object Vision's objectness saliency finds (0 if none).
    var largestObject: Float
    /// Variance of the edge (Laplacian) response on a gray copy, 0 … 255 scale: low means blurry.
    var sharpness: Float
    /// Average brightness, 0 … 1.
    var brightness: Float
    /// Spread of brightness (standard deviation), 0 … 0.5: low means flat or washed out.
    var contrast: Float
    /// Share of pixels that are nearly black, and nearly white.
    var darkShare: Float
    var brightShare: Float
    /// People Vision found from their bodies, so people facing away still count.
    var bodies: Int
    /// Cats and dogs Vision found.
    var animals: Int
}

/// A feature print stored as signed bytes plus one scale factor.
struct QuantizedVector: Codable, Hashable, Sendable {
    var bytes: Data
    var scale: Float

    init(_ values: [Float]) {
        let largest = values.map { abs($0) }.max() ?? 0
        scale = largest > 0 ? largest / 127 : 1
        let inverse = 1 / scale
        bytes = Data(values.map { UInt8(bitPattern: Int8(clamping: Int(($0 * inverse).rounded()))) })
    }

    var floats: [Float] {
        bytes.map { Float(Int8(bitPattern: $0)) * scale }
    }
}

enum ImageAnalyzer {
    /// Big enough for Vision to see what's in the photo; small enough that Photos has it on the Mac
    /// (or fetches a small copy from iCloud) rather than downloading the original.
    static let previewSize = 384

    /// Runs Vision's feature print, scene labels, face, body and animal finders, objectness and
    /// (on macOS 15 or later) aesthetics on a preview, and measures sharpness and exposure.
    /// Slow-ish (tens of milliseconds): call it off the main thread.
    static func analyze(_ image: CGImage) throws -> ImageAnalysis {
        let print = VNGenerateImageFeaturePrintRequest()
        // The same revision as the similar-photo check, so prints mean the same thing on every Mac.
        print.revision = VNGenerateImageFeaturePrintRequestRevision2
        print.imageCropAndScaleOption = .scaleFit
        let classify = VNClassifyImageRequest()
        let faces = VNDetectFaceRectanglesRequest()
        let bodies = VNDetectHumanRectanglesRequest()
        bodies.upperBodyOnly = false
        let animals = VNRecognizeAnimalsRequest()
        let objects = VNGenerateObjectnessBasedSaliencyImageRequest()
        var requests: [VNRequest] = [print, classify, faces, bodies, animals, objects]
        var aesthetics: VNRequest?
        if #available(macOS 15, *) {
            let request = VNCalculateImageAestheticsScoresRequest()
            aesthetics = request
            requests.append(request)
        }

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform(requests)

        guard let observation = print.results?.first else { throw CocoaError(.featureUnsupported) }
        var labels: [String: Float] = [:]
        let strongest = (classify.results ?? [])
            .filter { $0.confidence >= 0.1 }
            .sorted { $0.confidence > $1.confidence }
            .prefix(16)
        for label in strongest {
            labels[label.identifier] = label.confidence
        }
        return ImageAnalysis(
            vector: QuantizedVector(floats(of: observation)),
            labels: labels,
            faces: faces.results?.count ?? 0,
            colorfulness: colorfulness(of: image),
            quality: quality(
                of: image,
                aesthetics: aesthetics,
                largestObject: largestArea(objects.results?.first?.salientObjects ?? []),
                bodies: bodies.results?.filter { $0.confidence >= 0.5 }.count ?? 0,
                animals: animals.results?.filter { $0.confidence >= 0.5 }.count ?? 0
            )
        )
    }

    /// "sky_scene" → "sky scene".
    static func displayName(_ identifier: String) -> String {
        identifier.replacingOccurrences(of: "_", with: " ")
    }

    // MARK: - Comparing

    /// Straight-line distance between two feature prints (0 = identical).
    static func distance(_ a: [Float], _ b: [Float]) -> Float {
        let count = min(a.count, b.count)
        guard count > 0 else { return .greatestFiniteMagnitude }
        var squared: Float = 0
        a.withUnsafeBufferPointer { pa in
            b.withUnsafeBufferPointer { pb in
                vDSP_distancesq(pa.baseAddress!, 1, pb.baseAddress!, 1, &squared, vDSP_Length(count))
            }
        }
        return squared.squareRoot()
    }

    // MARK: - Internals

    private static func quality(of image: CGImage, aesthetics: VNRequest?, largestObject: Float, bodies: Int, animals: Int) -> PhotoQuality {
        var appeal: Float?
        var isUtility = false
        if #available(macOS 15, *), let scores = (aesthetics as? VNCalculateImageAestheticsScoresRequest)?.results?.first {
            appeal = scores.overallScore
            isUtility = scores.isUtility
        }
        let tones = tones(of: image)
        return PhotoQuality(
            appeal: appeal,
            isUtility: isUtility,
            largestObject: largestObject,
            sharpness: tones.sharpness,
            brightness: tones.brightness,
            contrast: tones.contrast,
            darkShare: tones.darkShare,
            brightShare: tones.brightShare,
            bodies: bodies,
            animals: animals
        )
    }

    /// vDSP.standardDeviation needs macOS 15; this works on 14.
    private static func standardDeviation(_ values: [Float], mean: Float) -> Float {
        guard !values.isEmpty else { return 0 }
        return max(vDSP.meanSquare(values) - mean * mean, 0).squareRoot()
    }

    private static func largestArea(_ objects: [VNRectangleObservation]) -> Float {
        objects.map { Float($0.boundingBox.width * $0.boundingBox.height) }.max() ?? 0
    }

    private struct Tones {
        var sharpness: Float
        var brightness: Float
        var contrast: Float
        var darkShare: Float
        var brightShare: Float
    }

    /// Brightness statistics and edge sharpness from a gray copy at most 256 pixels on the long side.
    private static func tones(of image: CGImage) -> Tones {
        let scale = min(1, 256 / Double(max(image.width, image.height, 1)))
        let width = max(Int(Double(image.width) * scale), 3)
        let height = max(Int(Double(image.height) * scale), 3)
        var gray = [UInt8](repeating: 0, count: width * height)
        let drawn: Bool = gray.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        // Unreadable: report a sharp, well-exposed photo so it's never flagged for it.
        guard drawn else { return Tones(sharpness: 1000, brightness: 0.5, contrast: 0.25, darkShare: 0, brightShare: 0) }

        var levels = [Float](repeating: 0, count: gray.count)
        vDSP.convertElements(of: gray, to: &levels)
        vDSP.multiply(1 / 255, levels, result: &levels)
        let mean = vDSP.mean(levels)
        let spread = standardDeviation(levels, mean: mean)
        let dark = levels.reduce(0) { $1 < 0.08 ? $0 + 1 : $0 }
        let bright = levels.reduce(0) { $1 > 0.94 ? $0 + 1 : $0 }

        // The 4-neighbour Laplacian over the inside pixels, then the variance of its response.
        var edges = [Float]()
        edges.reserveCapacity((width - 2) * (height - 2))
        for y in 1..<(height - 1) {
            let row = y * width
            for x in 1..<(width - 1) {
                let center = Float(gray[row + x]) * 4
                let around = Float(gray[row + x - 1]) + Float(gray[row + x + 1])
                    + Float(gray[row - width + x]) + Float(gray[row + width + x])
                edges.append(around - center)
            }
        }
        let edgeSpread = edges.isEmpty ? 0 : standardDeviation(edges, mean: vDSP.mean(edges))
        let total = Float(levels.count)
        return Tones(
            sharpness: edgeSpread * edgeSpread,
            brightness: mean,
            contrast: spread,
            darkShare: Float(dark) / total,
            brightShare: Float(bright) / total
        )
    }

    private static func floats(of observation: VNFeaturePrintObservation) -> [Float] {
        let count = observation.elementCount
        let data = observation.data
        switch observation.elementType {
        case .double:
            return data.withUnsafeBytes { raw in
                Array(raw.bindMemory(to: Double.self).prefix(count)).map { Float($0) }
            }
        default:
            return data.withUnsafeBytes { raw in
                Array(raw.bindMemory(to: Float.self).prefix(count))
            }
        }
    }

    /// Average spread between each pixel's strongest and weakest color channel, on a tiny copy.
    private static func colorfulness(of image: CGImage) -> Float {
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return 1 }
        var total = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let r = Int(pixels[index]), g = Int(pixels[index + 1]), b = Int(pixels[index + 2])
            total += max(r, g, b) - min(r, g, b)
        }
        return Float(total) / Float(side * side * 255)
    }
}
