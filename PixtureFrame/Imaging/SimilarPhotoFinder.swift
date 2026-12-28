import CoreGraphics
import Foundation
import Vision

/// How alike two photos must look before one is flagged as a likely duplicate of the other.
enum SimilarityLevel: String, CaseIterable, Identifiable {
    /// Only near-identical shots: the same photo resized or re-saved, or burst frames.
    case strict
    /// Shots of the same moment taken seconds apart.
    case balanced
    /// Also catches the same scene from a slightly different angle or pose.
    case loose

    var id: String { rawValue }

    var label: String {
        switch self {
        case .strict: return String(localized: "Nearly identical only")
        case .balanced: return String(localized: "Same moment")
        case .loose: return String(localized: "Same scene")
        }
    }

    /// Largest feature-print distance (Vision revision 2, 0 = identical) counted as similar.
    var threshold: Float {
        switch self {
        case .strict: return 0.25
        case .balanced: return 0.4
        case .loose: return 0.55
        }
    }

    static var current: SimilarityLevel {
        let raw = UserDefaults.standard.string(forKey: SettingsKey.similarityLevel) ?? ""
        return SimilarityLevel(rawValue: raw) ?? .balanced
    }
}

/// A Vision feature print: a compact description of what's in a photo, used to compare photos.
final class FeaturePrint: @unchecked Sendable {
    let observation: VNFeaturePrintObservation

    init(observation: VNFeaturePrintObservation) {
        self.observation = observation
    }

    func distance(to other: FeaturePrint) -> Float? {
        var distance: Float = 0
        do {
            try observation.computeDistance(&distance, to: other.observation)
            return distance
        } catch {
            return nil
        }
    }
}

enum SimilarPhotoFinder {
    /// Small previews are plenty for comparing what's in a photo, and fast to load.
    static let previewSize = 360

    static func featurePrint(of image: CGImage) throws -> FeaturePrint {
        let request = VNGenerateImageFeaturePrintRequest()
        // Pin the revision so distances (and the thresholds above) mean the same thing on every Mac.
        request.revision = VNGenerateImageFeaturePrintRequestRevision2
        request.imageCropAndScaleOption = .scaleFit
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        guard let observation = request.results?.first else {
            throw CocoaError(.featureUnsupported)
        }
        return FeaturePrint(observation: observation)
    }

    /// Groups photos that look alike. Each photo is compared with the photo kept for each group so far,
    /// not with every member, so a slow drift across many shots doesn't chain unrelated photos together.
    /// `photos` is in the order to consider them: the first photo of each group is the one kept.
    /// Returns, for every photo in a group of two or more, the ID of the group's kept photo.
    static func groups<ID: Hashable>(_ photos: [(id: ID, print: FeaturePrint)], threshold: Float) -> [ID: ID] {
        var keepers: [(id: ID, print: FeaturePrint)] = []
        var keeperOf: [ID: ID] = [:]
        var sizes: [ID: Int] = [:]

        for photo in photos {
            var best: (id: ID, distance: Float)?
            for keeper in keepers {
                guard let distance = photo.print.distance(to: keeper.print), distance <= threshold else { continue }
                if best == nil || distance < best!.distance {
                    best = (keeper.id, distance)
                }
            }
            if let best {
                keeperOf[photo.id] = best.id
                sizes[best.id, default: 1] += 1
            } else {
                keepers.append(photo)
            }
        }

        for (keeper, _) in sizes {
            keeperOf[keeper] = keeper
        }
        return keeperOf
    }
}

extension SimilarPhotoFinder {
    /// Works out feature prints for photos, four at a time, and hands each one back as it's ready
    /// (nil if the photo couldn't be read). Stops early when the calling task is cancelled.
    static func featurePrints(
        of photos: [(id: UUID, origin: PhotoOrigin)],
        onEach: @escaping @MainActor (UUID, FeaturePrint?) -> Void
    ) async {
        await withTaskGroup(of: (UUID, FeaturePrint?).self) { group in
            var queue = photos[...]
            func addNext() {
                guard let next = queue.popFirst() else { return }
                group.addTask {
                    guard !Task.isCancelled else { return (next.id, nil) }
                    do {
                        let image = try await PhotoLoader.previewImage(for: next.origin, maxPixelSize: previewSize)
                        let print = try await Task.detached(priority: .utility) {
                            try featurePrint(of: image)
                        }.value
                        return (next.id, print)
                    } catch {
                        return (next.id, nil)
                    }
                }
            }
            for _ in 0..<4 { addNext() }
            while let (id, print) = await group.next() {
                guard !Task.isCancelled else { continue }
                await onEach(id, print)
                addNext()
            }
        }
    }
}
