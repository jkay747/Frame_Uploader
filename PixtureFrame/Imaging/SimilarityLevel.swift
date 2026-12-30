import Foundation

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
