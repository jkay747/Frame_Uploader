import Foundation

enum GooglePhotosError: LocalizedError {
    case notAGoogleLink
    case needsSignIn
    case noPhotosFound
    case httpStatus(Int)
    case badPhotoAddress
    case notAnImage

    var errorDescription: String? {
        switch self {
        case .notAGoogleLink:
            return String(localized: "That isn't a Google Photos album link. In Google Photos, open the album, click Share › Create link (or Copy link), and paste the link that starts with https://photos.app.goo.gl/.")
        case .needsSignIn:
            return String(localized: "This album is private. In Google Photos, open the album's sharing options and turn on link sharing, then copy the link again.")
        case .noPhotosFound:
            return String(localized: "No photos were found at that link. The album may be empty, the link may have been turned off, or Google may have changed its album page.")
        case .httpStatus(let code):
            return String(localized: "Google Photos answered with error \(code). Check that the album link still works in a browser.")
        case .badPhotoAddress:
            return String(localized: "This photo's address from Google Photos isn't valid.")
        case .notAnImage:
            return String(localized: "Google Photos didn't send an image for this photo.")
        }
    }
}

/// Reads a Google Photos shared album from its link.
///
/// Google's Library API stopped giving apps access to shared albums on March 31, 2025, and its
/// replacement (the Picker API) only hands over a one-time selection. So, like other tools that
/// show shared albums, this reads the album's public web page, which lists every photo's image
/// address. That works for any album with link sharing turned on, needs no Google sign-in, and
/// always reflects the album's current contents.
enum GooglePhotosAlbum {
    struct Contents {
        var title: String
        var photos: [RemotePhoto]
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.httpAdditionalHeaders = [
            // The album page only includes its photo list for a regular desktop browser.
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            "Accept-Language": "en-US,en;q=0.9",
        ]
        return URLSession(configuration: configuration)
    }()

    /// Accepts photos.app.goo.gl short links and photos.google.com/share/… links.
    static func normalizedLink(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme == "https" || url.scheme == "http",
              let host = url.host?.lowercased()
        else {
            return nil
        }
        let isShortLink = host == "photos.app.goo.gl" || host == "goo.gl"
        let isShareLink = host == "photos.google.com" && url.path.hasPrefix("/share/")
        guard isShortLink || isShareLink else { return nil }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.scheme = "https"
        return components?.url
    }

    static func fetch(link: URL) async throws -> Contents {
        let (data, response) = try await session.data(from: link)
        if let http = response as? HTTPURLResponse {
            if http.url?.host?.contains("accounts.google.com") == true { throw GooglePhotosError.needsSignIn }
            guard http.statusCode == 200 else {
                throw http.statusCode == 404 ? GooglePhotosError.noPhotosFound : GooglePhotosError.httpStatus(http.statusCode)
            }
        }
        let html = String(decoding: data, as: UTF8.self)
        let photos = parsePhotos(in: html)
        guard !photos.isEmpty else {
            if html.contains("accounts.google.com/ServiceLogin") { throw GooglePhotosError.needsSignIn }
            throw GooglePhotosError.noPhotosFound
        }
        return Contents(title: parseTitle(in: html) ?? String(localized: "Google Photos album"), photos: photos)
    }

    static func download(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse {
            guard http.statusCode == 200 else { throw GooglePhotosError.httpStatus(http.statusCode) }
            if let type = http.value(forHTTPHeaderField: "Content-Type"), !type.hasPrefix("image/") {
                throw GooglePhotosError.notAnImage
            }
        }
        return data
    }

    // MARK: - Reading the album page

    /// Each photo appears in the page's data as `["AF1Qip…",["https://lh3.googleusercontent.com/pw/…",width,height,…`.
    private static let photoPattern = try! NSRegularExpression(
        pattern: #"\["(AF1Qip[A-Za-z0-9_\-]+)",\["(https://lh3\.googleusercontent\.com/[A-Za-z0-9_/\-]+)",(\d+),(\d+)"#
    )
    /// Older pages: just `["https://lh3.googleusercontent.com/pw/…",width,height`.
    private static let fallbackPattern = try! NSRegularExpression(
        pattern: #"\["(https://lh3\.googleusercontent\.com/pw/[A-Za-z0-9_\-]{40,})",(\d+),(\d+)"#
    )

    static func parsePhotos(in html: String) -> [RemotePhoto] {
        let range = NSRange(html.startIndex..., in: html)
        func group(_ match: NSTextCheckingResult, _ index: Int) -> String {
            Range(match.range(at: index), in: html).map { String(html[$0]) } ?? ""
        }

        var photos: [RemotePhoto] = []
        var seen = Set<String>()
        for match in photoPattern.matches(in: html, range: range) {
            let key = group(match, 1)
            guard seen.insert(key).inserted else { continue }
            photos.append(RemotePhoto(
                key: key,
                baseURL: group(match, 2),
                width: Int(group(match, 3)) ?? 0,
                height: Int(group(match, 4)) ?? 0
            ))
        }
        if !photos.isEmpty { return photos }

        // The album's cover is listed too, as the page's preview image; leave it out.
        let cover = parseMeta("og:image", in: html).map { $0.components(separatedBy: "=").first ?? $0 }
        for match in fallbackPattern.matches(in: html, range: range) {
            let url = group(match, 1)
            guard url != cover, seen.insert(url).inserted else { continue }
            photos.append(RemotePhoto(
                key: String(url.split(separator: "/").last ?? Substring(url)),
                baseURL: url,
                width: Int(group(match, 2)) ?? 0,
                height: Int(group(match, 3)) ?? 0
            ))
        }
        return photos
    }

    private static func parseTitle(in html: String) -> String? {
        guard var title = parseMeta("og:title", in: html), !title.isEmpty else { return nil }
        for suffix in [" - Google Photos", " – Google Photos", " — Google Photos"] where title.hasSuffix(suffix) {
            title = String(title.dropLast(suffix.count))
        }
        return title
    }

    private static func parseMeta(_ property: String, in html: String) -> String? {
        let pattern = #"<meta[^>]+property="\#(NSRegularExpression.escapedPattern(for: property))"[^>]+content="([^"]*)""#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html)
        else {
            return nil
        }
        return unescapeHTML(String(html[range]))
    }

    private static func unescapeHTML(_ text: String) -> String {
        var result = text
        let entities = ["&amp;": "&", "&quot;": "\"", "&#39;": "'", "&lt;": "<", "&gt;": ">"]
        for (entity, character) in entities {
            result = result.replacingOccurrences(of: entity, with: character)
        }
        return result
    }
}
