import CoreGraphics
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple's on-device language model (Apple Intelligence), used to name a theme from its seed
/// photos and to judge whether a shortlisted photo fits. Runs entirely on the Mac.
///
/// Needs macOS 27 (image input) on an Apple Intelligence Mac with Apple Intelligence turned on.
/// Without it, Smart Folders still work from Vision alone: good at "looks like", weaker at
/// "means the same thing".
enum ThemeModel {
    struct Theme: Sendable {
        var name: String
        var tags: [String]
    }

    struct Verdict: Sendable {
        var fits: Bool
        /// 0 … 1.
        var score: Double
        var reason: String
    }

    /// Whether the model can be used on this Mac right now.
    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 27, *) {
            return SystemLanguageModel.default.isAvailable
        }
        #endif
        return false
    }

    /// Why the model can't be used, for the Smart Folders window.
    static var unavailableReason: String? {
        #if canImport(FoundationModels)
        if #available(macOS 27, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return nil
            case .unavailable(.deviceNotEligible):
                return String(localized: "This Mac can't run Apple Intelligence, so matching uses Vision only.")
            case .unavailable(.appleIntelligenceNotEnabled):
                return String(localized: "Turn on Apple Intelligence in System Settings for smarter matching. Until then, matching uses Vision only.")
            case .unavailable(.modelNotReady):
                return String(localized: "Apple Intelligence is still getting ready. Matching uses Vision only for now.")
            case .unavailable:
                return String(localized: "Apple Intelligence isn't available, so matching uses Vision only.")
            }
        }
        #endif
        return String(localized: "Smarter matching needs macOS 27 with Apple Intelligence. Matching uses Vision only.")
    }

    /// Names what the seed photos have in common. `labels` are Vision's strongest shared labels.
    /// Returns nil if the model isn't available or declines.
    static func theme(seedImages: [CGImage], labels: [String]) async -> Theme? {
        #if canImport(FoundationModels)
        if #available(macOS 27, *), isAvailable {
            return await ModelCalls.theme(seedImages: seedImages, labels: labels)
        }
        #endif
        return nil
    }

    struct KeepOrSkip: Sendable {
        var skip: Bool
        /// A few lowercase words, e.g. "blurry shot of a wall".
        var reason: String
    }

    /// Asks whether a borderline photo is worth hanging, for the "skip boring photos" check.
    /// Returns nil if the model isn't available or declines.
    static func judgeBoring(_ image: CGImage) async -> KeepOrSkip? {
        #if canImport(FoundationModels)
        if #available(macOS 27, *), isAvailable {
            return await ModelCalls.judgeBoring(image)
        }
        #endif
        return nil
    }

    /// Asks whether one photo fits the theme. Returns nil if the model isn't available or declines.
    static func judge(_ image: CGImage, theme: ThemeCard) async -> Verdict? {
        #if canImport(FoundationModels)
        if #available(macOS 27, *), isAvailable {
            return await ModelCalls.judge(image, theme: theme)
        }
        #endif
        return nil
    }
}

#if canImport(FoundationModels)
@available(macOS 27, *)
@Generable
private struct GeneratedTheme {
    @Guide(description: "A short, friendly name for what these photos have in common, 2 to 6 words, for example \"Black-and-white beach landscapes\" or \"The kids outdoors in summer\". No quotation marks.")
    var name: String

    @Guide(description: "Single words or short phrases naming the subject, setting, season, mood or style the photos share, lowercase.", .count(3...8))
    var tags: [String]
}

@available(macOS 27, *)
@Generable
private struct GeneratedVerdict {
    @Guide(description: "Whether the photo fits the theme well enough to hang next to the others.")
    var fits: Bool

    @Guide(description: "How well the photo fits the theme, from 0 (not at all) to 100 (perfectly).", .range(0...100))
    var score: Int

    @Guide(description: "Why it fits or not, as 2 to 5 short lowercase words or phrases separated by commas, for example \"beach, sunset, no people\".")
    var reason: String
}

@available(macOS 27, *)
@Generable
private struct GeneratedKeepOrSkip {
    @Guide(description: "True if the photo is forgettable and not worth showing on a picture frame: an accidental shot, a blurry or very dark photo, a reminder photo of a receipt, label, screen or parking spot, or a picture with nothing in particular to look at. False for anything with real appeal, including empty but beautiful landscapes, art, and anything showing people or pets.")
    var skip: Bool

    @Guide(description: "Why, as 2 to 5 short lowercase words, for example \"blurry shot of a floor\" or \"calm misty lake\".")
    var reason: String
}

@available(macOS 27, *)
private enum ModelCalls {
    static let instructions = """
        You help choose photos to show on a picture-frame TV. You look at photos and describe, in plain \
        words, what they have in common: subject, setting, season, time of day, colors, mood and style. \
        Be concrete and brief. Write names and reasons in \(language), and tags always in English.
        """

    /// The app's language, by its English name, for the words people read.
    private static let language: String = {
        let code = Bundle.main.preferredLocalizations.first ?? "en"
        return Locale(identifier: "en").localizedString(forLanguageCode: code) ?? "English"
    }()

    static func theme(seedImages: [CGImage], labels: [String]) async -> ThemeModel.Theme? {
        // A handful of seeds is enough to see the theme and keeps the prompt inside the model's context.
        let images = Array(seedImages.prefix(6))
        let hint = labels.isEmpty ? "" : " An image classifier saw these in most of them: \(labels.joined(separator: ", "))."
        let session = LanguageModelSession(instructions: instructions)
        do {
            let response = try await session.respond(generating: GeneratedTheme.self) {
                "These \(images.count) photos were picked as favorites for a picture frame.\(hint) What theme do they share?"
                for image in images {
                    Attachment(image)
                }
            }
            let name = response.content.name.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"“”")))
            let tags = response.content.tags
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
            guard !name.isEmpty else { return nil }
            return ThemeModel.Theme(name: name, tags: tags)
        } catch {
            return nil
        }
    }

    static func judgeBoring(_ image: CGImage) async -> ThemeModel.KeepOrSkip? {
        let session = LanguageModelSession(instructions: instructions)
        do {
            let response = try await session.respond(
                generating: GeneratedKeepOrSkip.self,
                options: GenerationOptions(samplingMode: .greedy)
            ) {
                "Is this photo worth showing on a picture-frame TV, or should it be skipped? When in doubt, keep it."
                Attachment(image)
            }
            let answer = response.content
            return ThemeModel.KeepOrSkip(
                skip: answer.skip,
                reason: answer.reason.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        } catch {
            return nil
        }
    }

    static func judge(_ image: CGImage, theme: ThemeCard) async -> ThemeModel.Verdict? {
        var rules: [String] = []
        if !theme.tags.isEmpty { rules.append("about: \(theme.tags.joined(separator: ", "))") }
        switch theme.people {
        case .any: break
        case .none: rules.append("no people in the photo")
        case .only: rules.append("people in the photo")
        }
        switch theme.color {
        case .any: break
        case .color: rules.append("in color")
        case .blackAndWhite: rules.append("black and white")
        }
        let session = LanguageModelSession(instructions: instructions)
        do {
            let response = try await session.respond(
                generating: GeneratedVerdict.self,
                options: GenerationOptions(samplingMode: .greedy)
            ) {
                "The theme is \"\(theme.name)\" (\(rules.joined(separator: "; "))). Does this photo fit it?"
                Attachment(image)
            }
            let verdict = response.content
            return ThemeModel.Verdict(
                fits: verdict.fits,
                score: Double(min(max(verdict.score, 0), 100)) / 100,
                reason: verdict.reason.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        } catch {
            return nil
        }
    }
}
#endif
