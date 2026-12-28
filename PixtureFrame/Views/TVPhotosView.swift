import SwiftUI

/// Two lists in one window: what's in My Photos on the TV (where photos can be deleted),
/// and the photos in the main window that haven't gone to the TV yet.
struct TVPhotosView: View {
    enum Tab: Hashable {
        case onTV, toUpload
    }

    @EnvironmentObject private var coordinator: UploadCoordinator
    @ObservedObject private var browser = TVPhotoBrowser.shared
    @Environment(\.dismiss) private var dismiss

    @State private var tab: Tab = .onTV
    /// Photos waiting for the user to confirm they should be deleted.
    @State private var pendingDelete: [TVPhotoBrowser.Photo] = []

    private var tvTitle: String {
        TVStore.shared.hasSeveralTVs ? "“\(TVStore.shared.activeTV.name)”" : String(localized: "the TV")
    }

    private var waitingItems: [PhotoItem] {
        coordinator.items.filter { $0.isIncluded && $0.status != .uploaded && $0.status != .alreadyOnTV }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("", selection: $tab) {
                Text(browser.hasLoaded ? "On \(tvTitle) (\(browser.photos.count))" : "On \(tvTitle)").tag(Tab.onTV)
                Text("To Upload (\(waitingItems.count))").tag(Tab.toUpload)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 360)
            .frame(maxWidth: .infinity)

            switch tab {
            case .onTV: onTVContent
            case .toUpload: toUploadContent
            }

            Divider()
            bottomBar
        }
        .padding(20)
        .frame(minWidth: 760, idealWidth: 860, minHeight: 600, idealHeight: 680)
        .task {
            // Shows the saved list for this TV straight away, then reads the TV if nothing else is.
            if !coordinator.isBusy { browser.reload() } else { browser.showSavedList() }
        }
        .onDisappear { browser.stopLoading() }
        .onChange(of: coordinator.isBusy) { _, busy in
            // An upload or refresh just finished: show what it changed.
            if !busy { browser.reload() }
        }
        .alert(
            deleteTitle,
            isPresented: Binding(get: { !pendingDelete.isEmpty }, set: { if !$0 { pendingDelete = [] } })
        ) {
            Button("Delete", role: .destructive) {
                let ids = Set(pendingDelete.map(\.id))
                pendingDelete = []
                Task { await browser.delete(ids) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deleteMessage)
        }
    }

    // MARK: - On the TV

    @ViewBuilder
    private var onTVContent: some View {
        if browser.photos.isEmpty {
            VStack(spacing: 12) {
                if browser.phase == .loading {
                    ProgressView()
                    Text(browser.statusText).foregroundStyle(.secondary)
                } else if coordinator.isBusy && !browser.hasLoaded {
                    Image(systemName: "clock").font(.largeTitle).foregroundStyle(.secondary)
                    Text("An upload is running. Refresh this list when it's done.")
                        .foregroundStyle(.secondary)
                } else if browser.hasLoaded {
                    Image(systemName: "photo.on.rectangle").font(.largeTitle).foregroundStyle(.secondary)
                    Text("My Photos on the TV is empty.").foregroundStyle(.secondary)
                } else if let error = browser.errorMessage {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.orange)
                    Text(error)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Try Again") { browser.reload() }
                }
            }
            .padding(30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 240), spacing: 12)], spacing: 14) {
                    ForEach(browser.photos) { photo in
                        TVPhotoCell(
                            photo: photo,
                            image: browser.thumbnails[photo.id],
                            isSelected: browser.selection.contains(photo.id),
                            isLoading: browser.phase == .loading
                        )
                        .onTapGesture { toggle(photo.id) }
                        .contextMenu {
                            Button(browser.selection.contains(photo.id) ? "Deselect" : "Select") { toggle(photo.id) }
                            Divider()
                            Button("Delete from TV…", role: .destructive) { pendingDelete = [photo] }
                                .disabled(!canChangeTV)
                        }
                    }
                }
                .padding(4)
            }
        }
    }

    private func toggle(_ id: String) {
        if browser.selection.contains(id) {
            browser.selection.remove(id)
        } else {
            browser.selection.insert(id)
        }
    }

    /// Deleting needs the TV to itself: not while an upload, a refresh or the list is busy with it.
    private var canChangeTV: Bool {
        !coordinator.isBusy && browser.phase != .deleting
    }

    private var deleteTitle: String {
        let count = pendingDelete.count
        return count == 1 ? String(localized: "Delete this photo from the TV?") : String(localized: "Delete \(count) photos from the TV?")
    }

    private var deleteMessage: String {
        var lines = [String(localized: "They'll be removed from My Photos on the TV. This can't be undone, but you can upload them again.")]
        let fromAlbums = pendingDelete.filter { !$0.albumTitles.isEmpty }.count
        if fromAlbums > 0 {
            lines.append(fromAlbums == pendingDelete.count
                ? String(localized: "These photos are in a connected album, so the next refresh will send them again unless you take them out of the album.")
                : String(localized: "\(fromAlbums) of them are in a connected album, so the next refresh will send them again unless you take them out of the album."))
        }
        return lines.joined(separator: "\n\n")
    }

    // MARK: - To upload

    @ViewBuilder
    private var toUploadContent: some View {
        if waitingItems.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "checkmark.circle").font(.largeTitle).foregroundStyle(.secondary)
                Text(coordinator.items.isEmpty
                     ? "No photos are waiting. Add folders or albums in the main window."
                     : "Everything in the main window is on the TV.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 240), spacing: 12)], spacing: 14) {
                    ForEach(waitingItems) { item in
                        WaitingPhotoCell(item: item)
                    }
                }
                .padding(4)
            }
        }
    }

    // MARK: - Bottom bar

    private var bottomBar: some View {
        HStack(spacing: 10) {
            if browser.phase != .idle || coordinator.isWorking {
                ProgressView().controlSize(.small)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(coordinator.isWorking ? coordinator.statusText : browser.statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let error = browser.errorMessage, browser.hasLoaded || browser.phase == .deleting {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()

            if tab == .onTV {
                if !browser.photos.isEmpty {
                    if browser.selection.isEmpty {
                        Button("Select All") { browser.selection = Set(browser.photos.map(\.id)) }
                    } else {
                        Button("Select None") { browser.selection = [] }
                    }
                }
                Button {
                    browser.reload()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(browser.phase != .idle || coordinator.isBusy)
                .help(coordinator.isBusy ? "Wait for the upload to finish" : "Read My Photos from the TV again")

                Button(role: .destructive) {
                    pendingDelete = browser.selectedPhotos
                } label: {
                    let count = browser.selection.count
                    Label(count == 0 ? "Delete…" : "Delete \(count) Photos…", systemImage: "trash")
                }
                .disabled(browser.selection.isEmpty || !canChangeTV)
                .help(coordinator.isBusy ? "Wait for the upload to finish" : "Delete the selected photos from the TV")
            } else {
                Button("Upload \(waitingItems.count) Photos") {
                    coordinator.startUpload()
                }
                .disabled(waitingItems.isEmpty || coordinator.isBusy)
            }

            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
    }
}

private struct TVPhotoCell: View {
    let photo: TVPhotoBrowser.Photo
    let image: NSImage?
    let isSelected: Bool
    let isLoading: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.secondary.opacity(0.15))
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .overlay {
                        if let image {
                            Image(nsImage: image)
                                .resizable()
                                .scaledToFit()
                        } else if isLoading {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "photo").foregroundStyle(.secondary)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 3)
                    }

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : .white)
                    .shadow(radius: 2)
                    .padding(6)
            }

            Text(photo.uploadedName ?? photo.artwork.addedAt.map { String(localized: "Added \($0.formatted(date: .abbreviated, time: .omitted))") } ?? photo.id)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(photo.origin)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
        .help(photo.id)
    }
}

private struct WaitingPhotoCell: View {
    @EnvironmentObject private var coordinator: UploadCoordinator
    let item: PhotoItem
    @State private var preview: PhotoPreview?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.secondary.opacity(0.15))
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .overlay {
                    if let preview {
                        Image(nsImage: preview.image)
                            .resizable()
                            .aspectRatio(16.0 / 9.0, contentMode: .fill)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))

            Text(item.name)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(statusLine)
                .font(.caption)
                .foregroundStyle(item.status.failureReason == nil ? Color.secondary : Color.orange)
                .lineLimit(2)
                .help(item.status.failureReason ?? "")
        }
        .task(id: "\(item.id)|\(item.adjustment.key)") {
            preview = await coordinator.previews.preview(for: item)
        }
    }

    private var statusLine: String {
        switch item.status {
        case .pending: return item.group
        case .waiting: return String(localized: "Waiting")
        case .preparing: return String(localized: "Preparing…")
        case .uploading: return String(localized: "Uploading…")
        case .uploaded, .alreadyOnTV: return String(localized: "On the TV")
        case .failed(let reason): return String(localized: "Didn't upload: \(reason)")
        }
    }
}
