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

    /// Runs Vision's feature print, scene labels and face finder on a preview. Slow-ish (tens of
    /// milliseconds): call it off the main thread.
    static func analyze(_ image: CGImage) throws -> ImageAnalysis {
        let print = VNGenerateImageFeaturePrintRequest()
        // The same revision as the similar-photo check, so prints mean the same thing on every Mac.
        print.revision = VNGenerateImageFeaturePrintRequestRevision2
        print.imageCropAndScaleOption = .scaleFit
        let classify = VNClassifyImageRequest()
        let faces = VNDetectFaceRectanglesRequest()

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([print, classify, faces])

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
            colorfulness: colorfulness(of: image)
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
