import CoreGraphics
import Foundation

/// Scores library photos against a Smart Folder's theme. Pure computation: call off the main thread.
///
/// A two-stage funnel: Vision fingerprints and labels rank the whole index cheaply, then (when Apple
/// Intelligence is available) the on-device model looks at the shortlist and says whether each fits.
struct SmartMatcher: Sendable {
    struct Match: Sendable {
        var photo: IndexedPhoto
        var score: Double
        var reason: String
    }

    let theme: ThemeCard
    /// Seed fingerprints, at most `maxSeedPrints` of them spread across the seeds.
    private let seedPrints: [[Float]]
    /// How far apart the seeds are from each other, typically; distances are judged against it.
    private let spread: Float
    /// Each theme tag, with the Vision labels it stands for.
    private let tagLabels: [(tag: String, labels: Set<String>)]

    /// The boring check's forgiveness when the matcher was made (read once, off the main thread is fine).
    private let leniency = BoringPhotoCheck.leniency

    static let maxSeedPrints = 64
    /// The most photos one search sends to the on-device model.
    static let shortlistSize = 300

    init(theme: ThemeCard, seeds: [SmartSeed]) {
        self.theme = theme
        let prints = seeds.map(\.analysis.vector.floats)
        let step = max(1, prints.count / Self.maxSeedPrints)
        seedPrints = stride(from: 0, to: prints.count, by: step).map { prints[$0] }
        spread = Self.typicalDistance(seedPrints)

        // Vision label identifiers seen in the seeds, to tie typed tags to labels.
        let seedLabels = Set(seeds.flatMap { $0.analysis.labels.keys })
        tagLabels = theme.tags.map { tag in
            let words = Self.words(tag)
            let matching = seedLabels.filter { label in
                let labelWords = Self.words(ImageAnalyzer.displayName(label))
                return !words.isDisjoint(with: labelWords)
            }
            // A tag can name a label the seeds didn't show ("snow" in a summer set); match it by name too.
            return (tag, matching.union([tag.lowercased().replacingOccurrences(of: " ", with: "_")]))
        }
    }

    // MARK: - Scoring

    /// The lowest score that counts as a match at the theme's strictness.
    var threshold: Double { 0.35 + 0.35 * theme.strictness }

    /// Ranks `candidates`, best first, keeping those over the threshold, at most `limit`.
    func shortlist(_ candidates: [IndexedPhoto], limit: Int = SmartMatcher.shortlistSize) -> [Match] {
        var matches: [Match] = []
        for photo in candidates {
            guard passesRules(photo) else { continue }
            let score = self.score(photo)
            guard score >= threshold else { continue }
            matches.append(Match(photo: photo, score: score, reason: reason(for: photo)))
        }
        matches.sort { $0.score > $1.score }
        return Array(matches.prefix(limit))
    }

    /// The theme's hard rules: people, color, orientation, and never documents.
    func passesRules(_ photo: IndexedPhoto) -> Bool {
        let analysis = photo.analysis
        if analysis.isDocument { return false }
        switch theme.people {
        case .any: break
        case .none: if analysis.hasPeople { return false }
        case .only: if !analysis.hasPeople { return false }
        }
        switch theme.color {
        case .any: break
        case .color: if analysis.isBlackAndWhite { return false }
        case .blackAndWhite: if !analysis.isBlackAndWhite { return false }
        }
        if theme.landscapeOnly, !photo.isLandscape { return false }
        return true
    }

    /// 0 … 1: how much the photo looks like the seeds, how many theme tags Vision sees in it, and a
    /// small bonus for wide photos, which fill the TV without a blurred border.
    func score(_ photo: IndexedPhoto) -> Double {
        let visual = visualScore(photo.analysis.vector.floats)
        let labels = labelScore(photo.analysis.labels)
        var score = labels.map { 0.65 * visual + 0.35 * $0 } ?? visual
        let aspect = Double(photo.width) / Double(max(photo.height, 1))
        if aspect >= 1.3 { score += 0.04 }
        // The same check as "Suggest skipping boring photos": boring photos sink down the suggestions.
        if BoringPhotoCheck.verdict(for: photo.analysis, leniency: leniency)?.isBoring == true { score -= 0.15 }
        return min(max(score, 0), 1)
    }

    private func visualScore(_ vector: [Float]) -> Double {
        guard !seedPrints.isEmpty else { return 0 }
        // The average distance to the closest few seeds: close to a cluster of seeds beats one stray.
        var distances = seedPrints.map { ImageAnalyzer.distance(vector, $0) }
        distances.sort()
        let nearest = distances.prefix(3)
        let d = nearest.reduce(0, +) / Float(nearest.count)
        // As close as the seeds are to each other, or closer: a strong match. Twice as far: none.
        let near = 0.6 * spread
        let far = 1.8 * spread
        return Double(min(max((far - d) / (far - near), 0), 1))
    }

    /// Nil when the theme has no tags.
    private func labelScore(_ labels: [String: Float]) -> Double? {
        guard !tagLabels.isEmpty else { return nil }
        var total: Double = 0
        for (_, wanted) in tagLabels {
            let best = wanted.compactMap { labels[$0] }.max() ?? 0
            total += Double(min(best / 0.6, 1))
        }
        return total / Double(tagLabels.count)
    }

    /// The tags Vision saw in the photo, plus the rules it meets, e.g. "beach, sunset, no people".
    func reason(for photo: IndexedPhoto) -> String {
        var parts = tagLabels.compactMap { tag, wanted in
            wanted.contains { (photo.analysis.labels[$0] ?? 0) >= 0.2 } ? tag : nil
        }
        if parts.isEmpty {
            parts = Array(photo.analysis.labelWords.prefix(3))
            if !parts.isEmpty { parts.insert(String(localized: "looks like your picks"), at: 0) }
        }
        if theme.people == .none { parts.append(String(localized: "no people")) }
        if theme.color == .blackAndWhite { parts.append(String(localized: "black and white")) }
        return parts.isEmpty ? String(localized: "looks like your picks") : parts.joined(separator: ", ")
    }

    // MARK: - Near-duplicates

    /// Keeps the best of each set of near-identical photos (best first in `matches`). Photos that
    /// look like one in `existing` (already added) are dropped too.
    static func collapseDuplicates(_ matches: [Match], existing: [[Float]], threshold: Float) -> [Match] {
        var kept: [Match] = []
        var keptPrints = existing
        for match in matches {
            let print = match.photo.analysis.vector.floats
            if keptPrints.contains(where: { ImageAnalyzer.distance(print, $0) <= threshold }) { continue }
            kept.append(match)
            keptPrints.append(print)
        }
        return kept
    }

    // MARK: - Helpers

    private static func typicalDistance(_ prints: [[Float]]) -> Float {
        var distances: [Float] = []
        for i in prints.indices {
            for j in prints.indices where j > i {
                distances.append(ImageAnalyzer.distance(prints[i], prints[j]))
            }
        }
        guard !distances.isEmpty else { return 0.6 }
        distances.sort()
        // The median, kept in a sensible range so one odd seed set doesn't make everything match.
        return min(max(distances[distances.count / 2], 0.3), 1.2)
    }

    private static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 })
    }

    // MARK: - Themes from seeds

    /// Labels most seeds share, strongest first: the starting tags when the on-device model isn't there.
    static func commonLabels(of seeds: [SmartSeed], limit: Int = 8) -> [String] {
        var counts: [String: Int] = [:]
        var strength: [String: Float] = [:]
        for seed in seeds {
            for (label, confidence) in seed.analysis.labels where confidence >= 0.2 {
                counts[label, default: 0] += 1
                strength[label, default: 0] += confidence
            }
        }
        let needed = max(2, Int((Double(seeds.count) * 0.35).rounded(.up)))
        return counts
            .filter { $0.value >= needed && !ImageAnalysis.documentLabels.contains($0.key) }
            .sorted { (strength[$0.key] ?? 0) > (strength[$1.key] ?? 0) }
            .prefix(limit)
            .map { ImageAnalyzer.displayName($0.key) }
    }

    /// A first theme from Vision alone: common labels for tags, and the people, color and
    /// orientation most seeds agree on.
    static func draftTheme(from seeds: [SmartSeed]) -> ThemeCard {
        let tags = commonLabels(of: seeds)
        let total = Double(max(seeds.count, 1))
        let withPeople = Double(seeds.filter { $0.analysis.hasPeople }.count) / total
        let blackAndWhite = Double(seeds.filter { $0.analysis.isBlackAndWhite }.count) / total
        var theme = ThemeCard(name: draftName(tags: tags, blackAndWhite: blackAndWhite >= 0.8), tags: Array(tags.prefix(6)))
        if withPeople <= 0.1 { theme.people = .none } else if withPeople >= 0.9 { theme.people = .only }
        if blackAndWhite >= 0.8 { theme.color = .blackAndWhite }
        return theme
    }

    private static func draftName(tags: [String], blackAndWhite: Bool) -> String {
        guard !tags.isEmpty else { return blackAndWhite ? String(localized: "Black-and-white favorites") : String(localized: "Photos like my favorites") }
        let words = tags.prefix(3).map { $0.capitalized }
        let list: String
        switch words.count {
        case 1: list = words[0]
        case 2: list = String(localized: "\(words[0]) and \(words[1])")
        default: list = String(localized: "\(words[0]), \(words[1]) and \(words[2])")
        }
        return blackAndWhite ? String(localized: "\(list) in black and white") : list
    }
}
