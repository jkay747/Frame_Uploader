import SwiftUI

/// One saved picture, or a placeholder while there isn't one. Looks again when something new is saved.
struct SavedPictureImage: View {
    /// The first of these on disk is shown.
    let urls: [URL]

    @ObservedObject private var saved = SavedPictures.shared
    @State private var image: CGImage?
    @State private var loaded: [URL] = []

    private struct Key: Hashable {
        var urls: [URL]
        var version: Int
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(Color.secondary.opacity(0.12))
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                } else {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .task(id: Key(urls: urls, version: loaded == urls ? -1 : saved.version)) {
                guard loaded != urls else { return }
                let found = await SavedPictures.image(at: urls)
                guard !Task.isCancelled else { return }
                image = found
                if found != nil { loaded = urls }
            }
    }
}

/// What was last on every TV and frame, from the copies kept on this Mac. Shown in the main window while its photo
/// list is empty, so it's there as soon as the app opens, with or without a TV. Until there's something to show,
/// it's `welcome` instead.
struct LastSeenView<Welcome: View, AddBar: View>: View {
    let onOpenTVPhotos: () -> Void
    @ViewBuilder let welcome: Welcome
    /// The ways to add photos, above the list.
    @ViewBuilder let addBar: AddBar

    @ObservedObject private var tvStore = TVStore.shared
    @ObservedObject private var displayStore = DisplayStore.shared
    @ObservedObject private var saved = SavedPictures.shared

    var body: some View {
        let places = self.places
        if places.contains(where: { !$0.pictures.isEmpty }) {
            VStack(spacing: 0) {
                addBar
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        ForEach(places) { place in
                            LastSeenSection(place: place, onSelect: { select(place) }, onOpenTVPhotos: onOpenTVPhotos)
                        }
                    }
                    .padding(16)
                }
            }
        } else {
            welcome
        }
    }

    /// The one the window works with first, then the rest in the order of the menu.
    private var places: [LastSeenPlace] {
        let tvs = tvStore.locations.flatMap { tvStore.tvs(in: $0.id) }.filter { !$0.host.isEmpty }.map(place(for:))
        let frames = displayStore.displays.map(place(for:))
        let all = tvs + frames
        return all.filter(\.isSelected) + all.filter { !$0.isSelected }
    }

    private func place(for tv: FrameTV) -> LastSeenPlace {
        let index = TVPhotoIndex.shared
        let snapshot = index.snapshot(for: tv.id)
        return LastSeenPlace(
            id: tv.id,
            isTV: true,
            name: tv.name,
            location: tvStore.locations.count > 1 ? tvStore.location(tv.locationID)?.name : nil,
            systemImage: "tv",
            isSelected: displayStore.activeFrame == nil && tv.id == tvStore.activeTVID,
            // Not known until the first check has finished.
            isAnswering: tvStore.lastNetworkCheck == nil ? nil : tvStore.reachable.contains(tv.id),
            asOf: snapshot?.updatedAt,
            pictures: (snapshot?.photos ?? [])
                .sorted { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }
                .map { .init(id: $0.id, urls: [index.thumbnailURL($0.id, tvID: tv.id)], name: nil, isOnScreen: $0.id == snapshot?.onScreen) }
        )
    }

    private func place(for display: SavedDisplay) -> LastSeenPlace {
        let records = displayStore.records(for: display.id).sorted { $0.sentAt > $1.sentAt }
        return LastSeenPlace(
            id: display.id,
            isTV: false,
            name: display.destinationLabel,
            location: nil,
            systemImage: display.kind.systemImage,
            isSelected: display.id == displayStore.activeFrameID,
            isAnswering: nil,
            asOf: records.isEmpty ? nil : max(records[0].sentAt, display.lastChangedAt ?? .distantPast),
            pictures: records.map {
                .init(
                    id: $0.remoteID,
                    urls: SavedPictures.frameURLs(display.id, item: $0.remoteID),
                    name: $0.name,
                    isOnScreen: display.kind.showsOneImage && $0.remoteID == display.currentItemID
                )
            }
        )
    }

    private func select(_ place: LastSeenPlace) {
        if place.isTV {
            displayStore.selectFrame(nil)
            tvStore.select(place.id)
        } else {
            displayStore.selectFrame(place.id)
        }
    }
}

/// A TV or frame and what was last on it.
private struct LastSeenPlace: Identifiable {
    struct Picture: Identifiable {
        var id: String
        var urls: [URL]
        var name: String?
        var isOnScreen: Bool
    }

    var id: UUID
    var isTV: Bool
    var name: String
    var location: String?
    var systemImage: String
    var isSelected: Bool
    /// Nil when it isn't known.
    var isAnswering: Bool?
    var asOf: Date?
    var pictures: [Picture]
}

private struct LastSeenSection: View {
    let place: LastSeenPlace
    let onSelect: () -> Void
    let onOpenTVPhotos: () -> Void

    @State private var showsAll = false
    private static let few = 12

    /// The picture on screen first, so it's never among the hidden ones.
    private var pictures: [LastSeenPlace.Picture] {
        let all = place.pictures.filter(\.isOnScreen) + place.pictures.filter { !$0.isOnScreen }
        return showsAll ? all : Array(all.prefix(Self.few))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: place.systemImage)
                Text(place.name).font(.headline)
                if let location = place.location {
                    Text(location).foregroundStyle(.secondary)
                }
                Spacer()
                if place.pictures.count > Self.few {
                    Button(showsAll ? String(localized: "Show Fewer") : String(localized: "Show All")) { showsAll.toggle() }
                }
                if !place.isSelected {
                    Button("Select", action: onSelect)
                        .help("Work with this one: photos you add go here")
                } else if place.isTV {
                    Button("Photos on TV", action: onOpenTVPhotos)
                        .help("See what's on the TV and what's waiting to upload, and delete photos from the TV")
                }
            }
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !place.pictures.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130, maximum: 200), spacing: 10)], spacing: 10) {
                    ForEach(pictures) { picture in
                        SavedPictureImage(urls: picture.urls)
                            .aspectRatio(16.0 / 9.0, contentMode: .fit)
                            .overlay(alignment: .bottomLeading) {
                                if picture.isOnScreen {
                                    Text("Last on screen")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(.thinMaterial, in: Capsule())
                                        .padding(5)
                                }
                            }
                            .help(picture.name ?? "")
                    }
                }
            }
        }
    }

    private var detail: String {
        guard let asOf = place.asOf else {
            return place.isTV
                ? String(localized: "Nothing saved yet. PixtureFrame keeps a copy of what's on it the next time it answers.")
                : String(localized: "Nothing sent here yet")
        }
        let count = place.pictures.count
        let date = asOf.formatted(date: .abbreviated, time: .shortened)
        var text = String(localized: "\(count) pictures, as of \(date).")
        if place.isAnswering == false {
            text += " " + String(localized: "It isn't answering now, so this is what was last on it.")
        }
        return text
    }
}
