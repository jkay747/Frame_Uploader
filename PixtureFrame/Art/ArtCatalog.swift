import Foundation

enum ArtCatalogError: LocalizedError {
    case needsFlickrKey
    case needsSearchText
    case httpStatus(Int, ArtProvider?)
    case unreadable(ArtProvider)
    case service(String)
    case notAnImage
    case noImage

    var errorDescription: String? {
        switch self {
        case .needsFlickrKey:
            return String(localized: "Flickr Commons needs a free Flickr API key. Get one at flickr.com/services/apps/create, then paste it in Settings › Art.")
        case .needsSearchText:
            return String(localized: "Type something to search for, such as “moon” or “Saturn”.")
        case .httpStatus(let code, let provider):
            let name = provider?.name ?? String(localized: "The image server")
            return String(localized: "\(name) answered with error \(code). Try again in a minute.")
        case .unreadable(let provider):
            return String(localized: "\(provider.name) sent an answer the app couldn't read. Its service may have changed.")
        case .service(let message):
            return message
        case .notAnImage:
            return String(localized: "The collection didn't send an image for this work.")
        case .noImage:
            return String(localized: "This work has no image available.")
        }
    }
}

/// One page of search results.
struct ArtPage: Sendable {
    var works: [ArtWork]
    /// Results the source left out because they weren't marked free to use.
    var skipped: Int
    var hasMore: Bool
}

/// Searches the public-domain collections through their official open-access APIs, and keeps only
/// works each source itself marks as public domain, CC0 or with no known restrictions.
///
/// pdimagearchive.org isn't included: it has no public API or published terms for reuse, so it could
/// only be read by scraping its web pages.
enum ArtCatalog {
    static let pageSize = 40

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.httpAdditionalHeaders = [
            "User-Agent": "PixtureFrame/1.0 (macOS photo app for digital frames)",
            // The Art Institute asks API users to identify themselves with this header.
            "AIC-User-Agent": "PixtureFrame (macOS app)",
        ]
        configuration.urlCache = URLCache(memoryCapacity: 20_000_000, diskCapacity: 200_000_000)
        return URLSession(configuration: configuration)
    }()

    static func search(
        _ provider: ArtProvider,
        query: ArtQuery,
        page: Int,
        flickrUserID: String? = nil
    ) async throws -> ArtPage {
        switch provider {
        case .artInstitute: return try await searchArtInstitute(query, page: page)
        case .met: return try await searchMet(query, page: page)
        case .cleveland: return try await searchCleveland(query, page: page)
        case .libraryOfCongress: return try await searchLibraryOfCongress(query, page: page)
        case .nasa: return try await searchNASA(query, page: page)
        case .flickrCommons: return try await searchFlickr(query, page: page, userID: flickrUserID)
        case .unsplash: throw ArtCatalogError.service(String(localized: "Unsplash photos are chosen by Guest mode themes, not searched here."))
        }
    }

    static func search(_ preset: ArtPreset, page: Int) async throws -> ArtPage {
        try await search(preset.provider, query: preset.query, page: page, flickrUserID: preset.flickrUserID)
    }

    /// Downloads the first of the addresses that answers with an image.
    static func downloadImage(from addresses: [String]) async throws -> Data {
        var lastError: Error = ArtCatalogError.noImage
        for address in addresses {
            guard let url = URL(string: address) else { continue }
            do {
                let (data, response) = try await session.data(from: url)
                if let http = response as? HTTPURLResponse {
                    guard http.statusCode == 200 else { throw ArtCatalogError.httpStatus(http.statusCode, nil) }
                    if let type = http.value(forHTTPHeaderField: "Content-Type"), !type.hasPrefix("image/") {
                        throw ArtCatalogError.notAnImage
                    }
                }
                return data
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    // MARK: - Requests

    private typealias JSON = [String: Any]

    private static func getJSON(_ url: URL, provider: ArtProvider) async throws -> JSON {
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw ArtCatalogError.httpStatus(http.statusCode, provider)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? JSON else {
            throw ArtCatalogError.unreadable(provider)
        }
        return json
    }

    private static func url(_ base: String, _ items: [(String, String?)]) -> URL {
        var components = URLComponents(string: base)!
        components.queryItems = items.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
        return components.url!
    }

    private static func nonEmpty(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Art Institute of Chicago (api.artic.edu)

    private static func searchArtInstitute(_ query: ArtQuery, page: Int) async throws -> ArtPage {
        let fields = "id,title,artist_title,date_display,artwork_type_title,classification_title,department_title,"
            + "subject_titles,medium_display,credit_line,image_id,thumbnail,is_public_domain"
        // The museum's documented way to send an Elasticsearch query with GET: the whole request as JSON in `params`.
        var request: JSON = [
            "query": ["bool": ["filter": [["term": ["is_public_domain": true]]]]],
            "fields": fields,
            "limit": pageSize,
            "page": page,
        ]
        if let q = nonEmpty(query.combined) {
            // With a query in the request, "q" only ranks the results; this clause is what narrows them.
            request["q"] = q
            request["query"] = ["bool": [
                "filter": [["term": ["is_public_domain": true]]],
                "must": [["simple_query_string": [
                    "query": q,
                    "fields": ["title", "artist_title", "artist_display", "term_titles", "subject_titles",
                               "classification_title", "style_titles", "place_of_origin"],
                    "default_operator": "and",
                ]]],
            ]]
        }
        let params = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        let json = try await getJSON(url("https://api.artic.edu/api/v1/artworks/search", [
            ("params", params),
        ]), provider: .artInstitute)

        let iiif = ((json["config"] as? JSON)?["iiif_url"] as? String) ?? "https://www.artic.edu/iiif/2"
        let records = json["data"] as? [JSON] ?? []
        var works: [ArtWork] = []
        for record in records {
            guard record.bool("is_public_domain"), let imageID = record.string("image_id"), let id = record.int("id") else { continue }
            let base = "\(iiif)/\(imageID)/full"
            let originalWidth = (record["thumbnail"] as? JSON)?.int("width") ?? 3000
            let width = min(max(originalWidth, 843), 3000)
            works.append(ArtWork(
                id: "aic:\(id)",
                provider: .artInstitute,
                title: record.string("title") ?? "Untitled",
                artist: record.string("artist_title"),
                date: record.string("date_display"),
                type: record.string("artwork_type_title") ?? record.string("classification_title"),
                category: record.string("department_title"),
                subjects: record.strings("subject_titles"),
                medium: record.string("medium_display"),
                creditLine: record.string("credit_line"),
                rights: "Public domain (Art Institute of Chicago, CC0)",
                pageURL: "https://www.artic.edu/artworks/\(id)",
                // The museum serves 843 pixels from its cache; larger sizes are allowed for public-domain works.
                imageURLs: ["\(base)/\(width),/0/default.jpg", "\(base)/1686,/0/default.jpg", "\(base)/843,/0/default.jpg"],
                previewURL: "\(base)/843,/0/default.jpg",
                thumbnailURL: "\(base)/400,/0/default.jpg"
            ))
        }
        let totalPages = (json["pagination"] as? JSON)?.int("total_pages") ?? page
        return ArtPage(works: works, skipped: records.count - works.count, hasMore: page < totalPages)
    }

    // MARK: - The Met (collectionapi.metmuseum.org)

    private static let metLimiter = ConcurrencyLimiter(limit: 8)

    private static func searchMet(_ query: ArtQuery, page: Int) async throws -> ArtPage {
        let artist = nonEmpty(query.artist)
        let text = nonEmpty(query.text)
        let search = try await getJSON(url("https://collectionapi.metmuseum.org/public/collection/v1.1/search", [
            ("q", query.isEmpty ? "painting" : query.combined),
            ("artistOrCulture", artist != nil && text == nil ? "true" : nil),
            ("hasImages", "true"),
            ("offset", String((page - 1) * pageSize)),
            ("limit", String(pageSize)),
        ]), provider: .met)
        let ids = (search["objectIDs"] as? [Any] ?? []).compactMap { ($0 as? Int) ?? Int("\($0)") }
        let total = search.int("total") ?? ids.count

        // The search only gives object numbers; each work's details are a separate request.
        let works: [ArtWork] = await withTaskGroup(of: (Int, ArtWork?).self) { group in
            for (index, id) in ids.enumerated() {
                group.addTask {
                    await metLimiter.acquire()
                    defer { Task { await metLimiter.release() } }
                    let address = URL(string: "https://collectionapi.metmuseum.org/public/collection/v1/objects/\(id)")!
                    guard let record = try? await getJSON(address, provider: .met) else { return (index, nil) }
                    return (index, metWork(from: record))
                }
            }
            var found: [(Int, ArtWork)] = []
            for await (index, work) in group {
                if let work { found.append((index, work)) }
            }
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }
        let reachable = min(total, 10_000)
        return ArtPage(works: works, skipped: ids.count - works.count, hasMore: page * pageSize < reachable)
    }

    /// Only works The Met marks public domain, with an image.
    private static func metWork(from record: JSON) -> ArtWork? {
        guard record.bool("isPublicDomain"), let image = record.string("primaryImage"), let id = record.int("objectID") else { return nil }
        let tags = (record["tags"] as? [JSON] ?? []).compactMap { $0.string("term") }
        let small = record.string("primaryImageSmall")
        return ArtWork(
            id: "met:\(id)",
            provider: .met,
            title: record.string("title") ?? "Untitled",
            artist: record.string("artistDisplayName")
                ?? (record["constituents"] as? [JSON])?.first?.string("name"),
            date: record.string("objectDate"),
            type: record.string("classification") ?? record.string("objectName"),
            category: record.string("department"),
            subjects: tags,
            medium: record.string("medium"),
            creditLine: record.string("creditLine"),
            rights: "Public domain (The Met Open Access, CC0)",
            pageURL: record.string("objectURL"),
            imageURLs: [image] + [small].compactMap { $0 },
            previewURL: small ?? image,
            thumbnailURL: small ?? image
        )
    }

    // MARK: - Cleveland Museum of Art (openaccess-api.clevelandart.org)

    private static func searchCleveland(_ query: ArtQuery, page: Int) async throws -> ArtPage {
        let json = try await getJSON(url("https://openaccess-api.clevelandart.org/api/artworks/", [
            ("q", nonEmpty(query.text)),
            ("artists", nonEmpty(query.artist)),
            ("cc0", ""),
            ("has_image", "1"),
            ("limit", String(pageSize)),
            ("skip", String((page - 1) * pageSize)),
        ]), provider: .cleveland)
        let records = json["data"] as? [JSON] ?? []
        var works: [ArtWork] = []
        for record in records {
            guard record.string("share_license_status")?.uppercased() == "CC0", let id = record.int("id") else { continue }
            let images = record["images"] as? JSON ?? [:]
            let web = (images["web"] as? JSON)?.string("url")
            let print = (images["print"] as? JSON)?.string("url")
            guard let full = print ?? web else { continue }
            let creators = (record["creators"] as? [JSON] ?? []).compactMap { $0.string("description") }
            works.append(ArtWork(
                id: "cma:\(id)",
                provider: .cleveland,
                title: record.string("title") ?? "Untitled",
                artist: creators.first.map(Self.nameOnly),
                date: record.string("creation_date"),
                type: record.string("type"),
                category: record.string("department"),
                subjects: record.strings("culture"),
                medium: record.string("technique"),
                creditLine: record.string("creditline"),
                rights: "Public domain (Cleveland Museum of Art, CC0)",
                pageURL: record.string("url"),
                imageURLs: [full] + [web].compactMap { $0 }.filter { $0 != full },
                previewURL: web ?? full,
                thumbnailURL: web ?? full
            ))
        }
        let total = (json["info"] as? JSON)?.int("total") ?? 0
        return ArtPage(works: works, skipped: records.count - works.count, hasMore: page * pageSize < total)
    }

    /// "John Singer Sargent (American, born Italy, 1856–1925)" → "John Singer Sargent".
    private static func nameOnly(_ description: String) -> String {
        guard let paren = description.firstIndex(of: "(") else { return description }
        return description[..<paren].trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Library of Congress (loc.gov JSON API)

    private static func searchLibraryOfCongress(_ query: ArtQuery, page: Int) async throws -> ArtPage {
        let json = try await getJSON(url("https://www.loc.gov/photos/", [
            ("q", nonEmpty(query.combined)),
            ("fa", "online-format:image"),
            ("fo", "json"),
            ("c", String(pageSize)),
            ("sp", String(page)),
            ("at", "results,pagination"),
        ]), provider: .libraryOfCongress)
        let records = json["results"] as? [JSON] ?? []
        var works: [ArtWork] = []
        for record in records {
            // Only items the Library itself marks free to use. The rights statement is usually inside "item".
            let item = record["item"] as? JSON ?? [:]
            let rights = [record, item]
                .flatMap { $0.strings("rights_advisory") + $0.strings("rights_information") + $0.strings("rights") }
                .joined(separator: " ").lowercased()
            let formats = record.strings("original_format").joined(separator: " ").lowercased()
            // Groups and collections only have a placeholder drawing, not a photo.
            let photos = record.strings("image_url").filter { address in
                let path = address.split(separator: "#").first.map(String.init)?.lowercased() ?? ""
                return path.hasSuffix(".jpg") || path.hasSuffix(".jpeg") || path.hasSuffix(".png")
            }
            guard rights.contains("no known restrictions"),
                  !formats.contains("collection"), !formats.contains("web page"),
                  let id = record.string("id"),
                  let images = Self.locImages(photos),
                  images.largestWidth >= 1000
            else { continue }
            let key = id.split(separator: "/").last.map(String.init) ?? id
            works.append(ArtWork(
                id: "loc:\(key)",
                provider: .libraryOfCongress,
                title: record.string("title") ?? "Untitled",
                artist: record.strings("contributor").first.map { $0.capitalized },
                date: record.string("date"),
                type: record.strings("original_format").first?.capitalized,
                category: record.strings("partof").first?.capitalized,
                subjects: record.strings("subject").map { $0.capitalized },
                medium: nil,
                creditLine: "Library of Congress, Prints and Photographs Division",
                rights: "No known restrictions on publication (Library of Congress)",
                pageURL: record.string("url") ?? id,
                imageURLs: images.bestFirst,
                previewURL: images.medium,
                thumbnailURL: images.small
            ))
        }
        let next = (json["pagination"] as? JSON)?["next"]
        return ArtPage(works: works, skipped: records.count - works.count, hasMore: next is String)
    }

    /// The Library lists each size as "address#h=1024&w=680".
    private static func locImages(_ addresses: [String]) -> (bestFirst: [String], largestWidth: Int, medium: String, small: String)? {
        let sized: [(url: String, width: Int)] = addresses.compactMap { address in
            let parts = address.split(separator: "#", maxSplits: 1)
            guard let base = parts.first else { return nil }
            var width = 0
            if parts.count > 1 {
                for pair in parts[1].split(separator: "&") where pair.hasPrefix("w=") {
                    width = Int(pair.dropFirst(2)) ?? 0
                }
            }
            return (String(base), width)
        }
        guard !sized.isEmpty else { return nil }
        let bySize = sized.sorted { $0.width > $1.width }
        let medium = sized.filter { $0.width >= 600 }.min { $0.width < $1.width } ?? bySize[0]
        let small = sized.filter { $0.width >= 300 }.min { $0.width < $1.width } ?? medium
        return (bySize.map(\.url), bySize[0].width, medium.url, small.url)
    }

    // MARK: - NASA Image and Video Library (images-api.nasa.gov)

    private static func searchNASA(_ query: ArtQuery, page: Int) async throws -> ArtPage {
        guard let text = nonEmpty(query.text) else { throw ArtCatalogError.needsSearchText }
        let json = try await getJSON(url("https://images-api.nasa.gov/search", [
            ("q", text),
            ("photographer", nonEmpty(query.artist)),
            ("media_type", "image"),
            ("page", String(page)),
            ("page_size", String(pageSize)),
        ]), provider: .nasa)
        let collection = json["collection"] as? JSON ?? [:]
        let records = collection["items"] as? [JSON] ?? []
        var works: [ArtWork] = []
        for record in records {
            guard let data = (record["data"] as? [JSON])?.first, let nasaID = data.string("nasa_id") else { continue }
            let credits = [data.string("photographer"), data.string("secondary_creator"), data.string("description")]
                .compactMap { $0 }.joined(separator: " ").lowercased()
            // NASA's own media isn't under copyright, but some photos in the library are from news agencies.
            let thirdParty = ["©", "copyright", "getty", "ap photo", "reuters", "afp", "used with permission"]
            guard !thirdParty.contains(where: { credits.contains($0) }) else { continue }
            let encoded = nasaID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? nasaID
            let base = "https://images-assets.nasa.gov/image/\(encoded)/\(encoded)"
            let listed = (record["links"] as? [JSON])?.first?.string("href")
            works.append(ArtWork(
                id: "nasa:\(nasaID)",
                provider: .nasa,
                title: data.string("title") ?? nasaID,
                artist: data.string("photographer") ?? data.string("secondary_creator"),
                date: data.string("date_created").map { String($0.prefix(10)) },
                type: "Photograph",
                category: data.string("center").map { "NASA \($0)" },
                subjects: data.strings("keywords"),
                medium: nil,
                creditLine: "NASA",
                rights: "NASA media, not subject to copyright in the United States",
                pageURL: "https://images.nasa.gov/details/\(encoded)",
                imageURLs: ["\(base)~orig.jpg", "\(base)~large.jpg"] + [listed].compactMap { $0 },
                previewURL: "\(base)~medium.jpg",
                thumbnailURL: listed ?? "\(base)~thumb.jpg"
            ))
        }
        let links = collection["links"] as? [JSON] ?? []
        return ArtPage(works: works, skipped: records.count - works.count, hasMore: links.contains { $0.string("rel") == "next" })
    }

    // MARK: - Flickr Commons (api.flickr.com)

    /// Flickr license numbers that mean free to use: no known copyright restrictions (the Commons),
    /// United States Government Work, CC0, and Public Domain Mark.
    private static let flickrLicenses: [String: String] = [
        "7": "No known copyright restrictions (Flickr Commons)",
        "8": "United States Government Work",
        "9": "Public domain dedication (CC0)",
        "10": "Public Domain Mark",
    ]

    private static func searchFlickr(_ query: ArtQuery, page: Int, userID: String?) async throws -> ArtPage {
        let key = (UserDefaults.standard.string(forKey: SettingsKey.flickrAPIKey) ?? "").trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { throw ArtCatalogError.needsFlickrKey }
        let json = try await getJSON(url("https://api.flickr.com/services/rest/", [
            ("method", "flickr.photos.search"),
            ("api_key", key),
            ("is_commons", "true"),
            ("user_id", userID),
            ("text", nonEmpty(query.combined)),
            ("license", flickrLicenses.keys.sorted().joined(separator: ",")),
            ("extras", "license,owner_name,tags,date_taken,url_m,url_z,url_l,url_h,url_k,url_o"),
            ("sort", query.isEmpty ? "interestingness-desc" : "relevance"),
            ("media", "photos"),
            ("per_page", String(pageSize)),
            ("page", String(page)),
            ("format", "json"),
            ("nojsoncallback", "1"),
        ]), provider: .flickrCommons)
        if json.string("stat") == "fail" {
            throw ArtCatalogError.service(json.string("message").map { "Flickr: \($0)" } ?? String(localized: "The Flickr search failed."))
        }
        let photos = json["photos"] as? JSON ?? [:]
        let records = photos["photo"] as? [JSON] ?? []
        var works: [ArtWork] = []
        for record in records {
            guard let license = record.string("license"), let rights = flickrLicenses[license],
                  let id = record.string("id"), let owner = record.string("owner")
            else { continue }
            let sizes = ["url_o", "url_k", "url_h", "url_l"].compactMap { record.string($0) }
            guard !sizes.isEmpty else { continue }
            works.append(ArtWork(
                id: "flickr:\(id)",
                provider: .flickrCommons,
                title: nonEmpty(record.string("title") ?? "") ?? "Untitled",
                artist: record.string("ownername"),
                date: record.string("datetaken").map { String($0.prefix(10)) },
                type: "Photograph",
                category: record.string("ownername"),
                subjects: (record.string("tags") ?? "").split(separator: " ").prefix(12).map(String.init),
                medium: nil,
                creditLine: record.string("ownername").map { "\($0), via Flickr Commons" },
                rights: rights,
                pageURL: "https://www.flickr.com/photos/\(owner)/\(id)",
                imageURLs: sizes,
                previewURL: record.string("url_l") ?? record.string("url_z") ?? sizes.last,
                thumbnailURL: record.string("url_m") ?? record.string("url_z") ?? sizes.last
            ))
        }
        let pages = photos.int("pages") ?? page
        return ArtPage(works: works, skipped: records.count - works.count, hasMore: page < pages)
    }
}

// MARK: - Reading loosely typed JSON

private extension Dictionary where Key == String, Value == Any {
    func string(_ key: String) -> String? {
        switch self[key] {
        case let text as String:
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case let number as NSNumber:
            return number.stringValue
        case let list as [Any]:
            return list.compactMap { $0 as? String }.first { !$0.isEmpty }
        default:
            return nil
        }
    }

    /// A list of strings, or a single string as a list of one.
    func strings(_ key: String) -> [String] {
        switch self[key] {
        case let list as [Any]:
            return list.compactMap { $0 as? String }.filter { !$0.isEmpty }
        case let text as String:
            return text.isEmpty ? [] : [text]
        default:
            return []
        }
    }

    func int(_ key: String) -> Int? {
        switch self[key] {
        case let number as NSNumber: return number.intValue
        case let text as String: return Int(text)
        default: return nil
        }
    }

    func bool(_ key: String) -> Bool {
        switch self[key] {
        case let flag as Bool: return flag
        case let number as NSNumber: return number.boolValue
        case let text as String: return text == "true" || text == "1"
        default: return false
        }
    }
}
