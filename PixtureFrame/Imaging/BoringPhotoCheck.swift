import CoreGraphics
import Foundation

/// Why a photo looks boring, in the words the selection sheet shows.
enum BoringReason: String, Hashable, Sendable {
    case utility
    case lowAppeal
    case noSubject
    case document
    case blurry
    case tooDark
    case washedOut
    /// The on-device model looked at a borderline photo and suggested skipping it.
    case model

    var label: String {
        switch self {
        case .utility: return String(localized: "looks like a screenshot or receipt")
        case .lowAppeal: return String(localized: "not much to look at")
        case .noSubject: return String(localized: "no clear subject")
        case .document: return String(localized: "a picture of text")
        case .blurry: return String(localized: "blurry")
        case .tooDark: return String(localized: "too dark")
        case .washedOut: return String(localized: "washed out")
        case .model: return String(localized: "forgettable")
        }
    }
}

/// The boring-photo check's answer for one photo.
struct BoringVerdict: Hashable, Sendable {
    /// Suggest skipping it.
    var isBoring: Bool
    /// The checks it failed, most telling first (may be non-empty for a photo that isn't boring).
    var reasons: [BoringReason]
    /// Close to the line: worth asking the on-device model about.
    var isBorderline: Bool
    /// The model's own few words, when it made the call.
    var modelReason: String?

    /// A short reason for the badge, e.g. "no clear subject, blurry".
    var summary: String {
        if let modelReason, !modelReason.isEmpty { return modelReason }
        return reasons.prefix(2).map(\.label).joined(separator: ", ")
    }
}

/// Decides whether a photo is worth hanging, from what `ImageAnalyzer` measured. Pure and cheap.
///
/// A photo is suggested for skipping when it has no person or pet and fails at least two checks,
/// or Vision calls it a utility photo. Needing two weak signals keeps empty but beautiful photos,
/// such as fog over a lake, from being flagged. Nothing is ever removed: the sheet only unticks.
enum BoringPhotoCheck {
    /// Starting cut-off for Vision's overall aesthetics score (-1 … 1).
    static let appealCutoff: Float = -0.3
    /// A salient object smaller than this share of the frame isn't a clear subject.
    static let smallestSubject: Float = 0.05
    /// Edge variance (0 … 255 scale, 256-pixel gray copy) under which a photo counts as blurry.
    static let blurCutoff: Float = 60

    /// Scene labels that say a photo shows an animal someone would want to keep.
    static let petLabels: Set<String> = [
        "animal", "pet", "dog", "puppy", "cat", "kitten", "bird", "horse", "rabbit", "hamster",
        "parrot", "pony", "canine", "feline", "mammal",
    ]
    /// Scene labels that say nothing about a subject.
    static let genericLabels: Set<String> = [
        "wall", "floor", "ceiling", "sky", "blue_sky", "structure", "material", "textile", "indoor",
        "outdoor", "wood_processed", "paper", "liquid", "water_body", "land",
    ]

    /// Nil when the photo was analyzed before the check existed (no quality measurements).
    static func verdict(for analysis: ImageAnalysis, leniency: Float = BoringPhotoCheck.leniency) -> BoringVerdict? {
        guard let quality = analysis.quality else { return nil }
        if isProtected(analysis, quality) {
            return BoringVerdict(isBoring: false, reasons: [], isBorderline: false)
        }

        // Leniency (0 … 0.3) loosens every cut-off a little.
        let appealCutoff = Self.appealCutoff - leniency
        let smallestSubject = Self.smallestSubject * (1 - leniency * 2)
        let blurCutoff = Self.blurCutoff * (1 - leniency * 2)

        var failed: [BoringReason] = []
        if let appeal = quality.appeal, appeal < appealCutoff { failed.append(.lowAppeal) }

        let topLabel = analysis.labels.values.max() ?? 0
        let strongLabels = analysis.labels.filter { $0.value >= 0.3 }.map(\.key)
        let labelsSayNothing = topLabel < 0.3 || strongLabels.allSatisfy { genericLabels.contains($0) }
        if quality.largestObject < smallestSubject, labelsSayNothing { failed.append(.noSubject) }

        if analysis.isDocument { failed.append(.document) }

        // Blur and exposure are one check between them, so a dim, soft photo isn't counted twice.
        if quality.brightness < 0.15, quality.darkShare > 0.6 + leniency {
            failed.append(.tooDark)
        } else if quality.brightShare > 0.5 + leniency || (quality.brightness > 0.8 && quality.contrast < 0.08) {
            failed.append(.washedOut)
        } else if quality.sharpness < blurCutoff {
            failed.append(.blurry)
        }

        if quality.isUtility {
            return BoringVerdict(isBoring: true, reasons: [.utility] + failed, isBorderline: false)
        }
        let isBoring = failed.count >= 2
        var nearCutoff = false
        if let appeal = quality.appeal { nearCutoff = appeal < appealCutoff + 0.1 }
        let isBorderline = !isBoring && (failed.count == 1 || nearCutoff)
        return BoringVerdict(isBoring: isBoring, reasons: failed, isBorderline: isBorderline)
    }

    /// A photo with a person or a pet is never boring.
    private static func isProtected(_ analysis: ImageAnalysis, _ quality: PhotoQuality) -> Bool {
        if analysis.hasPeople || quality.bodies > 0 || quality.animals > 0 { return true }
        return analysis.labels.contains { petLabels.contains($0.key) && $0.value >= 0.3 }
    }

    // MARK: - Learning from the user

    /// How much more forgiving the check has become, 0 … 0.3.
    static var leniency: Float {
        let stored = Float(UserDefaults.standard.double(forKey: SettingsKey.boringLeniency))
        return min(max(stored, 0), maxLeniency)
    }

    static let maxLeniency: Float = 0.3

    /// After the user confirms a selection: if they ticked back at least half of the photos the
    /// check flagged (and it flagged a few), the check gets a little more forgiving next time.
    static func learn(flagged: Int, tickedBack: Int) {
        guard flagged >= 4, tickedBack * 2 >= flagged else { return }
        let raised = min(leniency + 0.05, maxLeniency)
        UserDefaults.standard.set(Double(raised), forKey: SettingsKey.boringLeniency)
    }

    static func resetLearning() {
        UserDefaults.standard.set(0.0, forKey: SettingsKey.boringLeniency)
    }
}

extension BoringPhotoCheck {
    /// The most borderline photos one selection sends to the on-device model, so a big folder
    /// still finishes in seconds.
    static let maxModelChecks = 40

    /// Checks photos four at a time on this Mac and hands each verdict back as it's ready (nil if
    /// the photo couldn't be read). Borderline photos go to Apple's on-device model when this Mac
    /// has it. Stops early when the calling task is cancelled.
    static func check(
        _ photos: [(id: UUID, origin: PhotoOrigin)],
        onEach: @escaping @MainActor (UUID, BoringVerdict?) -> Void
    ) async {
        let useModel = ThemeModel.isAvailable
        let modelBudget = ModelBudget(limit: useModel ? maxModelChecks : 0)
        await withTaskGroup(of: (UUID, BoringVerdict?).self) { group in
            var queue = photos[...]
            func addNext() {
                guard let next = queue.popFirst() else { return }
                group.addTask {
                    guard !Task.isCancelled else { return (next.id, nil) }
                    do {
                        let image = try await PhotoLoader.previewImage(for: next.origin, maxPixelSize: ImageAnalyzer.previewSize)
                        let analysis = try await Task.detached(priority: .utility) {
                            try ImageAnalyzer.analyze(image)
                        }.value
                        guard var verdict = verdict(for: analysis) else { return (next.id, nil) }
                        if verdict.isBorderline, await modelBudget.take(),
                           let answer = await ThemeModel.judgeBoring(image) {
                            if answer.skip {
                                verdict.isBoring = true
                                verdict.reasons.insert(.model, at: 0)
                                verdict.modelReason = answer.reason
                            }
                            verdict.isBorderline = false
                        }
                        return (next.id, verdict)
                    } catch {
                        return (next.id, nil)
                    }
                }
            }
            for _ in 0..<4 { addNext() }
            while let (id, verdict) = await group.next() {
                guard !Task.isCancelled else { continue }
                await onEach(id, verdict)
                addNext()
            }
        }
    }
}

/// Counts down the model checks one selection may use.
private actor ModelBudget {
    private var remaining: Int

    init(limit: Int) { remaining = limit }

    func take() -> Bool {
        guard remaining > 0 else { return false }
        remaining -= 1
        return true
    }
}
