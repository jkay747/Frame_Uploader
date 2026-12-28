import CoreGraphics
import Foundation

/// Every kind of display the app can send photos to.
///
/// Each is reached through a `DisplayTarget`, which only promises what that kind can really do; the
/// window hides what a target's `capabilities` lack. Samsung Frame TVs (`SamsungFrameTarget`) are saved
/// in `TVStore`, with their locations, connected albums and day schedules; the others in `DisplayStore`.
enum DisplayKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case samsungFrame
    case fraimic
    case meural
    case googlePhotosAlbum
    case email
    case folderExport
    case webFeed

    /// The kinds the "Other Frames" window adds and `DisplayStore` keeps.
    static let otherFrames = allCases.filter { $0 != .samsungFrame }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .samsungFrame: return "Samsung Frame TV"
        case .fraimic: return "Fraimic E Ink Canvas"
        case .meural: return "NETGEAR Meural Canvas"
        case .googlePhotosAlbum: return String(localized: "Google Photos Album")
        case .email: return String(localized: "Email to a Frame")
        case .folderExport: return String(localized: "Folder, USB Drive or SD Card")
        case .webFeed: return String(localized: "Web Feed Link")
        }
    }

    var systemImage: String {
        switch self {
        case .samsungFrame: return "tv"
        case .fraimic: return "photo.artframe"
        case .meural: return "rectangle.inset.filled"
        case .googlePhotosAlbum: return "photo.on.rectangle"
        case .email: return "envelope"
        case .folderExport: return "externaldrive"
        case .webFeed: return "link"
        }
    }

    /// One line for the "Add a Frame" list: which frames this reaches.
    /// Shows one picture at a time, chosen and rotated by this Mac.
    var showsOneImage: Bool { self == .fraimic || self == .meural || self == .webFeed }

    var reaches: String {
        switch self {
        case .samsungFrame: return "" // Added in Manage TVs, so it's never in that list.
        case .fraimic: return String(localized: "Sends straight to a Fraimic 13.3\" or 31.5\" canvas on this network.")
        case .meural: return String(localized: "Sends straight to a Meural Canvas on this network, no NETGEAR sign-in.")
        case .googlePhotosAlbum: return String(localized: "Aura frames (Auto-Add), Google TV ambient mode (TCL and others), Nest Hub.")
        case .email: return String(localized: "Skylight and other frames with their own email address.")
        case .folderExport: return String(localized: "Pexar and other Frameo frames, TCL USB, any frame that reads a card or drive.")
        case .webFeed: return String(localized: "TRMNL, DAKboard, Home Assistant, and browsers on an Echo Show, Fire TV, iPad or Raspberry Pi.")
        }
    }
}

/// What a target can do, so the window only offers what will work.
struct DisplayCapabilities: OptionSet, Sendable {
    let rawValue: Int

    /// It can say which photos this app put on it.
    static let list = DisplayCapabilities(rawValue: 1 << 0)
    /// It can remove photos this app put on it.
    static let delete = DisplayCapabilities(rawValue: 1 << 1)
    /// It shows one image at a time, and this Mac decides which (Fraimic).
    static let showsOneImage = DisplayCapabilities(rawValue: 1 << 2)
    /// It can be asked whether it's on and reachable.
    static let liveStatus = DisplayCapabilities(rawValue: 1 << 3)
    /// It's reached on the local network, not through the internet.
    static let localNetwork = DisplayCapabilities(rawValue: 1 << 4)
    /// It sleeps with Wi-Fi off and only takes photos while awake.
    static let sleeps = DisplayCapabilities(rawValue: 1 << 5)
    /// The user has to finish each send (e.g. press Send in Mail).
    static let userFinishesSend = DisplayCapabilities(rawValue: 1 << 6)
    /// It draws mats around photos.
    static let mats = DisplayCapabilities(rawValue: 1 << 7)
    /// It plays its photos as a slideshow by itself, without this Mac.
    static let slideshow = DisplayCapabilities(rawValue: 1 << 8)
    /// It can send back small pictures of what's on it.
    static let previews = DisplayCapabilities(rawValue: 1 << 9)
    /// It's also a TV: it says whether it's showing art or being watched.
    static let artMode = DisplayCapabilities(rawValue: 1 << 10)
}

/// How a photo is drawn for one display: its canvas and file format.
struct RenderSpec: Equatable, Sendable {
    enum Format: Hashable, Sendable {
        case jpeg(quality: Double)
        /// The Fraimic 13.3" panel: six E Ink Spectra 6 colours, packed in its own buffer layout.
        /// The picture is turned clockwise by `rotation` degrees (0, 90, 180, 270) to the panel's
        /// native 1600 × 1200 before packing, so a frame hung upright still gets a portrait picture.
        case spectra6(rotation: Int)
    }

    /// The picture as the viewer sees it, in pixels (portrait if the frame hangs upright).
    var size: CGSize
    var format: Format
    /// JPEGs above this are re-encoded at lower quality.
    var maxBytes: Int?

    var isPortrait: Bool { size.height > size.width }

    /// Short text for the window, e.g. "1600 × 1200, 6-colour E Ink".
    var summary: String {
        if keepsShape { return String(localized: "Each photo's own shape, up to 3840 pixels") }
        let pixels = "\(Int(size.width)) × \(Int(size.height))"
        switch format {
        case .jpeg: return String(localized: "\(pixels) JPEG")
        case .spectra6: return String(localized: "\(pixels), 6-colour E Ink")
        }
    }

    /// Stable text for the upload log, so a change of size counts as a different picture.
    var key: String {
        switch format {
        case .jpeg(let quality): return "\(Int(size.width))x\(Int(size.height))-jpeg\(Int(quality * 100))"
        case .spectra6(let rotation): return "\(Int(size.width))x\(Int(size.height))-spectra6-r\(rotation)"
        }
    }

    /// Keeps each photo's own shape, up to 3840 pixels on its long side, for services such as Google
    /// Photos whose frames crop for themselves. `size` is zero.
    static let keepShape = RenderSpec(size: .zero, format: .jpeg(quality: PhotoProcessor.jpegQuality), maxBytes: 6_000_000)

    var keepsShape: Bool { size == .zero }

    /// The Frame TV's own 4K screen.
    static let samsungFrame = RenderSpec(
        size: PhotoProcessor.tvSize,
        format: .jpeg(quality: PhotoProcessor.jpegQuality),
        maxBytes: PhotoProcessor.jpegByteBudget
    )
}

/// A photo drawn for one display.
struct RenderedImage: Sendable {
    /// What is sent: a JPEG, or a Fraimic panel buffer.
    var payload: Data
    /// A PNG or JPEG of what the frame will show, for previews and for folder/email targets.
    var viewable: Data
    var fileExtension: String
    var mode: FitMode

    /// A JPEG that's already the display's size, such as a card the app drew itself.
    static func jpeg(_ data: Data, mode: FitMode = .smartCrop) -> RenderedImage {
        RenderedImage(payload: data, viewable: data, fileExtension: "jpg", mode: mode)
    }
}

/// Something on a display that this app put there.
struct RemoteItem: Hashable, Sendable {
    var id: String
    var name: String
}

enum DisplayError: LocalizedError {
    case unsupported(String)
    case notSetUp(String)
    case unreachable(String)
    case http(Int, String)
    case badResponse(String)
    case signInNeeded
    case cancelled

    var errorDescription: String? {
        switch self {
        case .unsupported(let what): return String(localized: "This frame can't \(what).")
        case .notSetUp(let what): return what
        case .unreachable(let what): return what
        case .http(let code, let what): return String(localized: "\(what) answered with error \(code).")
        case .badResponse(let what): return String(localized: "Unexpected answer from \(what).")
        case .signInNeeded: return String(localized: "Sign in to Google first, in the Frames window.")
        case .cancelled: return String(localized: "Cancelled.")
        }
    }
}

/// One display the app sends photos to.
///
/// `send` puts one photo on the display. Batches go through `sendBatch`, which targets that work
/// better in groups (email, Google's batch create) override; the default sends one at a time.
protocol DisplayTarget: AnyObject {
    var id: UUID { get }
    var kind: DisplayKind { get }
    var name: String { get }
    var capabilities: DisplayCapabilities { get }
    var renderSpec: RenderSpec { get }

    /// Checks the display can be reached and is set up. Throws with a reason the user can act on.
    func prepare() async throws
    /// Sends one photo; returns what identifies it on the display.
    func send(_ image: RenderedImage, name: String) async throws -> String
    /// Sends several photos at once; returns one ID per photo, in order.
    func sendBatch(_ images: [(image: RenderedImage, name: String)]) async throws -> [String]
    func remove(_ ids: [String]) async throws
    func list() async throws -> [RemoteItem]
    /// Puts a photo already sent (by its ID) on screen, on displays that let this Mac choose.
    func show(_ id: String) async throws
    /// Whether it answers right now. Nil when the display can't tell.
    func isReachable() async -> Bool?
    /// Called once after a batch, e.g. to close a connection.
    func finish() async
}

extension DisplayTarget {
    func sendBatch(_ images: [(image: RenderedImage, name: String)]) async throws -> [String] {
        var ids: [String] = []
        for entry in images {
            try Task.checkCancellation()
            ids.append(try await send(entry.image, name: entry.name))
        }
        return ids
    }

    func remove(_ ids: [String]) async throws {
        throw DisplayError.unsupported(String(localized: "remove photos"))
    }

    func list() async throws -> [RemoteItem] {
        throw DisplayError.unsupported(String(localized: "list its photos"))
    }

    func show(_ id: String) async throws {
        throw DisplayError.unsupported(String(localized: "change the photo on screen"))
    }

    func isReachable() async -> Bool? { nil }

    func finish() async {}
}

/// A file-system-safe version of a photo's name.
enum DisplayFileName {
    static func make(_ name: String, index: Int, ext: String) -> String {
        let base = (name as NSString).deletingPathExtension
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let cleaned = String(base.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
            .trimmingCharacters(in: .whitespaces)
        let stem = cleaned.isEmpty ? "Photo" : String(cleaned.prefix(60))
        return String(format: "%04d %@.%@", index, stem, ext)
    }
}
