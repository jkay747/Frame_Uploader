import Foundation

/// Who paints the pictures in the AI Art queue.
enum AIArtProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    /// OpenAI's image API, billed to the user's own OpenAI account (their API key).
    case openAI
    /// Fraimic's own voice-to-art service, using the Fraimic account's AI credits. It takes a voice
    /// recording, the same way the frame's microphone sends one, and returns a finished panel picture.
    case fraimicCredits

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openAI: return String(localized: "OpenAI (your API key)")
        case .fraimicCredits: return String(localized: "Fraimic credits")
        }
    }

    var shortTitle: String {
        switch self {
        case .openAI: return "OpenAI"
        case .fraimicCredits: return "Fraimic"
        }
    }
}

/// A style wrapped around the user's words. Fraimic hears it spoken after the recording.
enum AIArtStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case none
    case oilPainting
    case watercolor
    case impressionist
    case woodblock
    case artDecoPoster
    case midCenturyPoster
    case pencilSketch
    case popArt
    case photograph

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return String(localized: "As I say it")
        case .oilPainting: return String(localized: "Oil painting")
        case .watercolor: return String(localized: "Watercolor")
        case .impressionist: return String(localized: "Impressionist")
        case .woodblock: return String(localized: "Japanese woodblock")
        case .artDecoPoster: return String(localized: "Art deco poster")
        case .midCenturyPoster: return String(localized: "Mid-century travel poster")
        case .pencilSketch: return String(localized: "Pencil sketch")
        case .popArt: return String(localized: "Pop art")
        case .photograph: return String(localized: "Photograph")
        }
    }

    /// The words added after the prompt; empty for `none`.
    var phrase: String {
        switch self {
        case .none: return ""
        case .oilPainting: return String(localized: "as a rich oil painting on canvas with visible brushstrokes")
        case .watercolor: return String(localized: "as a loose watercolor painting on textured paper")
        case .impressionist: return String(localized: "as an impressionist painting in the style of Monet")
        case .woodblock: return String(localized: "as a Japanese ukiyo-e woodblock print in the style of Hokusai")
        case .artDecoPoster: return String(localized: "as an art deco poster with bold geometric shapes")
        case .midCenturyPoster: return String(localized: "as a mid-century modern travel poster with flat colors")
        case .pencilSketch: return String(localized: "as a detailed graphite pencil sketch")
        case .popArt: return String(localized: "as bold pop art in the style of Roy Lichtenstein")
        case .photograph: return String(localized: "as a professional fine-art photograph")
        }
    }

    func apply(to prompt: String) -> String {
        let words = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty else { return words }
        return "\(words), \(phrase)"
    }
}

/// Where AI art goes: a Samsung Frame TV, or a frame from Other Frames.
enum AIArtDestination: Hashable {
    case tv(UUID)
    case frame(UUID)
}

/// What happens when a picture is ready.
enum AIArtDelivery: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Adds it to the frame's pictures; the frame's rotation shows it in turn.
    case addToRotation
    /// Puts it on screen right away (or at the frame's next wake).
    case showNow
    /// Keeps it here until the user sends it.
    case wait

    var id: String { rawValue }

    var title: String {
        switch self {
        case .addToRotation: return String(localized: "Add it to the frame's rotation")
        case .showNow: return String(localized: "Show it on the frame right away")
        case .wait: return String(localized: "Keep it here until I send it")
        }
    }
}

/// One picture in the AI Art queue.
struct AIArtItem: Codable, Identifiable, Hashable {
    enum State: String, Codable {
        case queued, generating, ready, sending, sent, failed
    }

    var id = UUID()
    /// What the user said or typed.
    var prompt: String
    var style: AIArtStyle
    var provider: AIArtProvider
    var state: State = .queued
    /// The frame it's for (Other Frames), or…
    var frameID: UUID?
    /// …the Samsung Frame TV it's for.
    var tvID: UUID?
    /// "portrait" or "landscape", decided when it was queued.
    var portrait: Bool = false
    /// A 16 kHz mono WAV of the user's voice, kept for Fraimic, which works from the recording.
    var hasRecording = false
    /// A PNG from OpenAI, or the Fraimic panel buffer (`.bin`) with a PNG preview made from it.
    var hasImage = false
    var hasPanel = false
    var message: String?
    var createdAt = Date()
    var sentAt: Date?
    /// The frame's own ID for it once sent, so it can be shown again.
    var remoteID: String?
}
