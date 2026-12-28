import Foundation

/// A collection of copyright-free images the app can search.
enum ArtProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case artInstitute
    case met
    case cleveland
    case libraryOfCongress
    case nasa
    case flickrCommons
    /// Free-to-use photos for Guest mode themes; not offered in the art browser.
    case unsplash

    var id: String { rawValue }

    var name: String {
        switch self {
        case .artInstitute: return "Art Institute of Chicago"
        case .met: return "The Met"
        case .cleveland: return "Cleveland Museum of Art"
        case .libraryOfCongress: return "Library of Congress"
        case .nasa: return "NASA Image Library"
        case .flickrCommons: return "Flickr Commons"
        case .unsplash: return "Unsplash"
        }
    }

    var systemImage: String {
        switch self {
        case .artInstitute, .met, .cleveland: return "building.columns"
        case .libraryOfCongress: return "books.vertical"
        case .nasa: return "moon.stars"
        case .flickrCommons: return "camera"
        case .unsplash: return "camera.aperture"
        }
    }

    /// What the collection is known for, shown under its name.
    var blurb: String {
        switch self {
        case .artInstitute: return String(localized: "Paintings, prints and drawings marked public domain by the museum.")
        case .met: return String(localized: "Open Access works, such as Hokusai's woodblock prints. Only works The Met marks public domain.")
        case .cleveland: return String(localized: "Works the museum released under CC0.")
        case .libraryOfCongress: return String(localized: "Historic photos and prints marked “No known restrictions on publication”.")
        case .nasa: return String(localized: "Space and Earth photos. NASA media is generally not under copyright in the U.S.")
        case .flickrCommons: return String(localized: "Photos from libraries and archives (Library of Congress, NASA on the Commons and more) marked “No known copyright restrictions”. Needs a free Flickr API key in Settings › Art.")
        case .unsplash: return String(localized: "Photos free to use under the Unsplash License, credited to each photographer. Used by Guest mode.")
        }
    }

    var needsAPIKey: Bool { self == .flickrCommons || self == .unsplash }

    /// Collections the art browser searches. Unsplash photos come in through Guest mode themes.
    static var browsable: [ArtProvider] { allCases.filter { $0 != .unsplash } }

    /// Whether a search needs some words to look for.
    var needsSearchText: Bool { self == .nasa }
}

/// One copyright-free image, with what's needed to credit it.
struct ArtWork: Codable, Hashable, Identifiable, Sendable {
    /// Unique across providers, e.g. "aic:27992".
    var id: String
    var provider: ArtProvider
    var title: String
    var artist: String?
    var date: String?
    /// The kind of work: Painting, Print, Photograph…
    var type: String?
    /// The museum department or archive collection it belongs to.
    var category: String?
    var subjects: [String] = []
    var medium: String?
    var creditLine: String?
    /// Why it's free to use, as the source states it.
    var rights: String
    /// The work's page on the institution's website.
    var pageURL: String?
    /// Full-size image addresses, best first; later ones are tried if one fails.
    var imageURLs: [String]
    /// Around 1,000 pixels, for the TV-shaped preview.
    var previewURL: String?
    /// Around 400 pixels, for browsing.
    var thumbnailURL: String?

    static func == (lhs: ArtWork, rhs: ArtWork) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    var institution: String {
        provider == .flickrCommons ? (artist ?? provider.name) : provider.name
    }

    /// "Title — Artist", for the upload list.
    var displayName: String {
        guard let artist, !artist.isEmpty, provider != .flickrCommons else { return title }
        return "\(title) — \(artist)"
    }

    /// A one-paragraph credit: title, artist, date, institution, credit line and rights.
    var attribution: String {
        var parts = [title]
        if let artist, !artist.isEmpty { parts.append(artist) }
        if let date, !date.isEmpty { parts.append(date) }
        parts.append(institution)
        if let creditLine, !creditLine.isEmpty { parts.append(creditLine) }
        parts.append(rights)
        return parts.joined(separator: ". ")
    }
}

/// What to search a collection for.
struct ArtQuery: Codable, Hashable, Sendable {
    var text = ""
    var artist = ""

    var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespaces).isEmpty && artist.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Both fields as one search phrase.
    var combined: String {
        [text, artist].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// A ready-made search, offered as a starting point and as a source for mixing art into uploads.
struct ArtPreset: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let provider: ArtProvider
    let query: ArtQuery
    /// Flickr only: limit to one Commons member's photos.
    var flickrUserID: String?

    static let all: [ArtPreset] = [
        ArtPreset(id: "hokusai", name: String(localized: "Hokusai woodblock prints"), provider: .met, query: ArtQuery(artist: "Katsushika Hokusai")),
        ArtPreset(id: "hiroshige", name: String(localized: "Hiroshige landscapes"), provider: .artInstitute, query: ArtQuery(text: "Hiroshige")),
        ArtPreset(id: "impressionism", name: String(localized: "Impressionist paintings"), provider: .artInstitute, query: ArtQuery(text: "impressionism painting")),
        ArtPreset(id: "vangogh", name: "Van Gogh", provider: .met, query: ArtQuery(artist: "Vincent van Gogh")),
        ArtPreset(id: "landscapes", name: String(localized: "Landscape paintings"), provider: .cleveland, query: ArtQuery(text: "landscape")),
        ArtPreset(id: "botanical", name: String(localized: "Botanical illustrations"), provider: .cleveland, query: ArtQuery(text: "botanical")),
        ArtPreset(id: "seascapes", name: String(localized: "Seascapes"), provider: .artInstitute, query: ArtQuery(text: "seascape")),
        ArtPreset(id: "photochrom", name: String(localized: "Photochrom travel views, 1890s"), provider: .libraryOfCongress, query: ArtQuery(text: "photochrom")),
        ArtPreset(id: "national-parks", name: String(localized: "National parks, vintage"), provider: .libraryOfCongress, query: ArtQuery(text: "national park")),
        ArtPreset(id: "nebulae", name: String(localized: "Nebulae and galaxies"), provider: .nasa, query: ArtQuery(text: "nebula")),
        ArtPreset(id: "earth", name: String(localized: "Earth from space"), provider: .nasa, query: ArtQuery(text: "earth from space")),
        ArtPreset(id: "nasa-commons", name: String(localized: "NASA on the Commons"), provider: .flickrCommons, query: ArtQuery(), flickrUserID: "44494372@N05"),
        ArtPreset(id: "loc-flickr", name: String(localized: "Library of Congress on Flickr"), provider: .flickrCommons, query: ArtQuery(), flickrUserID: "8623220@N02"),
    ]

    static func preset(_ id: String) -> ArtPreset? { all.first { $0.id == id } }
}
