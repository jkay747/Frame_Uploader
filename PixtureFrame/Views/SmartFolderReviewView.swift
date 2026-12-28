import SwiftUI

/// The photos a Smart Folder found: tick through the ones waiting, take ones off the TV, or give
/// rejected ones another chance.
struct SmartFolderReviewView: View {
    let folderID: UUID

    @EnvironmentObject private var coordinator: UploadCoordinator
    @ObservedObject private var store = SmartFolderStore.shared
    @Environment(\.dismiss) private var dismiss

    private enum Tab: String, CaseIterable, Identifiable {
        case waiting, added, rejected
        var id: String { rawValue }
        var state: Suggestion.State {
            switch self {
            case .waiting: return .waiting
            case .added: return .added
            case .rejected: return .rejected
            }
        }
    }

    @State private var tab = Tab.waiting
    @State private var ticked: Set<String> = []
    @State private var loader = AlbumThumbnailLoader()
    @State private var thumbnailSize: Double = 160
    @State private var note: String?

    private var folder: SmartFolder? { store.folder(folderID) }

    private var shown: [Suggestion] {
        (folder?.suggestions ?? [])
            .filter { $0.state == tab.state }
            .sorted { tab == .added ? ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) : $0.score > $1.score }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()
            grid
            Divider()
            bottomBar
        }
        .padding(20)
        .frame(minWidth: 720, idealWidth: 860, minHeight: 560, idealHeight: 680)
        .onAppear { resetTicks() }
        .onChange(of: tab) { _, _ in resetTicks() }
    }

    private func count(_ state: Suggestion.State) -> Int {
        folder?.suggestions.filter { $0.state == state }.count ?? 0
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(folder?.name ?? String(localized: "Smart Folder"))
                    .font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Picker("", selection: $tab) {
                Text("Waiting (\(count(.waiting)))").tag(Tab.waiting)
                Text("On the TV (\(count(.added)))").tag(Tab.added)
                Text("Rejected (\(count(.rejected)))").tag(Tab.rejected)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
    }

    private var subtitle: String {
        switch tab {
        case .waiting: return String(localized: "Ticked photos go to the TV. Unticked ones you reject are never suggested again.")
        case .added: return String(localized: "Tick photos to take them off the TV. They won't be suggested again.")
        case .rejected: return String(localized: "Tick photos to give them another chance.")
        }
    }

    // MARK: - Grid

    @ViewBuilder
    private var grid: some View {
        if shown.isEmpty {
            Text(emptyText)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: thumbnailSize), spacing: 12)], spacing: 12) {
                    ForEach(shown) { suggestion in
                        SuggestionCell(
                            suggestion: suggestion,
                            isTicked: ticked.contains(suggestion.id),
                            size: thumbnailSize,
                            loader: loader
                        ) {
                            if ticked.contains(suggestion.id) {
                                ticked.remove(suggestion.id)
                            } else {
                                ticked.insert(suggestion.id)
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private var emptyText: String {
        switch tab {
        case .waiting: return String(localized: "Nothing waiting. New matches show up here after the next search.")
        case .added: return String(localized: "No photos from this Smart Folder are on the TV yet.")
        case .rejected: return String(localized: "No rejected photos.")
        }
    }

    // MARK: - Actions

    private var bottomBar: some View {
        HStack {
            if !shown.isEmpty {
                Button("Select All") { ticked = Set(shown.map(\.id)) }
                Button("Select None") { ticked = [] }
                Slider(value: $thumbnailSize, in: 110...280)
                    .frame(width: 110)
                    .help("Thumbnail size")
            }
            if let note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            switch tab {
            case .waiting:
                Button("Reject Unticked") { apply(.rejected, to: Set(shown.map(\.id)).subtracting(ticked)) }
                    .disabled(shown.count == ticked.count)
                Button("Add \(ticked.count) to the TV") { apply(.added, to: ticked) }
                    .disabled(ticked.isEmpty)
            case .added:
                Button("Take \(ticked.count) Off the TV") { apply(.rejected, to: ticked) }
                    .disabled(ticked.isEmpty)
            case .rejected:
                Button("Restore \(ticked.count)") { apply(.waiting, to: ticked) }
                    .disabled(ticked.isEmpty)
            }
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
    }

    private func resetTicks() {
        ticked = tab == .waiting ? Set(shown.map(\.id)) : []
    }

    private func apply(_ state: Suggestion.State, to ids: Set<String>) {
        guard !ids.isEmpty else { return }
        let changesTV = state == .added || tab == .added
        store.setState(state, for: ids, in: folderID)
        resetTicks()
        guard changesTV, let folder else { return }
        note = String(localized: "Updating the TV…")
        Task {
            note = await SmartFolderEngine.sendToTV(folder, coordinator: coordinator)
        }
    }
}

private struct SuggestionCell: View {
    let suggestion: Suggestion
    let isTicked: Bool
    let size: Double
    let loader: AlbumThumbnailLoader
    let toggle: () -> Void

    @State private var image: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Rectangle().fill(Color.secondary.opacity(0.15))
                            .overlay { ProgressView().controlSize(.small) }
                    }
                }
                .frame(width: size, height: size * 0.62)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .opacity(isTicked ? 1 : 0.55)

                Image(systemName: isTicked ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isTicked ? Color.accentColor : Color.white)
                    .shadow(radius: 2)
                    .padding(6)
            }
            Text("\(Int((suggestion.score * 100).rounded()))% · \(suggestion.reason)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(width: size, alignment: .leading)
                .help(suggestion.reason)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .task(id: suggestion.id) {
            image = await loader.thumbnail(for: .library(suggestion.id), size: .small)
        }
    }
}
