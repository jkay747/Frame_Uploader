import AppKit
import Foundation
import os

/// Puts an answer card on a Frame TV or another frame for a few minutes, then takes it off and brings back
/// what was there. Cards never join a slideshow or rotation.
///
/// What's up is saved, so a card left on a frame when the app quit comes off the next time it runs.
@MainActor
final class AgentDisplay: ObservableObject {
    static let shared = AgentDisplay()

    private struct Shown: Codable {
        var isTV: Bool
        /// The card's ID on the device.
        var itemID: String
        /// What was on screen before the first card.
        var previous: String?
        var until: Date
    }

    /// By TV or frame ID.
    @Published private var shown: [UUID: Shown] = [:] {
        didSet { save() }
    }

    weak var coordinator: UploadCoordinator?

    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "agent-display")
    private static let savedKey = "agentCardsShown"
    private var working: Set<UUID> = []
    private var retryAt: [UUID: Date] = [:]
    private var loop: Task<Void, Never>?

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.savedKey),
           let saved = try? JSONDecoder().decode([UUID: Shown].self, from: data) {
            shown = saved
        }
    }

    var hasCardUp: Bool { !shown.isEmpty }

    /// Host mode's title card leaves a TV alone while an answer is on it.
    func isShowing(on tvID: UUID) -> Bool { shown[tvID] != nil || working.contains(tvID) }

    func start(coordinator: UploadCoordinator) {
        self.coordinator = coordinator
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.takeDownDue()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    /// Draws the card for this destination and shows it for `minutes`.
    func show(_ card: AgentCard, style: HostCardStyle, on destination: AIArtDestination, minutes: Int) async throws {
        let id = Self.id(of: destination)
        while working.contains(id) {
            try await Task.sleep(for: .milliseconds(300))
        }
        working.insert(id)
        defer { working.remove(id) }
        let until = Date().addingTimeInterval(Double(minutes) * 60)
        switch destination {
        case .tv: try await showOnTV(id, card: card, style: style, until: until)
        case .frame: try await showOnFrame(id, card: card, style: style, until: until)
        }
        retryAt[id] = nil
    }

    /// Takes every card down now.
    func takeDownAll() async {
        for id in shown.keys {
            shown[id]?.until = .distantPast
            retryAt[id] = nil
        }
        await takeDownDue()
    }

    // MARK: - Frame TVs

    private func showOnTV(_ id: UUID, card: AgentCard, style: HostCardStyle, until: Date) async throws {
        guard let tv = TVStore.shared.tv(id) else { throw AgentError.display(String(localized: "The TV for answers was removed. Pick another in the AI Agent window.")) }
        guard let image = card.image(size: CGSize(width: 3840, height: 2160), colors: .init(style)),
              let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.9])
        else {
            throw AgentError.display(String(localized: "Couldn't draw the answer."))
        }
        // The TV takes one upload at a time: let one that's running finish, but not for long.
        for _ in 0..<60 where coordinator?.isBusy == true {
            try await Task.sleep(for: .seconds(1))
        }
        let (client, _) = try await TVLocator.connect(tvID: id)
        do {
            // Don't cut into something being watched.
            if (try? await client.artModeIsOn()) == false {
                throw AgentError.display(String(localized: "\(tv.name) isn't in Art Mode, so the answer is only shown here."))
            }
            let current = try? await client.currentArtworkID()
            let old = shown[id]
            let contentID = try await client.upload(jpeg: jpeg, matteID: "none")
            // Saved before anything else can fail, so the card always comes off again.
            shown[id] = Shown(isTV: true, itemID: contentID, previous: old == nil ? current : old?.previous, until: until)
            try await client.setSlideshow(minutes: 0, shuffle: false)
            try await client.selectImage(contentID: contentID)
            if let old { try? await client.delete(contentIDs: [old.itemID]) }
            await client.disconnect()
        } catch {
            await client.disconnect()
            throw error
        }
    }

    private func takeOffTV(_ id: UUID, _ card: Shown) async throws {
        guard let tv = TVStore.shared.tv(id), !tv.host.isEmpty else { return }
        let client = try await FrameArtClient.connected(to: tv.host, tvID: id)
        do {
            // Someone may have picked another picture since: leave theirs.
            let current = try? await client.currentArtworkID()
            let artMode = try? await client.artModeIsOn()
            if current == nil || current == card.itemID, artMode != false, let previous = card.previous {
                // It may have been deleted meanwhile; the slideshow then picks another.
                try? await client.selectImage(contentID: previous)
            }
            do {
                try await client.delete(contentIDs: [card.itemID])
            } catch FrameTVError.tvError {
                // Already deleted, on the TV or in Photos on TV.
            }
            if !HostTitleCard.shared.isUp(on: tv), !MorningScreen.shared.isUp(on: tv) {
                let slideshow = Self.slideshow(for: tv)
                if slideshow.minutes > 0 { try? await client.setSlideshow(minutes: slideshow.minutes, shuffle: slideshow.shuffle) }
            }
            await client.disconnect()
        } catch {
            await client.disconnect()
            throw error
        }
        if HostTitleCard.shared.isUp(on: tv) { await HostTitleCard.shared.repin(tv) }
    }

    /// The slideshow this TV plays now, by its settings, its albums by day and the mode.
    private static func slideshow(for tv: FrameTV) -> (minutes: Int, shuffle: Bool) {
        let options = UploadOptions.current(for: tv)
        if GuestMode.shared.isOn { return (options.slideshowMinutes, true) }
        let day = DaySchedule.current(tv.defaults)
        if day.enabled { return (options.slideshowMinutes, day.shuffles(on: day.activeWeekday(at: Date()))) }
        return (options.slideshowEnabled ? options.slideshowMinutes : 0, options.slideshowShuffle)
    }

    // MARK: - Other frames

    private func showOnFrame(_ id: UUID, card: AgentCard, style: HostCardStyle, until: Date) async throws {
        let store = DisplayStore.shared
        guard let listed = store.display(id) else { throw AgentError.display(String(localized: "The frame for answers was removed. Pick another in the AI Agent window.")) }
        guard listed.kind.showsOneImage else { throw AgentError.display(String(localized: "\(listed.name) can't show an answer and then take it down. Pick a Frame TV, Fraimic, Meural or web feed.")) }
        let frame = listed.kind == .fraimic ? (await store.refreshFraimicModel(id) ?? listed) : listed
        let target = store.makeTarget(for: frame)
        let spec = target.renderSpec
        let colors: AgentCard.Colors = frame.kind == .fraimic ? .eInk : .init(style)
        guard let image = card.image(size: spec.size, colors: colors) else { throw AgentError.display(String(localized: "Couldn't draw the answer.")) }
        let png = try PhotoProcessor.shared.pngData(image)
        let rendered = try await Task.detached(priority: .userInitiated) {
            try PhotoProcessor.shared.makeImage(from: png, spec: spec)
        }.value
        try await target.prepare()
        let itemID = try await target.send(rendered, name: String(localized: "Answer"))
        let old = shown[id]
        let previous = old == nil ? frame.currentItemID : old?.previous
        guard await store.show(itemID, on: id) else {
            // An answer that turns up hours later, when the frame wakes, is no use.
            store.modify(id) { if $0.pendingItemID == itemID { $0.pendingItemID = nil } }
            try? await target.remove([itemID])
            throw AgentError.display(frame.kind == .fraimic
                ? String(localized: "\(frame.name) is asleep, so the answer is only shown here. Tap the frame to wake it, then ask again.")
                : String(localized: "Couldn't reach \(frame.name), so the answer is only shown here."))
        }
        shown[id] = Shown(isTV: false, itemID: itemID, previous: previous, until: until)
        if let old { try? await target.remove([old.itemID]) }
        await target.finish()
    }

    private func takeOffFrame(_ id: UUID, _ card: Shown) async {
        let store = DisplayStore.shared
        guard let frame = store.display(id) else { return }
        let target = store.makeTarget(for: frame)
        // If the rotation has moved on already, there's nothing to bring back.
        if frame.currentItemID == card.itemID {
            var back = false
            if let previous = card.previous {
                back = await store.show(previous, on: id)
                // A Fraimic that fell asleep gets it when it wakes.
                if store.display(id)?.pendingItemID == previous { back = true }
            }
            if !back { _ = await store.showNext(on: id) }
        }
        try? await target.remove([card.itemID])
    }

    // MARK: - Taking cards down

    private func takeDownDue() async {
        let now = Date()
        for (id, card) in shown where card.until <= now && (retryAt[id] ?? .distantPast) <= now && !working.contains(id) {
            if card.isTV, coordinator?.isBusy == true { continue }
            working.insert(id)
            defer { working.remove(id) }
            if card.isTV {
                do {
                    try await takeOffTV(id, card)
                } catch {
                    // Asleep or off: try again later.
                    retryAt[id] = Date().addingTimeInterval(2 * 60)
                    log.info("Couldn't take an answer off the TV yet: \(error.localizedDescription, privacy: .public)")
                    continue
                }
            } else {
                await takeOffFrame(id, card)
            }
            shown[id] = nil
        }
    }

    private static func id(of destination: AIArtDestination) -> UUID {
        switch destination {
        case .tv(let id), .frame(let id): return id
        }
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(shown), forKey: Self.savedKey)
    }
}
