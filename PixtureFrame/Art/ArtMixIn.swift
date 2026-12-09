import Foundation

/// Picks public-domain works at random to mix into the upload list.
enum ArtMixIn {
    static let countRange = 1...50

    /// Where mixed-in art comes from, as stored in `SettingsKey.artMixInSource`.
    enum Source: Hashable {
        case preset(ArtPreset)
        case album(UUID)

        init?(_ raw: String) {
            if raw.hasPrefix("preset:"), let preset = ArtPreset.preset(String(raw.dropFirst(7))) {
                self = .preset(preset)
            } else if raw.hasPrefix("album:"), let id = UUID(uuidString: String(raw.dropFirst(6))) {
                self = .album(id)
            } else {
                return nil
            }
        }

        var rawValue: String {
            switch self {
            case .preset(let preset): return "preset:" + preset.id
            case .album(let id): return "album:" + id.uuidString
            }
        }
    }

    /// Up to `count` works, in random order.
    static func pick(_ count: Int, from raw: String) async throws -> [ArtWork] {
        switch Source(raw) ?? Source(AppSettings.defaultArtMixInSource)! {
        case .album(let id):
            guard let album = ArtAlbumStore.readAlbum(id) else { throw PhotoSourceError.artAlbumMissing }
            return Array(album.works.shuffled().prefix(count))
        case .preset(let preset):
            // A random early page, so each mix differs, while staying with the best matches.
            let page = Int.random(in: 1...3)
            var works = (try? await ArtCatalog.search(preset, page: page).works) ?? []
            if works.count < count, page != 1 {
                works += try await ArtCatalog.search(preset, page: 1).works
            }
            var seen = Set<String>()
            works = works.filter { seen.insert($0.id).inserted }
            return Array(works.shuffled().prefix(count))
        }
    }
}
