import SwiftUI

/// A window onto one connected album: every photo in it right now, as a scrollable grid of
/// thumbnails. Click a photo to see it larger and step through the album with the arrow keys.
struct AlbumPreviewView: View {
    let source: PhotoSource

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var registry = UploadRegistry.shared
    @AppStorage(SettingsKey.tvHost) private var tvHost = ""

    @State private var items: [PhotoItem] = []
    @State private var albumTitle: String?
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var thumbnailSize: Double = 160
    /// The photo shown large, by its position in `items`.
    @State private var focusedIndex: Int?
    @State private var loader = AlbumThumbnailLoader()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()
            content
            Divider()
            bottomBar
        }
        .padding(20)
        .frame(minWidth: 700, idealWidth: 820, minHeight: 560, idealHeight: 660)
        .task { await load() }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(albumTitle ?? source.title)
                    .font(.headline)
                    .lineLimit(1)
                Text(summaryLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if focusedIndex == nil, !items.isEmpty {
                Image(systemName: "photo").imageScale(.small).foregroundStyle(.secondary)
                Slider(value: $thumbnailSize, in: 100...320)
                    .frame(width: 140)
                    .help("Thumbnail size")
                Image(systemName: "photo").imageScale(.large).foregroundStyle(.secondary)
            }
        }
    }

    private var summaryLine: String {
        var parts = [source.serviceName]
        if loading {
            parts.append("reading the album…")
        } else if errorMessage == nil {
            parts.append("\(items.count) photo\(items.count == 1 ? "" : "s")")
            if !keysOnTV.isEmpty {
                let onTV = items.filter { isOnTV($0) }.count
                parts.append("\(onTV) on the TV")
            }
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if loading {
            VStack(spacing: 10) {
                ProgressView()
                Text("Reading “\(source.title)”…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.orange)
                Text(errorMessage)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try Again") { Task { await load() } }
            }
            .padding(30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if items.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "photo.on.rectangle").font(.largeTitle).foregroundStyle(.secondary)
                Text("This album has no photos.").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let index = focusedIndex, items.indices.contains(index) {
            AlbumPhotoDetail(
                item: items[index],
                position: index + 1,
                total: items.count,
                isOnTV: isOnTV(items[index]),
                loader: loader,
                onPrevious: index > 0 ? { focusedIndex = index - 1 } : nil,
                onNext: index < items.count - 1 ? { focusedIndex = index + 1 } : nil,
                onClose: { focusedIndex = nil }
            )
        } else {
            grid
        }
    }

    private var grid: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: thumbnailSize, maximum: thumbnailSize * 1.4), spacing: 8)],
                    spacing: 8
                ) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        AlbumThumbnailCell(item: item, isOnTV: isOnTV(item), isLeftOut: isLeftOut(item), loader: loader)
                            .id(item.id)
                            .onTapGesture { focusedIndex = index }
                            .help(item.name)
                    }
                }
                .padding(4)
            }
            .onAppear {
                // Coming back from the large view: keep the photo that was showing in sight.
                if let last = lastFocusedID { proxy.scrollTo(last, anchor: .center) }
            }
        }
        .onChange(of: focusedIndex) { _, index in
            if let index, items.indices.contains(index) { lastFocusedID = items[index].id }
        }
    }

    @State private var lastFocusedID: UUID?

    // MARK: - Bottom bar

    private var bottomBar: some View {
        HStack {
            if focusedIndex == nil, !items.isEmpty {
                Text("Click a photo to see it larger.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Task { await load() }
            } label: {
                Label("Reload", systemImage: "arrow.clockwise")
            }
            .disabled(loading)
            .help("Read the album again")
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: - Loading

    private func load() async {
        loading = true
        errorMessage = nil
        focusedIndex = nil
        defer { loading = false }
        do {
            let snapshot = try await SourceStore.currentPhotos(of: source)
            albumTitle = snapshot.title
            items = snapshot.items
        } catch {
            items = []
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - What's on the TV

    /// Album photos this app has on the current TV for this album, by their stable key.
    private var keysOnTV: Set<String> {
        let host = AppSettings.normalizedHost(tvHost)
        guard !host.isEmpty else { return [] }
        return Set(registry.records(for: host, ownedBy: .source(source.id)).compactMap(\.stableKey))
    }

    /// Unticked in "Choose Which Photos Go to the TV", so refreshes leave it off.
    private func isLeftOut(_ item: PhotoItem) -> Bool {
        guard let key = item.origin.stableKey else { return false }
        return SourceStore.shared.source(source.id)?.excludedKeys?.contains(key) ?? false
    }

    private func isOnTV(_ item: PhotoItem) -> Bool {
        guard let key = item.origin.stableKey else { return false }
        return keysOnTV.contains(key)
    }
}

// MARK: - Cells

private struct AlbumThumbnailCell: View {
    let item: PhotoItem
    let isOnTV: Bool
    var isLeftOut = false
    let loader: AlbumThumbnailLoader

    @State private var image: NSImage?
    @State private var failed = false
    @State private var hovering = false

    var body: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.12))
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                } else if failed {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(Color.accentColor.opacity(hovering ? 0.8 : 0), lineWidth: 2)
            }
            .overlay {
                if isLeftOut {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(.black.opacity(0.5))
                        .overlay {
                            Image(systemName: "eye.slash")
                                .foregroundStyle(.white)
                                .help("Left out: refreshes don't send this photo to the TV")
                        }
                }
            }
            .overlay(alignment: .bottomLeading) {
                if isOnTV { OnTVBadge().padding(5) }
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .task(id: item.id) {
                image = await loader.thumbnail(for: item.origin, size: .small)
                failed = image == nil
            }
    }
}

private struct OnTVBadge: View {
    var body: some View {
        Label("On TV", systemImage: "tv")
            .labelStyle(.iconOnly)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .padding(4)
            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
            .help("This photo is on the TV")
    }
}

/// One photo, large, with buttons and arrow keys to move through the album.
private struct AlbumPhotoDetail: View {
    let item: PhotoItem
    let position: Int
    let total: Int
    let isOnTV: Bool
    let loader: AlbumThumbnailLoader
    let onPrevious: (() -> Void)?
    let onNext: (() -> Void)?
    let onClose: () -> Void

    @State private var image: NSImage?
    @State private var failed = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                Color.black.opacity(0.85)
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                } else if failed {
                    Label("Couldn't load this photo.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.white.opacity(0.8))
                } else {
                    ProgressView().controlSize(.large).tint(.white)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .bottomLeading) {
                if isOnTV {
                    Label("On the TV", systemImage: "tv")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(10)
                }
            }

            HStack {
                Button(action: onClose) {
                    Label("All Photos", systemImage: "square.grid.3x3")
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button { onPrevious?() } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(onPrevious == nil)
                .help("Previous photo (←)")
                Text("\(position) of \(total)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 80)
                Button { onNext?() } label: {
                    Image(systemName: "chevron.right")
                }
                .disabled(onNext == nil)
                .help("Next photo (→)")
                Spacer()
                Text(item.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 200, alignment: .trailing)
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.leftArrow) {
            guard let onPrevious else { return .ignored }
            onPrevious()
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard let onNext else { return .ignored }
            onNext()
            return .handled
        }
        .task(id: item.id) {
            failed = false
            // Show the small thumbnail straight away, then swap in the sharper one.
            image = await loader.thumbnail(for: item.origin, size: .small)
            if let large = await loader.thumbnail(for: item.origin, size: .large) {
                image = large
            } else if image == nil {
                failed = true
            }
        }
    }
}

// MARK: - Loading thumbnails

/// Reads album photos at thumbnail size, a few at a time, keeping a bounded cache.
/// Unlike `PreviewLoader` it shows each photo as it is, not cropped to the TV's screen.
final class AlbumThumbnailLoader: @unchecked Sendable {
    enum Size: Int {
        case small = 400
        case large = 2048
    }

    private let cache = NSCache<NSString, NSImage>()
    private let limiter = ConcurrencyLimiter(limit: 6)

    init() {
        cache.countLimit = 600
    }

    func thumbnail(for origin: PhotoOrigin, size: Size) async -> NSImage? {
        let key = "\(Self.key(for: origin))|\(size.rawValue)" as NSString
        if let cached = cache.object(forKey: key) { return cached }

        await limiter.acquire()
        defer { Task { await limiter.release() } }
        guard !Task.isCancelled else { return nil }

        guard let cgImage = try? await PhotoLoader.previewImage(for: origin, maxPixelSize: size.rawValue) else {
            return nil
        }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        cache.setObject(image, forKey: key)
        return image
    }

    private static func key(for origin: PhotoOrigin) -> String {
        if let stable = origin.stableKey { return stable }
        if case .file(let url) = origin { return url.path }
        return "\(origin.hashValue)"
    }
}
