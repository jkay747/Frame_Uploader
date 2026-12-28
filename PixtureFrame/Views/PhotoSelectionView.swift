import SwiftUI

/// Photos found in what the user just added (folders, Photos albums, a connected album), waiting
/// in the selection sheet before anything joins the list.
struct PendingSelection: Identifiable {
    let id = UUID()
    let title: String
    /// Photos that start unticked, by `PhotoOrigin.stableKey`.
    var excludedKeys: Set<String> = []
    /// Finds the photos; runs while the sheet shows a spinner.
    let load: @MainActor () async throws -> [PhotoItem]
}

/// What the user chose in the selection sheet.
struct PhotoSelectionResult {
    var selected: [PhotoItem]
    var deselected: [PhotoItem]
    /// Worked out while looking for similar photos, so the list needn't redo them.
    var featurePrints: [PhotoItem.ID: FeaturePrint]
    /// Photos flagged as similar that the user ticked anyway.
    var similarKeptByUser: Set<PhotoItem.ID>
}

/// A grid of the photos just found, each with a tick, so the user picks what goes ahead before
/// anything is added or uploaded. Photos that look like another one, and (when the user asks)
/// photos that look boring, start unticked.
struct PhotoSelectionView: View {
    enum Mode {
        /// Folders or albums added to the main list.
        case addToList
        /// Albums being connected: confirming connects them and puts the ticked photos on the TV.
        case connectAlbums
        /// Changing which photos of a connected album go to the TV.
        case editAlbum
    }

    let title: String
    let mode: Mode
    let load: @MainActor () async throws -> [PhotoItem]
    var isInitiallyExcluded: (PhotoItem) -> Bool = { _ in false }
    let onConfirm: (PhotoSelectionResult) -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingsKey.replacePrevious) private var replacePrevious = AppSettings.defaultReplacePrevious
    @AppStorage(SettingsKey.skipSimilar, store: .standard) private var skipSimilar = AppSettings.defaultSkipSimilar
    @AppStorage(SettingsKey.skipBoring, store: .standard) private var skipBoring = AppSettings.defaultSkipBoring

    @State private var items: [PhotoItem] = []
    @State private var excluded: Set<PhotoItem.ID> = []
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var thumbnailSize: Double = 150
    @State private var loader = AlbumThumbnailLoader()
    @State private var enlarged: PhotoItem?

    // Similar photos
    @State private var prints: [PhotoItem.ID: FeaturePrint] = [:]
    @State private var keeperOf: [PhotoItem.ID: PhotoItem.ID] = [:]
    @State private var checkingSimilar = false
    @State private var similarChecked = 0
    /// Photos the user ticked or unticked by hand; the similarity and boring checks leave them alone.
    @State private var touched: Set<PhotoItem.ID> = []

    // Boring photos
    @State private var boring: [PhotoItem.ID: BoringVerdict] = [:]
    @State private var checkingBoring = false
    @State private var boringChecked = 0
    @State private var boringTask: Task<Void, Never>?
    /// Photos the boring check unticked itself, so turning it off can tick them again.
    @State private var untickedAsBoring: Set<PhotoItem.ID> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()
            content
            Divider()
            bottomBar
        }
        .padding(20)
        .frame(minWidth: 720, idealWidth: 860, minHeight: 560, idealHeight: 680)
        .task { await start() }
        .onChange(of: skipBoring) { _, isOn in
            if isOn { startBoringCheck() } else { stopBoringCheck() }
        }
        .onDisappear { boringTask?.cancel() }
        .sheet(item: $enlarged) { item in
            EnlargedPhoto(item: item, loader: loader)
        }
    }

    private var selectedCount: Int { items.count - excluded.count }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                Text(summaryLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !items.isEmpty {
                Button("Select All") { setAll(included: true) }
                    .keyboardShortcut("a", modifiers: .command)
                Button("Select None") { setAll(included: false) }
                Image(systemName: "photo").imageScale(.small).foregroundStyle(.secondary)
                Slider(value: $thumbnailSize, in: 90...300)
                    .frame(width: 120)
                    .help("Thumbnail size")
                Image(systemName: "photo").imageScale(.large).foregroundStyle(.secondary)
            }
        }
    }

    private var summaryLine: String {
        if loading { return String(localized: "Finding photos…") }
        if errorMessage != nil { return "" }
        var parts = [String(localized: "\(selectedCount) of \(items.count) photos selected")]
        if checkingSimilar {
            parts.append(String(localized: "looking for similar photos (\(similarChecked) of \(items.count))…"))
        } else {
            let similar = items.filter { isSimilarDuplicate($0.id) }.count
            if similar > 0 { parts.append(String(localized: "\(similar) look like another photo and start unticked")) }
        }
        if skipBoring {
            if checkingBoring {
                parts.append(String(localized: "looking for boring photos (\(boringChecked) of \(items.count))…"))
            } else {
                let count = items.filter { boring[$0.id]?.isBoring == true }.count
                if count > 0 {
                    parts.append(mode == .editAlbum
                                 ? String(localized: "\(count) look boring")
                                 : String(localized: "\(count) look boring and start unticked"))
                }
            }
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Grid

    @ViewBuilder
    private var content: some View {
        if loading {
            VStack(spacing: 10) {
                ProgressView()
                Text("Finding photos…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.orange)
                Text(errorMessage)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try Again") { Task { await start() } }
            }
            .padding(30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if items.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "photo.on.rectangle").font(.largeTitle).foregroundStyle(.secondary)
                Text(mode == .addToList ? "No new photos found. Photos already in the list aren't shown again." : "This album has no photos.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(sections, id: \.name) { section in
                        if sections.count > 1 {
                            sectionHeader(section)
                        }
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: thumbnailSize, maximum: thumbnailSize * 1.4), spacing: 8)],
                            spacing: 8
                        ) {
                            ForEach(section.items) { item in
                                SelectableThumbnail(
                                    item: item,
                                    isSelected: !excluded.contains(item.id),
                                    similarTo: similarKeeperName(of: item.id),
                                    boringReason: skipBoring ? boring[item.id].flatMap { $0.isBoring ? $0.summary : nil } : nil,
                                    loader: loader,
                                    onToggle: { toggle(item.id) },
                                    onEnlarge: { enlarged = item }
                                )
                            }
                        }
                    }
                }
                .padding(4)
            }
        }
    }

    private struct Section {
        let name: String
        let items: [PhotoItem]
    }

    /// Photos grouped by folder or album, in the order they were found.
    private var sections: [Section] {
        var order: [String] = []
        var byGroup: [String: [PhotoItem]] = [:]
        for item in items {
            if byGroup[item.group] == nil { order.append(item.group) }
            byGroup[item.group, default: []].append(item)
        }
        return order.map { Section(name: $0, items: byGroup[$0] ?? []) }
    }

    private func sectionHeader(_ section: Section) -> some View {
        let selected = section.items.filter { !excluded.contains($0.id) }.count
        return HStack(spacing: 10) {
            Text(section.name.isEmpty ? String(localized: "Photos") : section.name)
                .font(.subheadline.weight(.semibold))
            Text("\(selected) of \(section.items.count)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("All") { set(section.items, included: true) }
                .buttonStyle(.link)
            Button("None") { set(section.items, included: false) }
                .buttonStyle(.link)
        }
        .padding(.top, 4)
    }

    // MARK: - Bottom bar

    private var bottomBar: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Suggest skipping boring photos", isOn: $skipBoring)
                    .toggleStyle(.checkbox)
                    .help("Checks each photo on this Mac for no clear subject, blur, bad exposure and receipts or screenshots, and leaves those unticked with the reason. Photos with people or pets are never flagged. Click a photo to tick it back.")
                switch mode {
                case .addToList:
                    Toggle("Replace my previous upload", isOn: $replacePrevious)
                        .toggleStyle(.checkbox)
                    Text(replacePrevious
                         ? "When you upload, photos you uploaded before that aren't in the list come off the TV."
                         : "When you upload, these go on the TV alongside what's already there.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Ticked photos join the list; nothing is sent until you click Upload.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .connectAlbums, .editAlbum:
                    Text("Only ticked photos go on the TV. Unticked ones stay off it on every refresh; photos added to the album later are included.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(confirmTitle) { confirm() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(loading || errorMessage != nil || (selectedCount == 0 && mode != .editAlbum))
        }
    }

    private var confirmTitle: String {
        switch mode {
        case .addToList: return String(localized: "Add \(selectedCount) Photos")
        case .connectAlbums: return String(localized: "Connect and Upload \(selectedCount) Photos")
        case .editAlbum: return String(localized: "Save and Update TV")
        }
    }

    // MARK: - Choosing

    private func toggle(_ id: PhotoItem.ID) {
        touched.insert(id)
        if excluded.contains(id) {
            excluded.remove(id)
        } else {
            excluded.insert(id)
        }
    }

    private func set(_ subset: [PhotoItem], included: Bool) {
        for item in subset {
            touched.insert(item.id)
            if included { excluded.remove(item.id) } else { excluded.insert(item.id) }
        }
    }

    private func setAll(included: Bool) { set(items, included: included) }

    private func confirm() {
        if skipBoring, mode != .editAlbum {
            let flagged = untickedAsBoring
            BoringPhotoCheck.learn(flagged: flagged.count, tickedBack: flagged.filter { !excluded.contains($0) }.count)
        }
        let result = PhotoSelectionResult(
            selected: items.filter { !excluded.contains($0.id) },
            deselected: items.filter { excluded.contains($0.id) },
            featurePrints: prints,
            similarKeptByUser: Set(items.filter { isSimilarDuplicate($0.id) && !excluded.contains($0.id) }.map(\.id))
        )
        dismiss()
        onConfirm(result)
    }

    // MARK: - Loading

    private func start() async {
        loading = true
        errorMessage = nil
        do {
            items = try await load()
        } catch {
            items = []
            errorMessage = error.localizedDescription
        }
        excluded = Set(items.filter(isInitiallyExcluded).map(\.id))
        touched = []
        prints = [:]
        keeperOf = [:]
        boring = [:]
        untickedAsBoring = []
        loading = false
        if skipBoring { startBoringCheck() }
        // Editing an album keeps the user's own earlier picks rather than second-guessing them.
        if skipSimilar, mode != .editAlbum, items.count > 1 {
            await findSimilar()
        }
    }

    /// Flags photos that look like an earlier one and unticks them, unless the user already chose.
    private func findSimilar() async {
        checkingSimilar = true
        similarChecked = 0
        defer { checkingSimilar = false }
        let photos = items.map { (id: $0.id, origin: $0.origin) }
        await SimilarPhotoFinder.featurePrints(of: photos) { id, print in
            similarChecked += 1
            if let print { prints[id] = print }
        }
        guard !Task.isCancelled else { return }
        let ordered = items.compactMap { item in prints[item.id].map { (id: item.id, print: $0) } }
        keeperOf = SimilarPhotoFinder.groups(ordered, threshold: SimilarityLevel.current.threshold)
        for item in items where isSimilarDuplicate(item.id) && !touched.contains(item.id) {
            excluded.insert(item.id)
        }
    }

    /// Checks every photo for being boring. Boring ones are unticked unless the user already chose;
    /// when editing an album they're only marked, so the user's earlier picks stand.
    private func startBoringCheck() {
        boringTask?.cancel()
        guard !items.isEmpty else { return }
        boringTask = Task { await findBoring() }
    }

    private func findBoring() async {
        checkingBoring = true
        defer { checkingBoring = false }
        let toCheck = items.filter { boring[$0.id] == nil }.map { (id: $0.id, origin: $0.origin) }
        boringChecked = items.count - toCheck.count
        let untick = mode != .editAlbum
        if untick {
            for (id, verdict) in boring where verdict.isBoring && !touched.contains(id) && !excluded.contains(id) {
                excluded.insert(id)
                untickedAsBoring.insert(id)
            }
        }
        await BoringPhotoCheck.check(toCheck) { id, verdict in
            boringChecked += 1
            guard let verdict else { return }
            boring[id] = verdict
            if untick, verdict.isBoring, !touched.contains(id), !excluded.contains(id) {
                excluded.insert(id)
                untickedAsBoring.insert(id)
            }
        }
    }

    /// Turning the check off ticks again the photos it unticked (unless the user since chose).
    private func stopBoringCheck() {
        boringTask?.cancel()
        boringTask = nil
        checkingBoring = false
        for id in untickedAsBoring where !touched.contains(id) && !isSimilarDuplicate(id) {
            excluded.remove(id)
        }
        untickedAsBoring = []
    }

    private func isSimilarDuplicate(_ id: PhotoItem.ID) -> Bool {
        guard let keeper = keeperOf[id] else { return false }
        return keeper != id
    }

    private func similarKeeperName(of id: PhotoItem.ID) -> String? {
        guard isSimilarDuplicate(id), let keeper = keeperOf[id] else { return nil }
        return items.first { $0.id == keeper }?.name
    }
}

// MARK: - Cells

private struct SelectableThumbnail: View {
    let item: PhotoItem
    let isSelected: Bool
    /// The name of the photo this one looks like, if it was flagged as similar.
    let similarTo: String?
    /// Why it looks boring, if it was flagged as boring.
    let boringReason: String?
    let loader: AlbumThumbnailLoader
    let onToggle: () -> Void
    let onEnlarge: () -> Void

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
                if !isSelected {
                    RoundedRectangle(cornerRadius: 5).fill(.black.opacity(0.5))
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(Color.accentColor, lineWidth: isSelected ? 3 : 0)
                    .opacity(hovering || isSelected ? 1 : 0)
            }
            .overlay(alignment: .topTrailing) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(Color.white, isSelected ? Color.accentColor : Color.black.opacity(0.35))
                    .shadow(radius: 1)
                    .padding(6)
            }
            .overlay(alignment: .topLeading) {
                if hovering {
                    Button(action: onEnlarge) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.caption.weight(.semibold))
                            .padding(5)
                            .background(.thinMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(6)
                    .help("See this photo larger")
                }
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 3) {
                    if let boringReason {
                        VStack(alignment: .leading, spacing: 1) {
                            Label("Boring?", systemImage: "moon.zzz")
                                .font(.caption2.weight(.semibold))
                            Text(boringReason)
                                .font(.caption2)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 6))
                        .foregroundStyle(.purple)
                    }
                    if similarTo != nil {
                        Label("Similar", systemImage: "square.on.square")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.thinMaterial, in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }
                .padding(5)
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture(perform: onToggle)
            .help(helpText)
            .task(id: item.id) {
                image = await loader.thumbnail(for: item.origin, size: .small)
                failed = image == nil
            }
    }

    private var helpText: String {
        var text = item.name
        if let similarTo { text += "\n" + String(localized: "Looks like \(similarTo), so it starts unticked. Click to include it anyway.") }
        if let boringReason { text += "\n" + String(localized: "Looks boring (\(boringReason)). Click to include it anyway.") }
        return text
    }
}

/// One photo, large, from the selection sheet.
private struct EnlargedPhoto: View {
    let item: PhotoItem
    let loader: AlbumThumbnailLoader

    @Environment(\.dismiss) private var dismiss
    @State private var image: NSImage?
    @State private var failed = false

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
            HStack {
                Text(item.name)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(minWidth: 760, minHeight: 520)
        .task {
            image = await loader.thumbnail(for: item.origin, size: .small)
            if let large = await loader.thumbnail(for: item.origin, size: .large) {
                image = large
            } else if image == nil {
                failed = true
            }
        }
    }
}
