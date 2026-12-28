import AppKit
import SwiftUI

/// Smart Folders: themes learned from photos the user likes, kept fresh from Apple Photos.
/// Everything runs on this Mac.
struct SmartFoldersView: View {
    @EnvironmentObject private var coordinator: UploadCoordinator
    @ObservedObject private var store = SmartFolderStore.shared
    @ObservedObject private var index = LibraryIndex.shared
    @ObservedObject private var tvStore = TVStore.shared
    @ObservedObject private var sources = SourceStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var creating: NewFolderRequest?
    @State private var editing: SmartFolder?
    @State private var reviewing: SmartFolder?
    @State private var deleting: SmartFolder?
    @State private var showingAlbumPicker = false
    @State private var confirmingEraseIndex = false
    @State private var message: String?

    private struct NewFolderRequest: Identifiable {
        let id = UUID()
        let what: String
        let seeds: [SeedInput]
    }

    private var folders: [SmartFolder] { store.folders(for: tvStore.activeTVID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(tvStore.hasSeveralTVs ? "Smart Folders for \(tvStore.activeTV.name)" : "Smart Folders")
                    .font(.headline)
                Text("Pick photos you love and PixtureFrame learns what they have in common, then finds more like them in your Photos library. Matches wait for you to review, or go to the TV on their own, a few a day. Everything is worked out on this Mac; no photos leave it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            indexStatus

            folderList

            HStack {
                Menu {
                    Button("From Ticked Photos in the Window") { newFromWindow() }
                        .disabled(windowSeeds.count < SmartFolderStore.minimumSeeds)
                    Button("From Apple Photos Albums…") { showingAlbumPicker = true }
                    Button("From Photos on the TV") { newFromTV() }
                        .disabled(tvSeeds.count < SmartFolderStore.minimumSeeds)
                } label: {
                    Label("New Smart Folder", systemImage: "plus")
                }
                .fixedSize()
                .help("Learn a theme from \(SmartFolderStore.minimumSeeds) to \(SmartFolderStore.maximumSeeds) photos you like")
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 680, height: 560)
        .task { await index.load() }
        .sheet(item: $creating) { request in
            SmartFolderEditorView(seedsFrom: request.what, seeds: request.seeds, tvID: tvStore.activeTVID) { folder in
                startSearch(folder.id)
            }
        }
        .sheet(item: $editing) { folder in
            SmartFolderEditorView(editing: folder) { changed in
                if changed.checkedThrough == nil { startSearch(changed.id) }
            }
        }
        .sheet(item: $reviewing) { folder in
            SmartFolderReviewView(folderID: folder.id)
                .environmentObject(coordinator)
        }
        .sheet(isPresented: $showingAlbumPicker) {
            AlbumPickerView(title: String(localized: "Choose Albums of Photos You Like"), actionTitle: String(localized: "Use")) { albums in
                newFromAlbums(albums)
            }
        }
        .confirmationDialog(
            "Delete “\(deleting?.name ?? "")”?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { folder in
            Button("Delete and Remove Its Photos from the TV", role: .destructive) { delete(folder, removePhotos: true) }
            Button("Delete and Leave Its Photos on the TV") { delete(folder, removePhotos: false) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Photos in Apple Photos aren't touched either way.")
        }
        .confirmationDialog("Delete the Smart Folders index?", isPresented: $confirmingEraseIndex) {
            Button("Delete Index", role: .destructive) { index.erase() }
        } message: {
            Text("The index of your Photos library is deleted from this Mac. Smart Folders keep their themes and the photos you chose, and the index is made again the next time they look for photos.")
        }
        .alert("Smart Folders", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") {}
        } message: {
            Text(message ?? "")
        }
    }

    // MARK: - Index

    private var indexStatus: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "photo.stack")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(index.statusLine)
                    if let error = index.lastError {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                }
                Spacer()
                if index.isIndexing {
                    Button("Pause") { index.pause() }
                } else {
                    Button(index.count == 0 ? "Index Now" : "Update Index") { index.start() }
                }
                Menu {
                    Button("Delete Index…") { confirmingEraseIndex = true }
                        .disabled(index.count == 0 && !index.isIndexing)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            if index.isIndexing, index.runTotal > 0 {
                ProgressView(value: Double(index.runDone), total: Double(index.runTotal))
            }
            if let reason = ThemeModel.unavailableReason {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Folders

    @ViewBuilder
    private var folderList: some View {
        if folders.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(.secondary)
                Text("No Smart Folders yet")
                    .font(.title3.weight(.semibold))
                Text("Click New Smart Folder and choose \(SmartFolderStore.minimumSeeds) or more photos you'd like more of: ticked photos in the main window, Apple Photos albums, or what's on the TV now.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 420)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(folders) { folder in
                    row(folder)
                        .padding(.vertical, 4)
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
        }
    }

    private func row(_ folder: SmartFolder) -> some View {
        let searching = store.searching[folder.id]
        let source = store.source(for: folder)
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: "sparkles.rectangle.stack")
                .font(.title2)
                .foregroundStyle(Color.accentColor)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(folder.name)
                    .font(.body.weight(.semibold))
                Text(folder.theme.tags.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(detailLine(folder))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let searching {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(searching).font(.caption).foregroundStyle(.secondary)
                    }
                } else if source == nil {
                    Text("Not connected to the TV, so its photos won't be sent.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                Button(folder.waiting.isEmpty ? "Review…" : "Review \(folder.waiting.count)…") { reviewing = folder }
                    .disabled(folder.suggestions.isEmpty)
                HStack(spacing: 6) {
                    if source == nil {
                        Button("Connect") { store.connect(folder) }
                    }
                    Button {
                        startSearch(folder.id)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .help("Look for new matches now")
                    .disabled(searching != nil)
                    Button {
                        editing = folder
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .help("Change the theme or how matches are added")
                    Button {
                        deleting = folder
                    } label: {
                        Image(systemName: "trash")
                    }
                    .help("Delete this Smart Folder")
                    .disabled(searching != nil)
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private func detailLine(_ folder: SmartFolder) -> String {
        var parts: [String] = []
        parts.append(folder.mode == .autoAdd ? String(localized: "Adds up to \(folder.dailyLimit) a day") : String(localized: "You review matches"))
        parts.append(String(localized: "\(folder.added.count) on the TV"))
        if let summary = folder.lastSearchSummary, let date = folder.lastSearch {
            parts.append("\(date.formatted(date: .abbreviated, time: .shortened)): \(summary)")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Actions

    private var windowSeeds: [SeedInput] {
        coordinator.items.filter(\.isIncluded).map { SeedInput(origin: $0.origin) }
    }

    private var tvSeeds: [String] {
        TVPhotoIndex.shared.snapshot(for: tvStore.activeTVID)?.photos.map(\.id) ?? []
    }

    private func newFromWindow() {
        creating = NewFolderRequest(what: String(localized: "the ticked photos in the window"), seeds: windowSeeds)
    }

    private func newFromAlbums(_ albums: [PhotoAlbum]) {
        guard !albums.isEmpty else { return }
        let ids = albums.map(\.id)
        Task {
            let assets = await Task.detached(priority: .userInitiated) {
                ids.flatMap { PhotoLibrary.assets(inAlbum: $0) }
            }.value
            let seeds = assets.map { SeedInput(origin: .library($0.id)) }
            let names = albums.map { "“\($0.title)”" }.joined(separator: ", ")
            // Let the album picker close before the next sheet opens.
            try? await Task.sleep(for: .milliseconds(300))
            creating = NewFolderRequest(what: names, seeds: seeds)
        }
    }

    private func newFromTV() {
        let tvID = tvStore.activeTVID
        let seeds: [SeedInput] = tvSeeds.compactMap { contentID in
            guard let image = TVPhotoIndex.shared.thumbnail(contentID, tvID: tvID)?
                .cgImage(forProposedRect: nil, context: nil, hints: nil)
            else { return nil }
            return SeedInput(key: "tv:" + contentID, image: image)
        }
        guard seeds.count >= SmartFolderStore.minimumSeeds else {
            message = String(localized: "There aren't enough photo previews saved for this TV. Open Photos on TV once so the app can read them, then try again.")
            return
        }
        creating = NewFolderRequest(what: String(localized: "the photos on \(tvStore.activeTV.name)"), seeds: seeds)
    }

    private func startSearch(_ id: UUID) {
        Task {
            do {
                let before = store.folder(id)?.added.count ?? 0
                try await SmartFolderEngine.search(id)
                if let folder = store.folder(id), folder.added.count > before {
                    if let note = await SmartFolderEngine.sendToTV(folder, coordinator: coordinator) {
                        message = note
                    }
                }
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func delete(_ folder: SmartFolder, removePhotos: Bool) {
        Task {
            if let source = store.source(for: folder) {
                if let problem = await coordinator.disconnect(source, removePhotos: removePhotos) {
                    message = problem
                    return
                }
            }
            store.remove(folder.id)
        }
    }
}
