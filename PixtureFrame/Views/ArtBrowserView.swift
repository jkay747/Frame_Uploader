import AppKit
import SwiftUI

/// Search public-domain collections, narrow the results by type, category, subject and artist, and
/// pick works to add to the upload list or to save as a local album.
struct ArtBrowserView: View {
    /// Called with the picked works when the user adds them to the upload list.
    let onAdd: ([ArtWork]) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var albums = ArtAlbumStore.shared

    @State private var provider: ArtProvider = .artInstitute
    @State private var text = ""
    @State private var artist = ""
    /// Set by a Flickr idea: only that Commons member's photos.
    @State private var flickrUserID: String?
    @State private var flickrUserName: String?

    @State private var works: [ArtWork] = []
    @State private var page = 0
    @State private var hasMore = false
    @State private var skipped = 0
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var searchTask: Task<Void, Never>?

    @State private var typeFilter: String?
    @State private var categoryFilter: String?
    @State private var subjectFilter: String?
    @State private var artistFilter: String?

    /// Picked works, in the order they were picked; kept across searches.
    @State private var picked: [ArtWork] = []
    @State private var detail: ArtWork?
    @State private var namingAlbum = false
    @State private var newAlbumName = ""
    @State private var notice: String?
    @State private var loader = AlbumThumbnailLoader()

    private var pickedIDs: Set<String> { Set(picked.map(\.id)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            searchBar
            filterBar
            Divider()
            content
            Divider()
            bottomBar
        }
        .padding(16)
        .frame(minWidth: 860, idealWidth: 980, minHeight: 600, idealHeight: 720)
        .task {
            if works.isEmpty, let start = ArtPreset.preset("impressionism") { use(start) }
        }
        .onDisappear { searchTask?.cancel() }
        .sheet(item: $detail) { work in
            ArtWorkDetailView(
                work: work,
                isPicked: pickedIDs.contains(work.id),
                loader: loader,
                onTogglePick: { toggle(work) }
            )
        }
        .alert("New Art Album", isPresented: $namingAlbum) {
            TextField("Album name", text: $newAlbumName)
            Button("Create") { saveNewAlbum() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The album appears in Connected Albums, where you can refresh it on the TV, preview it, or give it days of the week.")
        }
    }

    // MARK: - Search

    private var searchBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Picker("Collection", selection: $provider) {
                    ForEach(ArtProvider.browsable) { provider in
                        Label(provider.name, systemImage: provider.systemImage).tag(provider)
                    }
                }
                .labelsHidden()
                .frame(width: 230)
                .onChange(of: provider) { _, _ in
                    flickrUserID = nil
                    flickrUserName = nil
                }
                TextField("Keywords, e.g. waves, Paris, moon", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { search() }
                TextField("Artist or photographer", text: $artist)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                    .onSubmit { search() }
                Button("Search", action: search)
                Menu {
                    ForEach(ArtPreset.all) { preset in
                        Button("\(preset.name) — \(preset.provider.name)") { use(preset) }
                    }
                } label: {
                    Label("Ideas", systemImage: "lightbulb")
                }
                .fixedSize()
                .help("Ready-made searches")
            }
            HStack(spacing: 6) {
                Text(provider.blurb)
                if let flickrUserName {
                    Text("Only \(flickrUserName).").fontWeight(.semibold)
                    Button("Show All Commons") {
                        flickrUserID = nil
                        self.flickrUserName = nil
                        search()
                    }
                    .buttonStyle(.link)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func use(_ preset: ArtPreset) {
        provider = preset.provider
        text = preset.query.text
        artist = preset.query.artist
        // Set after the provider, whose change clears these.
        DispatchQueue.main.async {
            flickrUserID = preset.flickrUserID
            flickrUserName = preset.flickrUserID == nil ? nil : preset.name
            search()
        }
    }

    private func search() {
        works = []
        page = 0
        skipped = 0
        hasMore = false
        typeFilter = nil
        categoryFilter = nil
        subjectFilter = nil
        artistFilter = nil
        loadNextPage()
    }

    private func loadNextPage() {
        searchTask?.cancel()
        let provider = provider
        let query = ArtQuery(text: text, artist: artist)
        let userID = flickrUserID
        let next = page + 1
        loading = true
        errorMessage = nil
        searchTask = Task {
            do {
                let result = try await ArtCatalog.search(provider, query: query, page: next, flickrUserID: userID)
                guard !Task.isCancelled else { return }
                let known = Set(works.map(\.id))
                works += result.works.filter { !known.contains($0.id) }
                skipped += result.skipped
                hasMore = result.hasMore
                page = next
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
            }
            loading = false
        }
    }

    // MARK: - Filters

    private struct Facet: Identifiable {
        let value: String
        let count: Int
        var id: String { value }
    }

    private func facets(_ values: (ArtWork) -> [String]) -> [Facet] {
        var counts: [String: Int] = [:]
        for work in works {
            for value in Set(values(work)) where !value.isEmpty { counts[value, default: 0] += 1 }
        }
        return counts.map { Facet(value: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.value.localizedCaseInsensitiveCompare($1.value) == .orderedAscending }
            .prefix(60)
            .map { $0 }
    }

    private var shown: [ArtWork] {
        works.filter { work in
            (typeFilter == nil || work.type == typeFilter)
                && (categoryFilter == nil || work.category == categoryFilter)
                && (subjectFilter == nil || work.subjects.contains(subjectFilter!))
                && (artistFilter == nil || work.artist == artistFilter)
        }
    }

    private var filterBar: some View {
        HStack(spacing: 10) {
            facetMenu(String(localized: "Type"), facets { [$0.type].compactMap { $0 } }, $typeFilter)
            facetMenu(String(localized: "Category"), facets { [$0.category].compactMap { $0 } }, $categoryFilter)
            facetMenu(String(localized: "Subject"), facets(\.subjects), $subjectFilter)
            facetMenu(String(localized: "Artist"), facets { [$0.artist].compactMap { $0 } }, $artistFilter)
            Spacer()
            if !works.isEmpty {
                Text(countLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Select All Shown") {
                    let ids = pickedIDs
                    picked += shown.filter { !ids.contains($0.id) }
                }
                .disabled(shown.allSatisfy { pickedIDs.contains($0.id) })
            }
        }
        .controlSize(.small)
    }

    private var countLine: String {
        var line = shown.count == works.count ? String(localized: "\(works.count) works") : String(localized: "\(shown.count) of \(works.count) works")
        if skipped > 0 { line += " · " + String(localized: "\(skipped) left out (not free to use or no image)") }
        return line
    }

    private func facetMenu(_ title: String, _ values: [Facet], _ selection: Binding<String?>) -> some View {
        Menu {
            Button("Any") { selection.wrappedValue = nil }
            Divider()
            ForEach(values) { facet in
                Button("\(facet.value) (\(facet.count))") { selection.wrappedValue = facet.value }
            }
        } label: {
            Text(selection.wrappedValue.map { "\(title): \($0)" } ?? "\(title): \(String(localized: "Any"))")
                .lineLimit(1)
        }
        .frame(maxWidth: 200)
        .fixedSize(horizontal: selection.wrappedValue == nil, vertical: false)
        .disabled(values.isEmpty)
        .help("Narrow the results. Choices come from the results loaded so far.")
    }

    // MARK: - Results

    @ViewBuilder
    private var content: some View {
        if works.isEmpty {
            VStack(spacing: 12) {
                if loading {
                    ProgressView()
                    Text("Searching \(provider.name)…").foregroundStyle(.secondary)
                } else if let errorMessage {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.orange)
                    Text(errorMessage)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 460)
                    if provider.needsAPIKey {
                        SettingsLink { Text("Open Settings…") }
                    }
                } else if page > 0 {
                    Image(systemName: "magnifyingglass").font(.largeTitle).foregroundStyle(.secondary)
                    Text("No free-to-use works found. Try other words or another collection.")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 210), spacing: 12)], spacing: 14) {
                    ForEach(shown) { work in
                        ArtWorkCell(work: work, isPicked: pickedIDs.contains(work.id), loader: loader) {
                            detail = work
                        }
                        .onTapGesture { toggle(work) }
                        .contextMenu {
                            Button(pickedIDs.contains(work.id) ? "Unselect" : "Select") { toggle(work) }
                            Button("Show Details…") { detail = work }
                            if let page = work.pageURL.flatMap(URL.init(string:)) {
                                Link("Open on \(work.institution) Website", destination: page)
                            }
                        }
                    }
                }
                .padding(4)

                if hasMore || loading || errorMessage != nil {
                    HStack(spacing: 10) {
                        if loading {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("Load More", action: loadNextPage)
                        }
                        if let errorMessage, !loading {
                            Text(errorMessage).font(.caption).foregroundStyle(.orange)
                        }
                    }
                    .padding(.vertical, 12)
                }
            }
        }
    }

    private func toggle(_ work: ArtWork) {
        if let index = picked.firstIndex(of: work) {
            picked.remove(at: index)
        } else {
            picked.append(work)
        }
    }

    // MARK: - Bottom bar

    private var bottomBar: some View {
        HStack(spacing: 10) {
            if let notice {
                Label(notice, systemImage: "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } else {
                Text(picked.isEmpty ? "Click works to select them." : "\(picked.count) selected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !picked.isEmpty {
                Button("Clear Selection") { picked = [] }
                    .buttonStyle(.link)
                    .font(.caption)
            }
            Spacer()
            Menu("Save to Album") {
                Button("New Album…") {
                    newAlbumName = defaultAlbumName
                    namingAlbum = true
                }
                if !albums.albums.isEmpty {
                    Divider()
                    ForEach(albums.albums) { album in
                        Button("\(album.name) (\(album.works.count))") {
                            let added = albums.add(picked, to: album.id)
                            notice = String(localized: "Added \(added) to “\(album.name)”.")
                            picked = []
                        }
                    }
                }
            }
            .fixedSize()
            .disabled(picked.isEmpty)
            .help("Keep these works as a local album that you can refresh, preview and schedule in Connected Albums")
            Button {
                onAdd(picked)
                dismiss()
            } label: {
                Text(picked.isEmpty ? "Add to Upload List" : "Add \(picked.count) to Upload List")
            }
            .buttonStyle(.borderedProminent)
            .disabled(picked.isEmpty)
            .keyboardShortcut(.defaultAction)
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }

    private var defaultAlbumName: String {
        if let preset = ArtPreset.all.first(where: { $0.provider == provider && $0.query.text == text && $0.query.artist == artist }) {
            return preset.name
        }
        let query = ArtQuery(text: text, artist: artist).combined
        return query.isEmpty ? provider.name : query.capitalized
    }

    private func saveNewAlbum() {
        let album = albums.createAlbum(named: newAlbumName, with: picked)
        notice = String(localized: "Saved \(album.works.count) works as “\(album.name)”. It's in Connected Albums.")
        picked = []
    }
}

// MARK: - Cells

private struct ArtWorkCell: View {
    let work: ArtWork
    let isPicked: Bool
    let loader: AlbumThumbnailLoader
    let onInfo: () -> Void

    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Rectangle()
                .fill(Color.secondary.opacity(0.12))
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let image {
                        Image(nsImage: image).resizable().scaledToFill()
                    } else if failed {
                        Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.secondary)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay {
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(Color.accentColor, lineWidth: isPicked ? 3 : 0)
                }
                .overlay(alignment: .topLeading) {
                    if isPicked {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(Color.white, Color.accentColor)
                            .padding(5)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    Button(action: onInfo) {
                        Image(systemName: "info.circle.fill")
                            .font(.title3)
                            .foregroundStyle(Color.white, Color.black.opacity(0.5))
                    }
                    .buttonStyle(.plain)
                    .padding(5)
                    .help("Details and credit")
                }
            Text(work.title)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.tail)
            Text([work.artist, work.date].compactMap { $0 }.joined(separator: ", "))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
        .help(work.attribution)
        .task(id: work.id) {
            image = await loader.thumbnail(for: .art(work), size: .small)
            failed = image == nil
        }
    }
}

/// One work, larger, with everything known about it and its credit line.
struct ArtWorkDetailView: View {
    let work: ArtWork
    let isPicked: Bool
    let loader: AlbumThumbnailLoader
    /// Button titles for when the work is picked and when it isn't.
    var pickLabels: (picked: String, notPicked: String) = (String(localized: "Unselect"), String(localized: "Select"))
    let onTogglePick: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            ZStack {
                Color.black.opacity(0.85)
                if let image {
                    Image(nsImage: image).resizable().scaledToFit()
                } else if failed {
                    Label("Couldn't load this image.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.white.opacity(0.8))
                } else {
                    ProgressView().tint(.white)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .frame(minWidth: 420, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity)

            VStack(alignment: .leading, spacing: 10) {
                Text(work.title).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
                    row(String(localized: "Artist"), work.artist)
                    row(String(localized: "Date"), work.date)
                    row(String(localized: "Type"), work.type)
                    row(String(localized: "Category"), work.category)
                    row(String(localized: "Medium (materials)", defaultValue: "Medium", comment: "What an artwork is made with, such as oil on canvas"), work.medium)
                    row(String(localized: "Subjects"), work.subjects.isEmpty ? nil : work.subjects.prefix(12).joined(separator: ", "))
                    row(String(localized: "Source"), work.institution)
                    row(String(localized: "Credit"), work.creditLine)
                    row(String(localized: "Rights"), work.rights)
                }
                .font(.callout)
                if let page = work.pageURL.flatMap(URL.init(string:)) {
                    Link("Open on \(work.institution) Website", destination: page)
                }
                Button("Copy Credit Line") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(work.attribution, forType: .string)
                }
                .buttonStyle(.link)
                Spacer()
                HStack {
                    Button(isPicked ? pickLabels.picked : pickLabels.notPicked) {
                        onTogglePick()
                        dismiss()
                    }
                    Spacer()
                    Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
            .frame(width: 300)
        }
        .padding(16)
        .frame(minWidth: 820, minHeight: 520)
        .task(id: work.id) {
            image = await loader.thumbnail(for: .art(work), size: .small)
            if let large = await loader.thumbnail(for: .art(work), size: .large) {
                image = large
            } else if image == nil {
                failed = true
            }
        }
    }

    @ViewBuilder
    private func row(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            GridRow {
                Text(label).foregroundStyle(.secondary)
                Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
