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
        case .landscape: return String(localized: "Landscape")
        case .portraitClockwise: return String(localized: "Portrait (turned right)")
        case .portraitAnticlockwise: return String(localized: "Portrait (turned left)")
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
        case .uhd4K: return String(localized: "4K TV, e.g. TCL by USB (3840 × 2160)")
        case .keepShape: return String(localized: "Keep each photo's shape")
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

/// The two Fraimic canvases. Their panels take different pictures and buffer layouts.
enum FraimicModel: String, Codable, CaseIterable, Identifiable, Sendable {
    case standard
    case large

    var id: String { rawValue }

    var label: String {
        switch self {
        case .standard: return "13.3\" Canvas"
        case .large: return "31.5\" Canvas"
        }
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
    /// Which canvas: nil is the 13.3". Read from the frame when it's found or checked.
    var fraimicModel: FraimicModel?
    /// A picture that couldn't be shown because the frame was asleep; it goes as soon as the frame answers.
    var pendingItemID: String?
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

    // Web feed: the random part of its public link.
    var feedID: String?

    /// The Samsung TV whose connected albums, day schedule and Guest mode this frame follows: each
    /// scheduled refresh of that TV sends the same photos here too. Nil: only manual sends.
    var followsTVID: UUID?

    /// Email can't follow a schedule: every send waits for someone to press Send in Mail.
    var canFollowSchedule: Bool { kind != .email }

    /// What the photos actually go to, for lists where the name alone could be mistaken for the app:
    /// a Google Photos display is named after its album, e.g. "Frame Uploader" from before the rename.
    var destinationLabel: String {
        switch kind {
        case .googlePhotosAlbum: return String(localized: "Google Photos album “\(name)”")
        default: return name
        }
    }

    var resolvedOrientation: FrameOrientation { orientation ?? .landscape }
    var resolvedHost: String { (host ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    var resolvedPreset: FrameSizePreset { sizePreset ?? .skylight }

    /// Shows pictures in six ink colors (Fraimic).
    var isEInk: Bool {
        if case .spectra6 = renderSpec.format { return true }
        return false
    }

    /// How photos are drawn for it.
    var renderSpec: RenderSpec {
        switch kind {
        case .fraimic where fraimicModel == .large:
            // The 31.5" panel is natively portrait (1440 × 2560): "turned right" hangs it the native
            // way up, "turned left" upside down, and landscape is a quarter turn back to native.
            switch resolvedOrientation {
            case .landscape:
                return RenderSpec(size: CGSize(width: 2560, height: 1440), format: .spectra6(rotation: 90), maxBytes: nil)
            case .portraitClockwise:
                return RenderSpec(size: CGSize(width: 1440, height: 2560), format: .spectra6(rotation: 0), maxBytes: nil)
            case .portraitAnticlockwise:
                return RenderSpec(size: CGSize(width: 1440, height: 2560), format: .spectra6(rotation: 180), maxBytes: nil)
            }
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
        case .samsungFrame:
            return .samsungFrame
        case .googlePhotosAlbum:
            return .keepShape
        case .email, .folderExport, .webFeed:
            return resolvedPreset.spec(orientation: resolvedOrientation)
        }
    }

    static func new(_ kind: DisplayKind) -> SavedDisplay {
        var display = SavedDisplay(kind: kind, name: kind.title)
        switch kind {
        case .samsungFrame: display.name = FrameTV.placeholderName
        case .fraimic: display.name = "Fraimic Canvas"
        case .meural:
            display.name = "Meural Canvas"
            display.host = ""
            display.rotationMinutes = 60
        case .googlePhotosAlbum: display.name = "PixtureFrame"
        case .email: display.name = "Skylight Frame"
        case .folderExport:
            display.name = "Photo Frame Card"
            display.sizePreset = .pexar2K
        case .webFeed:
            display.name = "Web Feed"
            display.sizePreset = .fullHD
            display.rotationMinutes = 60
            display.feedID = WebFeedID.make()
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
    /// The frame the main window is working with instead of the selected TV (nil = the TV).
    @Published private(set) var activeFrameID: UUID?
    private static let activeFrameKey = "activeFrameID"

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
        if let raw = UserDefaults.standard.string(forKey: Self.activeFrameKey),
           let id = UUID(uuidString: raw), displays.contains(where: { $0.id == id }) {
            activeFrameID = id
        }
    }

    /// The frame the main window sends to, if one is chosen in the toolbar menu instead of a TV.
    var activeFrame: SavedDisplay? { activeFrameID.flatMap { self.display($0) } }

    /// Points the main window at this frame (nil goes back to the selected TV).
    func selectFrame(_ id: UUID?) {
        let id = id.flatMap { self.display($0) == nil ? nil : $0 }
        guard id != activeFrameID else { return }
        activeFrameID = id
        if let id {
            UserDefaults.standard.set(id.uuidString, forKey: Self.activeFrameKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.activeFrameKey)
        }
    }

    func display(_ id: UUID) -> SavedDisplay? { displays.first { $0.id == id } }

    /// Frames that get a TV's scheduled photos too.
    func followers(of tvID: UUID) -> [SavedDisplay] {
        displays.filter { $0.followsTVID == tvID && $0.canFollowSchedule }
    }

    @discardableResult
    func add(_ kind: DisplayKind, named name: String? = nil, configure: (inout SavedDisplay) -> Void = { _ in }) -> SavedDisplay {
        var display = SavedDisplay.new(kind)
        if let name, !name.isEmpty { display.name = name }
        configure(&display)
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
        let modelChanged = displays[index].fraimicModel != display.fraimicModel
        displays[index] = display
        save()
        if modelChanged { dropOtherPanelPictures(display.id) }
    }

    /// Pictures made for the other Fraimic canvas can't be shown on this one: forget them, so they're
    /// redrawn at the next send instead of failing in the rotation.
    func dropOtherPanelPictures(_ id: UUID) {
        guard let display = self.display(id), display.kind == .fraimic else { return }
        let wanted = display.fraimicModel == .large ? Spectra6.largeBufferSize : Spectra6.standardBufferSize
        let stale = records(for: id).map(\.remoteID).filter { item in
            let url = FraimicLibrary.bufferURL(for: id, item: item)
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
            return size != nil && size != wanted
        }
        guard !stale.isEmpty else { return }
        for item in stale {
            try? FileManager.default.removeItem(at: FraimicLibrary.bufferURL(for: id, item: item))
            try? FileManager.default.removeItem(at: FraimicLibrary.previewURL(for: id, item: item))
        }
        removeRecords(remoteIDs: Set(stale), for: id)
        modify(id) {
            if let current = $0.currentItemID, stale.contains(current) { $0.currentItemID = nil }
            if let pending = $0.pendingItemID, stale.contains(pending) { $0.pendingItemID = nil }
        }
        log.info("Dropped \(stale.count) Fraimic picture(s) made for the other canvas")
    }

    /// Changes one display in place, e.g. after Google creates its album.
    func modify(_ id: UUID, _ change: (inout SavedDisplay) -> Void) {
        guard let index = displays.firstIndex(where: { $0.id == id }) else { return }
        change(&displays[index])
        save()
    }

    func remove(_ id: UUID) {
        if activeFrameID == id { selectFrame(nil) }
        displays.removeAll { $0.id == id }
        sendRecords[id] = nil
        statusLines[id] = nil
        try? FileManager.default.removeItem(at: FraimicLibrary.directory(for: id))
        save()
    }

    /// Whether removing this display would leave pictures at a public link.
    func mayHavePicturesOnline(_ id: UUID) -> Bool {
        guard let display = self.display(id), display.kind == .webFeed else { return false }
        return !records(for: id).isEmpty || display.lastChangedAt != nil
    }

    /// Takes a web feed's pictures off the web, then removes it here. If they can't be taken off, it stays in the
    /// list so it can be tried again: once it's gone from here, nothing in the app could delete them.
    func removeWebFeed(_ id: UUID) async throws {
        while rotating.contains(id) { try await Task.sleep(for: .milliseconds(200)) }
        guard let display = self.display(id) else { return }
        // Keeps the rotation from putting a picture back meanwhile.
        rotating.insert(id)
        defer { rotating.remove(id) }
        try await WebFeedTarget(display: display).takeOffline(hasPictures: !records(for: id).isEmpty)
        remove(id)
    }

    // MARK: - Send history

    func records(for id: UUID) -> [DisplaySendRecord] { sendRecords[id] ?? [] }

    func record(for id: UUID, fingerprint: String) -> DisplaySendRecord? {
        sendRecords[id]?.first { $0.fingerprint == fingerprint }
    }

    /// `pictures`: what was sent, by remote ID. A small copy of each is kept to show later.
    func addRecords(_ new: [DisplaySendRecord], for id: UUID, pictures: [String: Data] = [:]) {
        sendRecords[id, default: []].append(contentsOf: new)
        save()
        for (item, picture) in pictures {
            SavedPictures.shared.save(picture, to: SavedPictures.frameURL(id, item: item))
        }
    }

    private func removeSavedPictures(_ remoteIDs: Set<String>, for id: UUID) {
        for item in remoteIDs {
            try? FileManager.default.removeItem(at: SavedPictures.frameURL(id, item: item))
        }
        SavedPictures.shared.changed()
    }

    func removeRecords(remoteIDs: Set<String>, for id: UUID) {
        sendRecords[id]?.removeAll { remoteIDs.contains($0.remoteID) }
        save()
        removeSavedPictures(remoteIDs, for: id)
    }

    /// Forgets records whose photos are no longer on the display (deleted there by hand).
    func prune(_ id: UUID, keeping remoteIDs: Set<String>) {
        guard let before = sendRecords[id] else { return }
        let after = before.filter { remoteIDs.contains($0.remoteID) }
        if after.count != before.count {
            sendRecords[id] = after
            save()
            removeSavedPictures(Set(before.map(\.remoteID)).subtracting(remoteIDs), for: id)
        }
    }

    // MARK: - Making targets

    func makeTarget(for display: SavedDisplay) -> DisplayTarget {
        switch display.kind {
        case .samsungFrame: return SamsungFrameTarget(tvID: display.id)
        case .fraimic: return FraimicTarget(display: display)
        case .meural: return MeuralTarget(display: display)
        case .googlePhotosAlbum: return GooglePhotosAlbumTarget(display: display, store: self)
        case .email: return EmailTarget(display: display)
        case .folderExport: return FolderExportTarget(display: display)
        case .webFeed: return WebFeedTarget(display: display)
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
        // A picture that missed a sleeping frame goes as soon as it wakes, whether or not rotation is on.
        for display in displays where display.kind.showsOneImage {
            guard let pending = display.pendingItemID, !rotating.contains(display.id) else { continue }
            Task { await show(pending, on: display.id) }
        }
        for display in displays where display.kind.showsOneImage && display.pendingItemID == nil {
            let minutes = display.rotationMinutes ?? 0
            // The morning screen stays up until its time is over.
            guard minutes > 0, !rotating.contains(display.id), !MorningScreen.shared.holds(display.id) else { continue }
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
            statusLines[id] = String(localized: "No pictures to show yet. Send some photos first.")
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
        statusLines[id] = String(localized: "Sending a picture to \(display.name)…")
        do {
            try await target.show(itemID)
            modify(id) {
                $0.currentItemID = itemID
                $0.lastChangedAt = Date()
                if $0.pendingItemID == itemID { $0.pendingItemID = nil }
            }
            let name = records(for: id).first { $0.remoteID == itemID }?.name ?? String(localized: "a picture")
            let time = Date().formatted(date: .omitted, time: .shortened)
            statusLines[id] = display.kind == .fraimic
                ? String(localized: "Showing \(name) (sent \(time); it takes about 30 seconds to draw).")
                : String(localized: "Showing \(name) (sent \(time)).")
            return true
        } catch {
            log.error("Showing a picture failed: \(error.localizedDescription, privacy: .public)")
            if case DisplayError.unreachable = error, display.kind == .fraimic {
                // Asleep with its Wi-Fi off: keep trying each minute and show it the moment it wakes.
                modify(id) { $0.pendingItemID = itemID }
                statusLines[id] = String(localized: "\(display.name) is asleep. The picture goes as soon as it wakes (tap it, or at its next scheduled wake).")
            } else {
                statusLines[id] = String(localized: "Couldn't reach \(display.name): \(error.localizedDescription) It will try again in a minute if rotation is on.")
            }
            return false
        }
    }

    /// Reads which Fraimic canvas answers at the display's address and saves it, so photos are drawn
    /// for the right panel. Returns the display as it now stands.
    func refreshFraimicModel(_ id: UUID) async -> SavedDisplay? {
        guard let display = self.display(id), display.kind == .fraimic else { return self.display(id) }
        if let model = await FraimicTarget.detectModel(host: display.resolvedHost), model != (display.fraimicModel ?? .standard) {
            modify(id) { $0.fraimicModel = model }
            dropOtherPanelPictures(id)
        }
        return self.display(id)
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

/// A random, unguessable part for a web feed's link (22 letters and digits, about 128 bits).
enum WebFeedID {
    static func make() -> String {
        let letters = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        var generator = SystemRandomNumberGenerator()
        return String((0..<22).map { _ in letters[Int(generator.next(upperBound: UInt64(letters.count)))] })
    }
}
