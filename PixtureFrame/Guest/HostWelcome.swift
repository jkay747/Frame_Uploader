import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import os

/// A place the host recommends: a restaurant, a beach, a coffee shop.
struct LocalTip: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var name = ""
    var note = ""
}

/// How the host's info cards look on the TV.
enum HostCardStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case dark
    case light
    case warm

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dark: return String(localized: "Dark")
        case .light: return String(localized: "Light")
        case .warm: return String(localized: "Warm")
        }
    }

    var background: NSColor {
        switch self {
        case .dark: return NSColor(calibratedWhite: 0.08, alpha: 1)
        case .light: return NSColor(calibratedRed: 0.96, green: 0.95, blue: 0.92, alpha: 1)
        case .warm: return NSColor(calibratedRed: 0.20, green: 0.15, blue: 0.12, alpha: 1)
        }
    }

    var heading: NSColor {
        switch self {
        case .dark: return .white
        case .light: return NSColor(calibratedWhite: 0.1, alpha: 1)
        case .warm: return NSColor(calibratedRed: 0.98, green: 0.94, blue: 0.86, alpha: 1)
        }
    }

    var body: NSColor {
        switch self {
        case .dark: return NSColor(calibratedWhite: 0.82, alpha: 1)
        case .light: return NSColor(calibratedWhite: 0.28, alpha: 1)
        case .warm: return NSColor(calibratedRed: 0.88, green: 0.82, blue: 0.74, alpha: 1)
        }
    }

    var accent: NSColor {
        switch self {
        case .dark: return NSColor(calibratedRed: 0.93, green: 0.76, blue: 0.42, alpha: 1)
        case .light: return NSColor(calibratedRed: 0.72, green: 0.42, blue: 0.22, alpha: 1)
        case .warm: return NSColor(calibratedRed: 0.95, green: 0.66, blue: 0.40, alpha: 1)
        }
    }
}

/// Everything a vacation-rental host puts on the TV for their guests.
struct HostInfo: Codable, Equatable, Sendable {
    /// Put the cards in the Guest showcase.
    var enabled = false
    /// Put them in the party set too, for a host who runs Party mode during a stay or an event.
    var showInParty = false
    var style: HostCardStyle = .dark

    var propertyName = ""
    var hostName = ""
    var guestName = ""
    /// The guest's name is on the welcome card until the end of this day; after that the card welcomes
    /// whoever comes next, so a forgotten name doesn't greet the next guest.
    var checkoutDate: Date?
    var welcomeMessage = ""
    /// A guidebook, house manual or listing page, shown as a QR code on the welcome card.
    var guideLink = ""

    var wifiName = ""
    var wifiPassword = ""

    /// One rule per line.
    var houseRules = ""

    var checkoutTime = ""
    /// One step per line.
    var checkoutSteps = ""

    var tips: [LocalTip] = []

    var showWelcome = true
    var showWifi = true
    var showRules = true
    var showCheckout = true
    var showTips = true

    /// A title card that stays on the TV, with no slideshow, until the guest moves on from it
    /// (see `HostTitleCard`).
    var titleCardEnabled = false
    /// Put the Wi-Fi name, password and join code on the title card too.
    var titleShowsWifi = true
    /// Goes up for each new stay (a new guest name, Guest mode turned on, or the host asking), so the
    /// title card comes back after a guest dismissed it.
    var titleRound = 0

    init() {}

    // Missing keys fall back to the defaults, so fields added later don't lose a saved setup.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = HostInfo()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        showInParty = try c.decodeIfPresent(Bool.self, forKey: .showInParty) ?? d.showInParty
        style = try c.decodeIfPresent(HostCardStyle.self, forKey: .style) ?? d.style
        propertyName = try c.decodeIfPresent(String.self, forKey: .propertyName) ?? d.propertyName
        hostName = try c.decodeIfPresent(String.self, forKey: .hostName) ?? d.hostName
        guestName = try c.decodeIfPresent(String.self, forKey: .guestName) ?? d.guestName
        checkoutDate = try c.decodeIfPresent(Date.self, forKey: .checkoutDate)
        welcomeMessage = try c.decodeIfPresent(String.self, forKey: .welcomeMessage) ?? d.welcomeMessage
        guideLink = try c.decodeIfPresent(String.self, forKey: .guideLink) ?? d.guideLink
        wifiName = try c.decodeIfPresent(String.self, forKey: .wifiName) ?? d.wifiName
        wifiPassword = try c.decodeIfPresent(String.self, forKey: .wifiPassword) ?? d.wifiPassword
        houseRules = try c.decodeIfPresent(String.self, forKey: .houseRules) ?? d.houseRules
        checkoutTime = try c.decodeIfPresent(String.self, forKey: .checkoutTime) ?? d.checkoutTime
        checkoutSteps = try c.decodeIfPresent(String.self, forKey: .checkoutSteps) ?? d.checkoutSteps
        tips = try c.decodeIfPresent([LocalTip].self, forKey: .tips) ?? d.tips
        showWelcome = try c.decodeIfPresent(Bool.self, forKey: .showWelcome) ?? d.showWelcome
        showWifi = try c.decodeIfPresent(Bool.self, forKey: .showWifi) ?? d.showWifi
        showRules = try c.decodeIfPresent(Bool.self, forKey: .showRules) ?? d.showRules
        showCheckout = try c.decodeIfPresent(Bool.self, forKey: .showCheckout) ?? d.showCheckout
        showTips = try c.decodeIfPresent(Bool.self, forKey: .showTips) ?? d.showTips
        titleCardEnabled = try c.decodeIfPresent(Bool.self, forKey: .titleCardEnabled) ?? d.titleCardEnabled
        titleShowsWifi = try c.decodeIfPresent(Bool.self, forKey: .titleShowsWifi) ?? d.titleShowsWifi
        titleRound = try c.decodeIfPresent(Int.self, forKey: .titleRound) ?? d.titleRound
    }

    /// The guest's name, if it should still be on the welcome card.
    func activeGuestName(now: Date = Date()) -> String? {
        let name = guestName.trimmed
        guard !name.isEmpty else { return nil }
        if let checkoutDate {
            let calendar = Calendar.current
            guard calendar.startOfDay(for: now) <= calendar.startOfDay(for: checkoutDate) else { return nil }
        }
        return name
    }

    static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { String($0).trimmed }
            .map { line in
                // People paste lists with their own bullets or numbers.
                var line = Substring(line)
                while let first = line.first, "•-*–·".contains(first) { line = line.dropFirst() }
                return String(line).trimmed
            }
            .filter { !$0.isEmpty }
    }

    /// The welcome card's heading: the guest's name while they're staying, else the property's.
    func welcomeHeading(now: Date = Date()) -> (title: String, subtitle: String?) {
        let property = propertyName.trimmed
        if let guest = activeGuestName(now: now) {
            return (String(localized: "Welcome, \(guest)!"), property.isEmpty ? nil : String(localized: "to \(property)", comment: "Under “Welcome, <guest>!” on the welcome card: to <property name>"))
        }
        return (property.isEmpty ? String(localized: "Welcome") : String(localized: "Welcome to \(property)"), nil)
    }

    /// The welcome message's paragraphs, signed with the host's name.
    var welcomeLines: [String] {
        var lines = welcomeMessage
            .components(separatedBy: "\n\n")
            .map(\.trimmed)
            .filter { !$0.isEmpty }
        let host = hostName.trimmed
        if !host.isEmpty { lines.append("– \(host)") }
        return lines
    }

    /// What the title card tells the guest to do to get past it.
    static let titleHint = String(localized: "Press OK on the remote to start the slideshow")

    /// The title card: the welcome, and the Wi-Fi if the host wants it there. It stays on the TV until the
    /// guest moves on, so it carries what a guest needs first.
    func titleCard(now: Date = Date()) -> HostCard {
        let heading = welcomeHeading(now: now)
        var lines = welcomeLines
        var qr: HostCard.QR?
        let network = wifiName.trimmed
        if titleShowsWifi, !network.isEmpty {
            let password = wifiPassword.trimmed
            lines.append(password.isEmpty ? String(localized: "Wi-Fi:  \(network)") : String(localized: "Wi-Fi:  \(network)    Password:  \(password)"))
            qr = HostCard.QR(payload: Self.wifiPayload(network: network, password: password), caption: String(localized: "Scan to join the Wi-Fi"))
        } else if !guideLink.trimmed.isEmpty {
            qr = HostCard.QR(payload: guideLink.trimmed, caption: String(localized: "Scan for the house guide"))
        }
        return HostCard(kind: .title, symbol: "sparkles", title: heading.title, subtitle: heading.subtitle, lines: lines, bullets: false, qr: qr)
    }

    /// The cards that go on the TV, in order.
    func cards(now: Date = Date()) -> [HostCard] {
        var cards: [HostCard] = []

        if showWelcome {
            let heading = welcomeHeading(now: now)
            let title = heading.title
            let subtitle = heading.subtitle
            let lines = welcomeLines
            let link = guideLink.trimmed
            cards.append(HostCard(
                kind: .welcome,
                symbol: "house",
                title: title,
                subtitle: subtitle,
                lines: lines,
                bullets: false,
                qr: link.isEmpty ? nil : HostCard.QR(payload: link, caption: String(localized: "Scan for the house guide"))
            ))
        }

        let network = wifiName.trimmed
        if showWifi, !network.isEmpty {
            let password = wifiPassword.trimmed
            var lines = [String(localized: "Network:  \(network)")]
            if !password.isEmpty { lines.append(String(localized: "Password:  \(password)")) }
            cards.append(HostCard(
                kind: .wifi,
                symbol: "wifi",
                title: "Wi-Fi",
                subtitle: nil,
                lines: lines,
                bullets: false,
                qr: HostCard.QR(payload: Self.wifiPayload(network: network, password: password), caption: String(localized: "Point your camera here to join"))
            ))
        }

        let rules = Self.lines(houseRules)
        if showRules, !rules.isEmpty {
            cards.append(HostCard(kind: .rules, symbol: "list.bullet.clipboard", title: String(localized: "House rules"), subtitle: nil, lines: rules, bullets: true, qr: nil))
        }

        let steps = Self.lines(checkoutSteps)
        let time = checkoutTime.trimmed
        if showCheckout, !steps.isEmpty || !time.isEmpty {
            cards.append(HostCard(
                kind: .checkout,
                symbol: "suitcase.rolling",
                title: time.isEmpty ? String(localized: "Checkout") : String(localized: "Checkout by \(time)"),
                subtitle: steps.isEmpty ? nil : String(localized: "Before you go, please:"),
                lines: steps,
                bullets: true,
                qr: nil
            ))
        }

        let tipLines = tips.compactMap { tip -> String? in
            let name = tip.name.trimmed
            guard !name.isEmpty else { return nil }
            let note = tip.note.trimmed
            return note.isEmpty ? name : "\(name):  \(note)"
        }
        if showTips, !tipLines.isEmpty {
            cards.append(HostCard(kind: .tips, symbol: "map", title: String(localized: "Local favorites"), subtitle: nil, lines: tipLines, bullets: true, qr: nil))
        }
        return cards
    }

    /// The text a phone camera reads as "join this Wi-Fi network".
    static func wifiPayload(network: String, password: String) -> String {
        func escape(_ text: String) -> String {
            var out = ""
            for character in text {
                if "\\;,:\"".contains(character) { out.append("\\") }
                out.append(character)
            }
            return out
        }
        if password.isEmpty { return "WIFI:T:nopass;S:\(escape(network));;" }
        return "WIFI:T:WPA;S:\(escape(network));P:\(escape(password));;"
    }
}

/// One info card, drawn as a 3840 × 2160 picture for the TV.
struct HostCard: Hashable, Sendable {
    enum Kind: String, Sendable {
        case welcome, wifi, rules, checkout, tips, title

        var displayName: String {
            switch self {
            case .title: return String(localized: "Title card")
            case .welcome: return String(localized: "Welcome")
            case .wifi: return "Wi-Fi"
            case .rules: return String(localized: "House rules")
            case .checkout: return String(localized: "Checkout")
            case .tips: return String(localized: "Local favorites")
            }
        }
    }

    struct QR: Hashable, Sendable {
        var payload: String
        var caption: String
    }

    var kind: Kind
    var symbol: String
    var title: String
    var subtitle: String?
    var lines: [String]
    var bullets: Bool
    var qr: QR?
}

/// One set of guest messages. A location has one, or several when the host allows it, and then each TV shows
/// the one picked for it.
struct HostMessage: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    /// What the host calls it, such as "Upstairs guests". Never shown on a TV.
    var name = ""
    var info = HostInfo()
}

/// Host mode (Pro): welcome messages and guest info for vacation rentals, shown as cards in the
/// Guest showcase (and optionally the party set). The host fills in the welcome, Wi-Fi, house rules,
/// checkout and local tips once; the guest's name changes per stay and drops off after checkout day.
///
/// Every location has its own (see `Guests`), saved in host-welcome.json. The cards are drawn into
/// ~/Library/Application Support/FrameUploader/Host/ each time the TVs refresh.
@MainActor
final class HostWelcome: ObservableObject {
    let locationID: UUID

    /// Never empty. Without `allowsMultiple`, every TV here shows the first; the others are kept.
    @Published private(set) var messages: [HostMessage] = [HostMessage()] {
        didSet { if messages != oldValue { save() } }
    }
    /// The host ticked "Allow multiple messages at this location".
    @Published private(set) var allowsMultiple = false
    /// The message open in the Host tab.
    @Published var editingID: HostMessage.ID

    /// In each TV's settings store: the message picked for it.
    private static let pickedKey = "hostMessageID"

    private struct Saved: Codable {
        var allowsMultiple: Bool
        var messages: [HostMessage]
    }

    nonisolated static let directory: URL = {
        let url = AppSupport.directory.appendingPathComponent("Host", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    nonisolated private static let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "host")

    init(locationID: UUID) {
        self.locationID = locationID
        var first = [HostMessage()]
        var several = false
        if let data = try? Data(contentsOf: LocationFiles.url(LocationFiles.hostWelcome, at: locationID)) {
            if let saved = try? JSONDecoder().decode(Saved.self, from: data), !saved.messages.isEmpty {
                first = saved.messages
                several = saved.allowsMultiple
            } else if let info = try? JSONDecoder().decode(HostInfo.self, from: data) {
                // From before a location could have several messages.
                first = [HostMessage(info: info)]
            }
        }
        editingID = first[0].id
        messages = first
        allowsMultiple = several
        // Gives a message from an older save an ID that stays the same.
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(Saved(allowsMultiple: allowsMultiple, messages: messages)) else { return }
        LocationFiles.write(data, LocationFiles.hostWelcome, at: locationID)
    }

    // MARK: - The message being edited

    private var editingIndex: Int { messages.firstIndex { $0.id == editingID } ?? 0 }

    var info: HostInfo {
        get { messages[editingIndex].info }
        set {
            var new = newValue
            let old = messages[editingIndex].info
            // A new guest's name means a new stay: the title card comes back for them.
            let name = new.guestName.trimmed
            if name != old.guestName.trimmed, !name.isEmpty { new.titleRound = old.titleRound + 1 }
            messages[editingIndex].info = new
        }
    }

    var editingName: String {
        get { messages[editingIndex].name }
        set { messages[editingIndex].name = newValue }
    }

    /// The host asked for the title card again: it goes back on the TVs that show this message.
    func showTitleAgain() { messages[editingIndex].info.titleRound += 1 }

    /// A new stay: the title card goes back on the TVs, even if the last guest dismissed it.
    func newStay() {
        for index in messages.indices { messages[index].info.titleRound += 1 }
    }

    // MARK: - Several messages

    func title(of message: HostMessage) -> String {
        let name = message.name.trimmed
        if !name.isEmpty { return name }
        let number = (messages.firstIndex { $0.id == message.id } ?? 0) + 1
        return String(localized: "Message \(number)")
    }

    func setAllowsMultiple(_ on: Bool) {
        guard on != allowsMultiple else { return }
        keepingTitleCardsRight {
            allowsMultiple = on
            if !on { editingID = messages[0].id }
            save()
        }
    }

    /// Starts from a copy of the open message, since the Wi-Fi and house rules are often the same, without the guest.
    func addMessage() {
        var info = self.info
        info.guestName = ""
        info.checkoutDate = nil
        info.titleRound = 0
        let message = HostMessage(info: info)
        messages.append(message)
        editingID = message.id
    }

    /// Removes the open message. TVs that showed it go back to the first one.
    func removeEditedMessage() {
        guard messages.count > 1 else { return }
        keepingTitleCardsRight {
            messages.remove(at: editingIndex)
            editingID = messages[0].id
        }
    }

    /// The message on this TV, and on the frames that follow it.
    func message(for tv: FrameTV) -> HostMessage {
        guard allowsMultiple, let picked = tv.defaults.string(forKey: Self.pickedKey) else { return messages[0] }
        return messages.first { $0.id.uuidString == picked } ?? messages[0]
    }

    func pick(_ id: HostMessage.ID, for tv: FrameTV) {
        keepingTitleCardsRight {
            objectWillChange.send()
            tv.defaults.set(id.uuidString, forKey: Self.pickedKey)
        }
    }

    /// A TV that changes to another message hasn't shown that one's title card yet, whatever a guest
    /// did with the last one.
    private func keepingTitleCardsRight(_ change: () -> Void) {
        let tvs = TVStore.shared.tvs(in: locationID)
        let before = tvs.map { message(for: $0).id }
        change()
        for (tv, old) in zip(tvs, before) where message(for: tv).id != old {
            HostTitleCard.shared.forgetDismissal(on: tv)
        }
    }

    // MARK: - On the TV

    /// Draws the cards for this mode and returns them as photos for the TV and frames.
    /// `key` keeps each location's and each message's cards in files of their own.
    nonisolated static func photoItems(_ info: HostInfo, key: String, for mode: FrameMode, sourceID: UUID) -> [PhotoItem] {
        guard info.enabled, Premium.isUnlocked else { return [] }
        switch mode {
        case .home: return []
        case .guest: break
        case .party: guard info.showInParty else { return [] }
        }
        var items: [PhotoItem] = []
        for card in info.cards() {
            guard let image = HostCardRenderer.render(card, style: info.style, footer: info.propertyName.trimmed),
                  let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else {
                continue
            }
            let url = directory.appendingPathComponent("host-\(key)-\(card.kind.rawValue).png")
            // Unchanged cards keep their file, so the TV sees the same picture and skips it.
            if (try? Data(contentsOf: url)) != data {
                do {
                    try data.write(to: url, options: .atomic)
                } catch {
                    log.error("Couldn't save the \(card.kind.rawValue, privacy: .public) card: \(error.localizedDescription, privacy: .public)")
                    continue
                }
            }
            items.append(PhotoItem(origin: .file(url), name: card.kind.displayName, group: String(localized: "Host info"), sourceID: sourceID))
        }
        return items
    }
}

// MARK: - Drawing

enum HostCardRenderer {
    static let size = CGSize(width: 3840, height: 2160)

    /// Draws a card at `scale` of full size (1 for the TV, smaller for previews in the app).
    static func render(_ card: HostCard, style: HostCardStyle, footer: String, scale: CGFloat = 1) -> CGImage? {
        let width = Int(size.width * scale), height = Int(size.height * scale)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else {
            return nil
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: scale, y: scale)
        draw(card, style: style, footer: footer, in: context)
        return rep.cgImage
    }

    /// Lays out in full-size points with the origin at the bottom left.
    private static func draw(_ card: HostCard, style: HostCardStyle, footer: String, in context: NSGraphicsContext) {
        let width = size.width, height = size.height
        let margin: CGFloat = 260
        style.background.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()

        // A thin accent rule down the left edge.
        style.accent.setFill()
        NSRect(x: 0, y: 0, width: 36, height: height).fill()

        // The QR code, if any, on the right.
        var textRight = width - margin
        if let qr = card.qr, let code = qrCode(qr.payload) {
            let side: CGFloat = 1080
            let box = NSRect(x: width - margin - side, y: (height - side) / 2 + 60, width: side, height: side)
            NSColor.white.setFill()
            NSBezierPath(roundedRect: box, xRadius: 40, yRadius: 40).fill()
            context.cgContext.interpolationQuality = .none
            context.cgContext.draw(code, in: box.insetBy(dx: 80, dy: 80))
            context.cgContext.interpolationQuality = .default
            let caption = NSAttributedString(string: qr.caption, attributes: [
                .font: NSFont.systemFont(ofSize: 64, weight: .medium),
                .foregroundColor: style.body,
                .paragraphStyle: centered,
            ])
            caption.draw(in: NSRect(x: box.minX - 100, y: box.minY - 170, width: side + 200, height: 120))
            textRight = box.minX - 200
        }
        let textWidth = textRight - margin - 40

        var top = height - margin + 40

        // Icon.
        if let icon = NSImage(systemSymbolName: card.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 150, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [style.accent]))) {
            let iconSize = icon.size
            icon.draw(in: NSRect(x: margin, y: top - iconSize.height, width: iconSize.width, height: iconSize.height))
            top -= iconSize.height + 60
        }

        // Title, shrunk to fit two lines at most.
        var titleSize: CGFloat = 180
        var title = NSAttributedString()
        var titleHeight: CGFloat = 0
        repeat {
            title = NSAttributedString(string: card.title, attributes: [
                .font: NSFont.systemFont(ofSize: titleSize, weight: .bold),
                .foregroundColor: style.heading,
            ])
            titleHeight = measure(title, width: textWidth)
            if titleHeight <= titleSize * 2.6 { break }
            titleSize -= 10
        } while titleSize > 90
        title.draw(in: NSRect(x: margin, y: top - titleHeight, width: textWidth, height: titleHeight))
        top -= titleHeight

        if let subtitle = card.subtitle {
            let text = NSAttributedString(string: subtitle, attributes: [
                .font: NSFont.systemFont(ofSize: 96, weight: .medium),
                .foregroundColor: style.accent,
            ])
            let h = measure(text, width: textWidth)
            top -= 20
            text.draw(in: NSRect(x: margin, y: top - h, width: textWidth, height: h))
            top -= h
        }
        top -= 80

        // Footer: the property's name, on every card but the welcome (which already says it).
        // On the title card it's what to press to get past it, so it stands out more.
        var bottom: CGFloat = margin - 60
        if card.kind != .welcome, !footer.isEmpty {
            let isHint = card.kind == .title
            let text = NSAttributedString(string: footer, attributes: [
                .font: NSFont.systemFont(ofSize: isHint ? 72 : 60, weight: isHint ? .semibold : .regular),
                .foregroundColor: isHint ? style.accent : style.body.withAlphaComponent(0.6),
            ])
            text.draw(in: NSRect(x: margin, y: bottom, width: width - margin * 2, height: 90))
            bottom += 150
        }

        // Body, shrunk until it fits.
        guard !card.lines.isEmpty else { return }
        let available = top - bottom
        var fontSize: CGFloat = 96
        var body = bodyText(card, style: style, fontSize: fontSize)
        while fontSize > 44, measure(body, width: textWidth) > available {
            fontSize -= 4
            body = bodyText(card, style: style, fontSize: fontSize)
        }
        let h = min(measure(body, width: textWidth), available)
        body.draw(in: NSRect(x: margin, y: top - h, width: textWidth, height: h))
    }

    private static var centered: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        return style
    }

    private static func bodyText(_ card: HostCard, style: HostCardStyle, fontSize: CGFloat) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = fontSize * (card.bullets ? 0.45 : 0.7)
        paragraph.lineSpacing = fontSize * 0.12
        if card.bullets {
            let indent = fontSize * 1.3
            paragraph.headIndent = indent
            paragraph.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
        }
        let text = NSMutableAttributedString()
        for (index, line) in card.lines.enumerated() {
            if index > 0 { text.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: paragraph])) }
            if card.bullets {
                text.append(NSAttributedString(string: "•\t", attributes: [.font: font, .foregroundColor: style.accent, .paragraphStyle: paragraph]))
            }
            text.append(NSAttributedString(string: line, attributes: [.font: font, .foregroundColor: style.body, .paragraphStyle: paragraph]))
        }
        return text
    }

    private static func measure(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        ceil(text.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
    }

    private static func qrCode(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 20, y: 20))
        return CIContext().createCGImage(scaled, from: scaled.extent)
    }
}

extension String {
    fileprivate var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
