import SwiftUI

/// Makes a Smart Folder from seed photos (learning its theme first), or changes one.
struct SmartFolderEditorView: View {
    private enum Phase {
        case learning(done: Int, total: Int)
        case failed(String)
        case editing
    }

    /// Called with the saved folder.
    let onSave: (SmartFolder) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = SmartFolderStore.shared

    private let existing: SmartFolder?
    private let seedInputs: [SeedInput]
    private let seedsFrom: String
    private let tvID: UUID

    @State private var phase: Phase
    @State private var seeds: [SmartSeed] = []
    @State private var namedByModel = false
    @State private var name = ""
    @State private var tagsText = ""
    @State private var strictness = 0.5
    @State private var people = ThemeCard.People.any
    @State private var color = ThemeCard.ColorRule.any
    @State private var landscapeOnly = false
    @State private var mode = SmartFolder.Mode.review
    @State private var dailyLimit = SmartFolder.defaultDailyLimit
    @State private var wholeLibrary = true
    @State private var albums: [PhotoAlbum] = []
    @State private var showingAlbumPicker = false

    /// A new Smart Folder learned from `seeds`.
    init(seedsFrom: String, seeds: [SeedInput], tvID: UUID, onSave: @escaping (SmartFolder) -> Void) {
        existing = nil
        seedInputs = seeds
        self.seedsFrom = seedsFrom
        self.tvID = tvID
        self.onSave = onSave
        _phase = State(initialValue: .learning(done: 0, total: seeds.count))
    }

    /// Changing a Smart Folder.
    init(editing folder: SmartFolder, onSave: @escaping (SmartFolder) -> Void) {
        existing = folder
        seedInputs = []
        seedsFrom = ""
        tvID = folder.tvID
        self.onSave = onSave
        _phase = State(initialValue: .editing)
        _seeds = State(initialValue: folder.seeds)
        _name = State(initialValue: folder.theme.name)
        _tagsText = State(initialValue: folder.theme.tags.joined(separator: ", "))
        _strictness = State(initialValue: folder.theme.strictness)
        _people = State(initialValue: folder.theme.people)
        _color = State(initialValue: folder.theme.color)
        _landscapeOnly = State(initialValue: folder.theme.landscapeOnly)
        _mode = State(initialValue: folder.mode)
        _dailyLimit = State(initialValue: folder.dailyLimit)
        _wholeLibrary = State(initialValue: folder.albumIDs == nil)
        _albums = State(initialValue: (folder.albumIDs ?? []).map {
            PhotoAlbum(id: $0, title: PhotoLibrary.albumTitle($0), count: 0)
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(existing == nil ? "New Smart Folder" : "Change “\(existing!.name)”")
                .font(.headline)
            switch phase {
            case .learning(let done, let total):
                learning(done: done, total: total)
            case .failed(let reason):
                failed(reason)
            case .editing:
                form
            }
        }
        .padding(20)
        .frame(width: 520)
        .task {
            guard existing == nil else { return }
            await learn()
        }
        .sheet(isPresented: $showingAlbumPicker) {
            AlbumPickerView(title: String(localized: "Look Only in These Albums"), actionTitle: String(localized: "Choose")) { picked in
                albums = picked
                wholeLibrary = picked.isEmpty
            }
        }
    }

    // MARK: - Learning

    private func learning(done: Int, total: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(done < total
                 ? "Looking at \(seedsFrom) (\(done) of \(total))…"
                 : (ThemeModel.isAvailable ? "Asking Apple Intelligence what they have in common…" : "Working out what they have in common…"))
                .foregroundStyle(.secondary)
            ProgressView(value: Double(done), total: Double(max(total, 1)))
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
    }

    private func failed(_ reason: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(reason, systemImage: "exclamationmark.triangle")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func learn() async {
        do {
            let draft = try await SmartFolderEngine.draft(from: seedInputs) { done, total in
                phase = .learning(done: done, total: total)
            }
            seeds = draft.seeds
            namedByModel = draft.namedByModel
            name = draft.theme.name
            tagsText = draft.theme.tags.joined(separator: ", ")
            strictness = draft.theme.strictness
            people = draft.theme.people
            color = draft.theme.color
            landscapeOnly = draft.theme.landscapeOnly
            phase = .editing
        } catch is CancellationError {
            // The sheet closed.
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    // MARK: - The theme card

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            if existing == nil {
                Text(namedByModel
                     ? "Apple Intelligence looked at \(seeds.count) photos and suggests this theme. Change anything before it searches."
                     : "From \(seeds.count) photos, this is what they seem to share. Change anything before it searches.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Form {
                TextField("Name", text: $name)
                TextField("About", text: $tagsText, prompt: Text("beach, sunset, ocean"))
                    .help("Words the photos should be about, separated by commas")
                VStack(alignment: .leading, spacing: 2) {
                    Slider(value: $strictness, in: 0...1) {
                        Text("Matching")
                    } minimumValueLabel: {
                        Text("Loose").font(.caption)
                    } maximumValueLabel: {
                        Text("Strict").font(.caption)
                    }
                }
                Picker("People", selection: $people) {
                    ForEach(ThemeCard.People.allCases) { Text($0.label).tag($0) }
                }
                Picker("Color", selection: $color) {
                    ForEach(ThemeCard.ColorRule.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Landscape photos only", isOn: $landscapeOnly)
                    .help("Portrait photos are shown whole on a blurred background; this leaves them out")

                Picker("Look in", selection: $wholeLibrary) {
                    Text("My whole Photos library").tag(true)
                    Text(albums.isEmpty ? String(localized: "Chosen albums…") : albums.map(\.title).joined(separator: ", ")).tag(false)
                }
                .onChange(of: wholeLibrary) { _, whole in
                    if !whole, albums.isEmpty { showingAlbumPicker = true }
                }
                if !wholeLibrary {
                    Button("Choose Albums…") { showingAlbumPicker = true }
                }

                Picker("New matches", selection: $mode) {
                    ForEach(SmartFolder.Mode.allCases) { Text($0.label).tag($0) }
                }
                if mode == .autoAdd {
                    Stepper(value: $dailyLimit, in: SmartFolder.dailyLimitRange) {
                        Text("At most \(dailyLimit) a day")
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)

            HStack {
                if existing != nil {
                    Text("Changing the name only keeps what was found. Changing anything else looks through the library again.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(existing == nil ? "Find Photos" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedName.isEmpty || (!wholeLibrary && albums.isEmpty))
            }
        }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var theme: ThemeCard {
        let tags = tagsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        var theme = ThemeCard(name: trimmedName, tags: Array(tags.prefix(8)))
        theme.strictness = strictness
        theme.people = people
        theme.color = color
        theme.landscapeOnly = landscapeOnly
        return theme
    }

    private func save() {
        let albumIDs = wholeLibrary ? nil : albums.map(\.id)
        if let existing {
            store.update(existing.id) { folder in
                folder.theme = theme
                folder.albumIDs = albumIDs
                folder.mode = mode
                folder.dailyLimit = dailyLimit
            }
            if let saved = store.folder(existing.id) { onSave(saved) }
        } else {
            var folder = SmartFolder(theme: theme, seeds: seeds, tvID: tvID)
            folder.albumIDs = albumIDs
            folder.mode = mode
            folder.dailyLimit = dailyLimit
            store.add(folder)
            onSave(folder)
        }
        dismiss()
    }
}
