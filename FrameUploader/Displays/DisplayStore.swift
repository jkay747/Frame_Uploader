import Foundation
import CoreGraphics
import os

/// Which way a frame hangs.
enum FrameOrientation: String, Codable, CaseIterable, Identifiable, Sendable {
    case landscape
    /// Hung upright, turned a quarter clockwise from landscape.
    case portraitClockwise
    /// Hung upright, turned a quarter anticlockwise from landscape.
    case portraitAnticlockwise

    var id: String { rawValue }

    var label: String {
        switch self {
        case .landscape: return "Landscape"
        case .portraitClockwise: return "Portrait (turned right)"
        case .portraitAnticlockwise: return "Portrait (turned left)"
        }
    }

    var isPortrait: Bool { self != .landscape }
}

/// Screen sizes for frames reached by email or a memory card.
enum FrameSizePreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case skylight
    case frameo
    case pexar2K
    case fullHD
    case uhd4K
    case keepShape

    var id: String { rawValue }

    var label: String {
        switch self {
        case .skylight: return "Skylight Frame 2 (1920 × 1200)"
        case .frameo: return "Frameo 10.1\" (1280 × 800)"
        case .pexar2K: return "Pexar 11\" 2K (2000 × 1200)"
        case .fullHD: return "Full HD (1920 × 1080)"
        case .uhd4K: return "4K TV, e.g. TCL by USB (3840 × 2160)"
        case .keepShape: return "Keep each photo's shape"
        }
    }

    /// Landscape size; nil keeps each photo's own shape.
    var landscapeSize: CGSize? {
        switch self {
        case .skylight: return CGSize(width: 1920, height: 1200)
        case .frameo: return CGSize(width: 1280, height: 800)
        case .pexar2K: return CGSize(width: 2000, height: 1200)
        case .fullHD: return CGSize(width: 1920, height: 1080)
        case .uhd4K: return CGSize(width: 3840, height: 2160)
        case .keepShape: return nil
        }
    }

    func spec(orientation: FrameOrientation) -> RenderSpec {
        guard let size = landscapeSize else { return .keepShape }
        let shaped = orientation.isPortrait ? CGSize(width: size.height, height: size.width) : size
        return RenderSpec(size: shaped, format: .jpeg(quality: 0.88), maxBytes: 2_500_000)
    }
}

/// One saved display and its settings. Fields that don't apply to its kind stay at their defaults.
struct SavedDisplay: Codable, Identifiable, Hashable {
    var id = UUID()
    var kind: DisplayKind
    var name: String
    var orientation: FrameOrientation? = .landscape

    // Fraimic
    var host: String? = "fraimic.local"
    /// Minutes between pictures; 0 leaves the picture until the next send.
    var rotationMinutes: Int? = 0
    var shuffle: Bool? = false
    var currentItemID: String?
    var lastChangedAt: Date?

    // Google Photos
    var albumID: String?
    var albumURL: String?

    // Email
    var emailAddress: String? = ""

    // Email and folder
    var sizePreset: FrameSizePreset? = .skylight

    // Folder
    var folderBookmark: Data?
    var folderPath: String?

    /// The Samsung TV whose connected albums, day schedule and Guest mode this frame follows: each
    /// scheduled refresh of that TV sends the same photos here too. Nil: only manual sends.
    var followsTVID: UUID?

    /// Email can't follow a schedule: every send waits for someone to press Send in Mail.
    var canFollowSchedule: Bool { kind != .email }

    var resolvedOrientation: FrameOrientation { orientation ?? .landscape }
    var resolvedHost: String { (host ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    var resolvedPreset: FrameSizePreset { sizePreset ?? .skylight }

    /// How photos are drawn for it.
    var renderSpec: RenderSpec {
        switch kind {
        case .fraimic:
            switch resolvedOrientation {
            case .landscape:
                return RenderSpec(size: CGSize(width: 1600, height: 1200), format: .spectra6(rotation: 0), maxBytes: nil)
            case .portraitClockwise:
                // Upright picture, turned back to the panel's landscape before packing.
                return RenderSpec(size: CGSize(width: 1200, height: 1600), format: .spectra6(rotation: 270), maxBytes: nil)
            case .portraitAnticlockwise:
                return RenderSpec(size: CGSize(width: 1200, height: 1600), format: .spectra6(rotation: 90), maxBytes: nil)
            }
        case .meural:
            // Canvas II screens are 1920 × 1080; the Canvas turns the picture itself when hung upright.
            let size = resolvedOrientation.isPortrait ? CGSize(width: 1080, height: 1920) : CGSize(width: 1920, height: 1080)
            return RenderSpec(size: size, format: .jpeg(quality: 0.9), maxBytes: 3_000_000)
        case .googlePhotosAlbum:
            return .keepShape
        case .email, .folderExport:
            return resolvedPreset.spec(orientation: resolvedOrientation)
        }
    }

    static func new(_ kind: DisplayKind) -> SavedDisplay {
        var display = SavedDisplay(kind: kind, name: kind.title)
        switch kind {
        case .fraimic: display.name = "Fraimic Canvas"
        case .meural:
            display.name = "Meural Canvas"
            display.host = ""
            display.rotationMinutes = 60
        case .googlePhotosAlbum: display.name = "Frame Uploader"
        case .email: display.name = "Skylight Frame"
        case .folderExport:
            display.name = "Photo Frame Card"
            display.sizePreset = .pexar2K
        }
        return display
    }
}

/// What this app has put on each display, so it can skip repeats and replace earlier sends.
struct DisplaySendRecord: Codable, Hashable {
    var remoteID: String
    /// The photo's bytes, its crop and the display's render settings.
    var fingerprint: String
    var name: String
    var sentAt: Date
}

/// The saved displays (other than Samsung TVs), their send history, and the Fraimic picture rotation.
@MainActor
final class DisplayStore: ObservableObject {
    static let shared = DisplayStore()

    @Published private(set) var displays: [SavedDisplay] = []
    @Published private(set) var sendRecords: [UUID: [DisplaySendRecord]] = [:]
    /// Last thing that happened with each display, for the window.
    @Published var statusLines: [UUID: String] = [:]

    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "displays")
    private let fileURL = AppSupport.directory.appendingPathComponent("displays.json")
    private var rotationTimer: Timer?
    private var rotating: Set<UUID> = []

    private struct Saved: Codable {
        var displays: [SavedDisplay]
        var records: [UUID: [DisplaySendRecord]]
    }

    init() {
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            displays = saved.displays
            sendRecords = saved.records
        }
    }

    func display(_ id: UUID) -> SavedDisplay? { displays.first { $0.id == id } }

    /// Frames that get a TV's scheduled photos too.
    func followers(of tvID: UUID) -> [SavedDisplay] {
        displays.filter { $0.followsTVID == tvID && $0.canFollowSchedule }
    }

    @discardableResult
    func add(_ kind: DisplayKind) -> SavedDisplay {
        var display = SavedDisplay.new(kind)
        let taken = Set(displays.map(\.name))
        var number = 2
        let base = display.name
        while taken.contains(display.name) {
            display.name = "\(base) \(number)"
            number += 1
        }
        displays.append(display)
        save()
        return display
    }

    func update(_ display: SavedDisplay) {
        guard let index = displays.firstIndex(where: { $0.id == display.id }) else { return }
        displays[index] = display
        save()
    }

    /// Changes one display in place, e.g. after Google creates its album.
    func modify(_ id: UUID, _ change: (inout SavedDisplay) -> Void) {
        guard let index = displays.firstIndex(where: { $0.id == id }) else { return }
        change(&displays[index])
        save()
    }

    func remove(_ id: UUID) {
        displays.removeAll { $0.id == id }
        sendRecords[id] = nil
        statusLines[id] = nil
        try? FileManager.default.removeItem(at: FraimicLibrary.directory(for: id))
        save()
    }

    // MARK: - Send history

    func records(for id: UUID) -> [DisplaySendRecord] { sendRecords[id] ?? [] }

    func record(for id: UUID, fingerprint: String) -> DisplaySendRecord? {
        sendRecords[id]?.first { $0.fingerprint == fingerprint }
    }

    func addRecords(_ new: [DisplaySendRecord], for id: UUID) {
        sendRecords[id, default: []].append(contentsOf: new)
        save()
    }

    func removeRecords(remoteIDs: Set<String>, for id: UUID) {
        sendRecords[id]?.removeAll { remoteIDs.contains($0.remoteID) }
        save()
    }

    /// Forgets records whose photos are no longer on the display (deleted there by hand).
    func prune(_ id: UUID, keeping remoteIDs: Set<String>) {
        guard let before = sendRecords[id] else { return }
        let after = before.filter { remoteIDs.contains($0.remoteID) }
        if after.count != before.count {
            sendRecords[id] = after
            save()
        }
    }

    // MARK: - Making targets

    func makeTarget(for display: SavedDisplay) -> DisplayTarget {
        switch display.kind {
        case .fraimic: return FraimicTarget(display: display)
        case .meural: return MeuralTarget(display: display)
        case .googlePhotosAlbum: return GooglePhotosAlbumTarget(display: display, store: self)
        case .email: return EmailTarget(display: display)
        case .folderExport: return FolderExportTarget(display: display)
        }
    }

    // MARK: - Fraimic rotation

    /// Checks once a minute whether a Fraimic or Meural is due a new picture. A sleeping frame (Wi-Fi off)
    /// is simply tried again next minute, so the change lands as soon as it wakes.
    func startRotation() {
        guard rotationTimer == nil else { return }
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.rotateDueDisplays() }
        }
        RunLoop.main.add(timer, forMode: .common)
        rotationTimer = timer
    }

    func rotateDueDisplays() {
        let now = Date()
        for display in displays where display.kind.showsOneImage {
            let minutes = display.rotationMinutes ?? 0
            guard minutes > 0, !rotating.contains(display.id) else { continue }
            let last = display.lastChangedAt ?? .distantPast
            guard now.timeIntervalSince(last) >= Double(minutes) * 60 else { continue }
            Task { await showNext(on: display.id) }
        }
    }

    /// Puts the next picture from the Fraimic's rotation on screen.
    @discardableResult
    func showNext(on id: UUID) async -> Bool {
        guard let display = self.display(id), !rotating.contains(id) else { return false }
        let items = FraimicLibrary.itemIDs(for: id, records: records(for: id))
        guard !items.isEmpty else {
            statusLines[id] = "No pictures to show yet. Send some photos first."
            return false
        }
        let next: String
        if display.shuffle ?? false, items.count > 1 {
            next = items.filter { $0 != display.currentItemID }.randomElement() ?? items[0]
        } else if let current = display.currentItemID, let index = items.firstIndex(of: current) {
            next = items[(index + 1) % items.count]
        } else {
            next = items[0]
        }
        return await show(next, on: id)
    }

    @discardableResult
    func show(_ itemID: String, on id: UUID) async -> Bool {
        guard let display = self.display(id) else { return false }
        rotating.insert(id)
        defer { rotating.remove(id) }
        let target = makeTarget(for: display)
        statusLines[id] = "Sending a picture to \(display.name)…"
        do {
            try await target.show(itemID)
            modify(id) {
                $0.currentItemID = itemID
                $0.lastChangedAt = Date()
            }
            let name = records(for: id).first { $0.remoteID == itemID }?.name ?? "a picture"
            let drawing = display.kind == .fraimic ? "; it takes about 30 seconds to draw" : ""
            statusLines[id] = "Showing \(name) (sent \(Date().formatted(date: .omitted, time: .shortened))\(drawing))."
            return true
        } catch {
            log.error("Showing a picture failed: \(error.localizedDescription, privacy: .public)")
            statusLines[id] = "Couldn't reach \(display.name): \(error.localizedDescription) It will try again in a minute if rotation is on."
            return false
        }
    }

    private func save() {
        do {
            let data = try JSONEncoder().encode(Saved(displays: displays, records: sendRecords))
            try data.write(to: fileURL, options: .atomic)
        } catch {
            log.error("Couldn't save displays: \(error.localizedDescription, privacy: .public)")
        }
    }
}
