import AppKit
import Foundation
import os

/// Host mode's title card on each Frame TV: a welcome (and Wi-Fi, if the host wants) that's put up on its
/// own with the slideshow off, so it stays on the screen until the guest gets past it. Then it comes off the
/// TV and the Guest slideshow starts. A new stay brings it back (see `HostInfo.titleRound`).
///
/// The TV doesn't tell apps about remote button presses, so while the card is up the app looks once a minute
/// and counts it as dismissed when:
/// - Art Mode is showing something else (the guest pressed OK and moved on, or picked another picture),
/// - Art Mode is off: the guest switched to TV, an input or an app, or turned the TV off and back on (which
///   normally passes through TV mode).
///
/// The TV going quiet on the network doesn't count by itself: a Frame's motion sensor puts it to sleep in an
/// empty house, and the card should still be there when the guests walk in.
///
/// Kept per TV, in its settings store: the card's content ID on the TV, the round it was put up for, what
/// was on it, and the last round the guest dismissed.
@MainActor
final class HostTitleCard: ObservableObject {
    static let shared = HostTitleCard()

    /// What happened last on each TV, for the Host tab.
    @Published private(set) var status: [UUID: String] = [:]

    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "host-title")
    private var checking = false
    /// After a TV can't be reached, it isn't searched for again until then.
    private var retryAt: [UUID: Date] = [:]
    private static let retryDelay: TimeInterval = 5 * 60

    private enum Key {
        static let contentID = "hostTitleContentID"
        static let shownRound = "hostTitleShownRound"
        static let shownContent = "hostTitleShownContent"
        static let dismissedRound = "hostTitleDismissedRound"
    }

    /// The title card belongs on the TVs in the current mode.
    private func wanted(_ info: HostInfo, on tv: FrameTV) -> Bool {
        guard info.titleCardEnabled, Premium.isUnlocked else { return false }
        switch Guests.shared.mode(for: tv) {
        case .guest: return true
        case .party: return info.showInParty
        case .home: return false
        }
    }

    /// The message picked for this TV, at its location.
    private func info(for tv: FrameTV) -> HostInfo { Guests.shared.at(tv).host.message(for: tv).info }

    /// This TV has another message, or another location, than the one a guest dismissed.
    func forgetDismissal(on tv: FrameTV) {
        tv.defaults.removeObject(forKey: Key.dismissedRound)
        // Whatever is up now is replaced at the next check.
        tv.defaults.removeObject(forKey: Key.shownRound)
        tv.defaults.removeObject(forKey: Key.shownContent)
    }

    /// The card is on this TV now.
    func isUp(on tv: FrameTV) -> Bool {
        tv.defaults.string(forKey: Key.contentID) != nil
    }

    /// The card should be on this TV but isn't yet (the TV was asleep or the Mac is elsewhere).
    func isWaiting(on tv: FrameTV) -> Bool {
        isDue(on: tv) && !isUp(on: tv)
    }

    /// The guest got past the card for this stay.
    func wasDismissed(on tv: FrameTV) -> Bool {
        let info = info(for: tv)
        return wanted(info, on: tv) && info.titleRound <= dismissedRound(tv)
    }

    func state(on tv: FrameTV) -> HubMessageStatus.TitleCard {
        guard info(for: tv).titleCardEnabled else { return .off }
        if isUp(on: tv) { return .showing }
        if isWaiting(on: tv) { return .waiting }
        return wasDismissed(on: tv) ? .dismissed : .later
    }

    /// Puts the card up, checks whether the guest got past it, or takes it down, on each of these TVs.
    /// Call when nothing else is talking to the TVs.
    func check(_ tvs: [FrameTV]) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        // An AI agent's answer on the TV isn't the guest moving on; the title card goes back after it.
        for tv in tvs where !tv.host.isEmpty && !AgentDisplay.shared.isShowing(on: tv.id) {
            await check(tv)
        }
    }

    /// After a refresh: the refresh may have turned the slideshow back on, so the card goes back on the screen.
    func repin(_ tv: FrameTV) async {
        guard let contentID = tv.defaults.string(forKey: Key.contentID), isDue(on: tv) else { return }
        do {
            let target = SamsungFrameTarget(tvID: tv.id)
            try await target.connectAtSavedAddress()
            do {
                try await target.setSlideshow(minutes: 0, shuffle: false)
                try await target.show(contentID)
                await target.finish()
            } catch {
                await target.finish()
                throw error
            }
        } catch {
            log.error("Couldn't put the title card back on \(tv.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Internals

    private func isDue(on tv: FrameTV) -> Bool {
        let info = info(for: tv)
        return wanted(info, on: tv) && info.titleRound > dismissedRound(tv)
    }

    private func dismissedRound(_ tv: FrameTV) -> Int {
        (tv.defaults.object(forKey: Key.dismissedRound) as? Int) ?? -1
    }

    private func check(_ tv: FrameTV) async {
        let defaults = tv.defaults
        let info = info(for: tv)
        let contentID = defaults.string(forKey: Key.contentID)
        let due = wanted(info, on: tv) && info.titleRound > dismissedRound(tv)

        if !due {
            // Back to Home mode, turned off, or dismissed: make sure it's off the TV.
            guard let contentID else { return }
            await takeDown(tv, contentID: contentID)
            return
        }

        let card = info.titleCard()
        let content = Self.contentKey(card, style: info.style)
        let isUpForThisRound = contentID != nil && defaults.integer(forKey: Key.shownRound) == info.titleRound
        if let contentID, isUpForThisRound {
            if defaults.string(forKey: Key.shownContent) == content {
                await lookForDismissal(tv, contentID: contentID, round: info.titleRound)
            } else {
                // The host changed the welcome or the Wi-Fi: swap in the new card, still waiting for the guest.
                await putUp(card, content: content, on: tv, replacing: contentID, round: info.titleRound, style: info.style)
            }
        } else {
            await putUp(card, content: content, on: tv, replacing: contentID, round: info.titleRound, style: info.style)
        }
    }

    /// A text that changes when what's drawn on the card does.
    private static func contentKey(_ card: HostCard, style: HostCardStyle) -> String {
        ([style.rawValue, card.title, card.subtitle ?? "", card.qr?.payload ?? "", HostInfo.titleHint] + card.lines)
            .joined(separator: "\u{1F}")
    }

    private func putUp(_ card: HostCard, content: String, on tv: FrameTV, replacing old: String?, round: Int, style: HostCardStyle) async {
        if let at = retryAt[tv.id], Date() < at { return }
        guard let jpeg = Self.jpeg(card, style: style) else {
            log.error("Couldn't draw the title card")
            return
        }
        do {
            let target = SamsungFrameTarget(tvID: tv.id)
            try await target.prepare()
            do {
                let contentID = try await target.send(.jpeg(jpeg), name: String(localized: "Title card"))
                let defaults = tv.defaults
                defaults.set(contentID, forKey: Key.contentID)
                defaults.set(round, forKey: Key.shownRound)
                defaults.set(content, forKey: Key.shownContent)
                try await target.setSlideshow(minutes: 0, shuffle: false)
                try await target.show(contentID)
                if let old, old != contentID { try? await target.remove([old]) }
                await target.finish()
                retryAt[tv.id] = nil
                status[tv.id] = String(localized: "Title card is on the TV, waiting for the guest. Put up \(Date().formatted(date: .omitted, time: .shortened)).")
                log.info("Title card up on \(tv.name, privacy: .public) (\(contentID, privacy: .public))")
            } catch {
                await target.finish()
                throw error
            }
        } catch {
            retryAt[tv.id] = Date().addingTimeInterval(Self.retryDelay)
            status[tv.id] = String(localized: "Couldn't put the title card on the TV: \(error.localizedDescription) Trying again in 5 minutes.")
            log.error("Couldn't put the title card on \(tv.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private func lookForDismissal(_ tv: FrameTV, contentID: String, round: Int) async {
        // A quick look first: an unreachable TV is asleep (or off), and that alone doesn't dismiss the card.
        let target = SamsungFrameTarget(tvID: tv.id)
        guard await target.isReachable() == true else { return }
        var why: String?
        do {
            try await target.connectAtSavedAddress()
        } catch {
            log.error("Couldn't check the title card on \(tv.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return
        }
        if why == nil {
            // Each on its own: older firmware may not answer one of them.
            let artMode = try? await target.artModeIsOn()
            let current = try? await target.currentItemID()
            log.debug("Title card check on \(tv.name, privacy: .public): Art Mode \(String(describing: artMode), privacy: .public), showing \(String(describing: current), privacy: .public)")
            if artMode == false {
                why = String(localized: "the TV left Art Mode")
            } else if let current, current != contentID {
                why = String(localized: "the guest moved on from it")
            }
        }
        if let why {
            await dismiss(tv, contentID: contentID, round: round, why: why, using: target)
        }
        await target.finish()
    }

    /// The guest got past the card: it comes off and the slideshow starts.
    private func dismiss(_ tv: FrameTV, contentID: String, round: Int, why: String, using target: SamsungFrameTarget) async {
        let defaults = tv.defaults
        defaults.set(round, forKey: Key.dismissedRound)
        try? await target.remove([contentID])
        clear(tv)
        let minutes = UploadOptions.current(for: tv).slideshowMinutes
        try? await target.setSlideshow(minutes: minutes, shuffle: true)
        status[tv.id] = String(localized: "Guest dismissed the title card at \(Date().formatted(date: .omitted, time: .shortened)) (\(why)). The slideshow is playing.")
        log.info("Title card dismissed on \(tv.name, privacy: .public): \(why, privacy: .public)")
    }

    /// Takes the card off a TV that shouldn't have it any more. Whatever refresh changed the mode starts the slideshow.
    private func takeDown(_ tv: FrameTV, contentID: String) async {
        do {
            let target = SamsungFrameTarget(tvID: tv.id)
            try await target.connectAtSavedAddress()
            try? await target.remove([contentID])
            await target.finish()
            clear(tv)
            status[tv.id] = nil
        } catch {
            // Asleep: try again at the next check.
            log.info("Couldn't take the title card off \(tv.name, privacy: .public) yet: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func clear(_ tv: FrameTV) {
        let defaults = tv.defaults
        defaults.removeObject(forKey: Key.contentID)
        defaults.removeObject(forKey: Key.shownRound)
        defaults.removeObject(forKey: Key.shownContent)
    }

    private static func jpeg(_ card: HostCard, style: HostCardStyle) -> Data? {
        guard let image = HostCardRenderer.render(card, style: style, footer: HostInfo.titleHint) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.9])
    }
}
