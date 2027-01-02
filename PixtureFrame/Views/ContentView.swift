import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The main window's tabs.
enum MainTab: String, CaseIterable, Identifiable {
    case photos
    case pro

    static let key = "mainTab"

    var id: String { rawValue }
    var title: String { self == .photos ? String(localized: "Photos") : String(localized: "Pro") }
}

struct ContentView: View {
    @EnvironmentObject private var coordinator: UploadCoordinator
    @EnvironmentObject private var scheduler: RefreshScheduler
    @EnvironmentObject private var tvStore: TVStore
    /// The selected TV's address (per-TV settings come from its store; see PixtureFrameApp).
    @AppStorage(SettingsKey.tvHost) private var tvHost = ""
    @AppStorage(SettingsKey.skipDuplicates) private var skipDuplicates = AppSettings.defaultSkipDuplicates
    @AppStorage(SettingsKey.replacePrevious) private var replacePrevious = AppSettings.defaultReplacePrevious
    @AppStorage(SettingsKey.skipSimilar, store: .standard) private var skipSimilar = AppSettings.defaultSkipSimilar
    @AppStorage(SettingsKey.similarityLevel, store: .standard) private var similarityLevel = AppSettings.defaultSimilarityLevel
    @AppStorage(MainTab.key, store: .standard) private var tab = MainTab.photos
    @State private var showingAlbumPicker = false
    @State private var isDropTargeted = false
    @State private var showingTVSetup = false
    @State private var showingFirstRunSetup = false
    @State private var showingFrameSetup = false
    @AppStorage(FirstRunSetupView.doneKey, store: .standard) private var firstRunSetupDone = false
    @State private var showingTVManager = false
    @State private var showingTVCheck = false
    @State private var showingConnectedAlbums = false
    @State private var showingTVPhotos = false
    @State private var showingSmartFolders = false
    @State private var showingArtBrowser = false
    @State private var showingAIArt = false
    @State private var showingAgent = false
    @State private var showingMixInOptions = false
    @State private var showingDisplays = false
    @State private var showingSendToDisplays = false
    @State private var showingInkPreview = false
    @State private var showingGuestMode = false
    @State private var showingGodMode = false
    @State private var showingRemoteFrames = false
    @State private var showingMorningScreen = false
    @State private var unlockingLocation: TVLocation?
    /// Watched so the upload button follows the test unlock on the Pro tab.
    @AppStorage(Premium.testUnlockKey, store: .standard) private var testUnlocked = false
    /// A party link (pixtureframe://party/<code>) waiting to be opened.
    @State private var openPartyCode: String?
    @ObservedObject private var guests = Guests.shared
    @ObservedObject private var displayStore = DisplayStore.shared
    /// Same settings as the Send to Frames sheet.
    @AppStorage("displaySendSkipDuplicates", store: .standard) private var frameSkipDuplicates = true
    @AppStorage("displaySendReplacePrevious", store: .standard) private var frameReplacePrevious = false
    @AppStorage(SettingsKey.artMixInEnabled, store: .standard) private var artMixIn = AppSettings.defaultArtMixInEnabled
    @AppStorage(SettingsKey.artMixInCount, store: .standard) private var artMixInCount = AppSettings.defaultArtMixInCount
    @AppStorage(SettingsKey.artMixInSource, store: .standard) private var artMixInSource = AppSettings.defaultArtMixInSource

    var body: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $tab) {
                ForEach(MainTab.allCases) { tab in
                    Text(tab.title).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 220)
            .padding(.vertical, 8)
            Divider()
            switch tab {
            case .photos: photosTab
            case .pro: ProView(onOpen: open)
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                TVMenu(onCheck: { showingTVCheck = true }, onManage: { showingTVManager = true }, onManageFrames: { showingDisplays = true })
            }
            ToolbarItemGroup {
                if tab == .photos {
                    Button(action: chooseFolders) {
                        Label("Add Folder", systemImage: "folder.badge.plus")
                    }
                    .help("Add folders of photos (subfolders included)")
                    Button {
                        showingAlbumPicker = true
                    } label: {
                        Label("Add Photos Album", systemImage: "photo.on.rectangle.angled")
                    }
                    .help("Add albums from Apple Photos")
                    Button {
                        showingConnectedAlbums = true
                    } label: {
                        Label("Connected Albums", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .help("Connect shared albums from Apple Photos or Google Photos and refresh them on a schedule")
                    Button {
                        showingArtBrowser = true
                    } label: {
                        Label("Public Domain Art", systemImage: "building.columns")
                    }
                    .help("Browse copyright-free art and photos from museums, the Library of Congress and NASA")
                    Button {
                        showingAIArt = true
                    } label: {
                        Label("Curate Generative AI Art", systemImage: "wand.and.stars")
                    }
                    .help("Say or type ideas for pictures; OpenAI (or your Fraimic credits) paints them one after another and sends them to a Frame TV or another frame")
                    Button {
                        showingTVPhotos = true
                    } label: {
                        Label("Photos on TV", systemImage: "tv")
                    }
                    .help("See what's on the TV and what's waiting to upload, and delete photos from the TV")
                    Button {
                        showingDisplays = true
                    } label: {
                        Label("Other Frames", systemImage: "photo.artframe")
                    }
                    .help("Set up other frames: Fraimic, a Google Photos album for Aura or Google TV, email to Skylight, or a folder or card for Frameo and USB frames")
                    Button(role: .destructive) {
                        coordinator.clear()
                    } label: {
                        Label("Clear", systemImage: "trash")
                    }
                    .help("Remove all photos from this list")
                    .disabled(coordinator.items.isEmpty || coordinator.isWorking)
                }
                // Guest and Party change what every TV at a location shows, so say so on either tab while one is on.
                let mode = guests.mode(for: tvStore.activeTV)
                if mode != .home {
                    Button {
                        showingGuestMode = true
                    } label: {
                        Label("\(mode.title) Mode On", systemImage: mode.systemImage)
                    }
                    .help("Switch the TVs between Home (your albums), Guest (scenery with no faces) and Party (only the photos you pick for an event)")
                }
                SettingsLink {
                    Label("Settings", systemImage: "gearshape")
                }
                .help("TV, mat and slideshow settings")
            }
        }
        .onChange(of: skipSimilar) { _, isOn in
            if isOn {
                coordinator.findSimilarPhotos()
            } else {
                coordinator.clearSimilarFlags()
            }
        }
        .onChange(of: similarityLevel) { _, _ in
            if skipSimilar { coordinator.findSimilarPhotos() }
        }
        .onChange(of: artMixIn) { _, isOn in
            if isOn {
                coordinator.mixInArt(count: artMixInCount, from: artMixInSource)
            } else {
                coordinator.removeMixedInArt()
            }
        }
        .onChange(of: artMixInCount) { _, _ in remix() }
        .onChange(of: tvStore.reachable) { _, _ in scheduler.checkSavedPictures() }
        .onChange(of: artMixInSource) { _, _ in remix() }
        .onChange(of: coordinator.items.isEmpty) { _, isEmpty in
            // Photos were added to an empty list: mix the art in with them.
            if !isEmpty, artMixIn, coordinator.mixedInArt.isEmpty, !coordinator.isMixingInArt {
                coordinator.mixInArt(count: artMixInCount, from: artMixInSource)
            }
        }
        .sheet(isPresented: $showingAIArt) {
            AIArtView()
        }
        .sheet(isPresented: $showingAgent) {
            AgentView()
        }
        .sheet(isPresented: $showingArtBrowser) {
            ArtBrowserView { works in
                coordinator.addArt(works)
            }
        }
        .sheet(isPresented: $showingTVSetup) {
            TVSetupSheet()
        }
        .sheet(isPresented: $showingFrameSetup) {
            FirstRunSetupView(isFirstRun: false) { showingFrameSetup = false }
                .environmentObject(tvStore)
        }
        .onReceive(NotificationCenter.default.publisher(for: FrameSetupAction.notification)) { note in
            guard !otherSheetShowing, let action = (note.object as? String).flatMap(FrameSetupAction.init(rawValue:)) else { return }
            switch action {
            case .wizard: showingFrameSetup = true
            case .otherFrames: showingDisplays = true
            case .manageTVs: showingTVManager = true
            case .remoteFrames: showingRemoteFrames = true
            case .agent: openFromMenu(.agent)
            case .morningScreen: openFromMenu(.morning)
            }
        }
        .sheet(isPresented: $showingFirstRunSetup) {
            FirstRunSetupView { showingFirstRunSetup = false }
                .environmentObject(tvStore)
                .interactiveDismissDisabled()
        }
        .sheet(isPresented: $showingTVCheck) {
            TVCheckView(
                onManage: {
                    showingTVCheck = false
                    // Let this sheet close before the next one opens.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { showingTVManager = true }
                },
                onDone: { showingTVCheck = false }
            )
        }
        .sheet(item: $unlockingLocation) { location in
            LocationUnlockView(location: location) { unlockingLocation = nil }
        }
        .sheet(isPresented: $showingTVManager) {
            TVManagerView { showingTVManager = false }
                .frame(width: 640, height: 520)
        }
        .task {
            scheduler.start(with: coordinator)
            HubService.shared.start(coordinator: coordinator, scheduler: scheduler)
            AgentAssistant.shared.start(coordinator: coordinator)
            guests.scheduler = scheduler
            await guests.syncParties()
            DisplayStore.shared.startRotation()
            tvStore.startWatchingNetwork()
            // A new installation: search for every Frame TV and other frame before asking for anything.
            // Someone who skipped that and still has nothing set up gets the plain TV search, as before.
            if tvHost.isEmpty, !firstRunSetupDone, tvStore.tvs.count == 1, DisplayStore.shared.displays.isEmpty {
                showingFirstRunSetup = true
            } else if tvHost.isEmpty, DisplayStore.shared.displays.isEmpty {
                showingTVSetup = true
            }
        }
        .sheet(isPresented: $showingAlbumPicker) {
            AlbumPickerView { albums in
                coordinator.addAlbums(albums.map(\.id))
            }
        }
        // Waits for any other sheet (the album picker, Connected Albums) to close first.
        .sheet(item: Binding(
            get: { otherSheetShowing ? nil : coordinator.pendingSelection },
            set: { if $0 == nil { coordinator.pendingSelection = nil } }
        )) { pending in
            PhotoSelectionView(
                title: pending.title,
                mode: .addToList,
                load: pending.load,
                isInitiallyExcluded: { item in
                    guard let key = item.origin.stableKey else { return false }
                    return pending.excludedKeys.contains(key)
                },
                onConfirm: { coordinator.addSelected($0) }
            )
        }
        .sheet(isPresented: $showingConnectedAlbums) {
            ConnectedAlbumsView()
                .environmentObject(coordinator)
                .environmentObject(scheduler)
        }
        .sheet(isPresented: $showingSmartFolders) {
            SmartFoldersView()
                .environmentObject(coordinator)
        }
        .sheet(isPresented: $showingTVPhotos) {
            TVPhotosView()
                .environmentObject(coordinator)
        }
        .sheet(isPresented: $showingDisplays) {
            DisplaysView(onDone: { showingDisplays = false }, onAddPhotos: addPhotos(to:from:))
                .frame(width: 720, height: 540)
        }
        .onOpenURL { url in
            guard ["pixtureframe", "frameuploader"].contains(url.scheme ?? ""), url.host == "party" else { return }
            let code = url.lastPathComponent.lowercased()
            if !code.isEmpty, code != "/" { openPartyCode = code }
        }
        .sheet(isPresented: Binding(
            get: { openPartyCode != nil },
            set: { if !$0 { openPartyCode = nil } }
        )) {
            OpenPartyView(code: openPartyCode ?? "") { openPartyCode = nil }
                .environmentObject(coordinator)
        }
        .sheet(isPresented: $showingGodMode) {
            GodModeView { showingGodMode = false }
                .environmentObject(tvStore)
        }
        .sheet(isPresented: $showingRemoteFrames) {
            RemoteFramesView { showingRemoteFrames = false }
                .environmentObject(coordinator)
        }
        .sheet(isPresented: $showingMorningScreen) {
            MorningScreenView { showingMorningScreen = false }
                .environmentObject(scheduler)
                .environmentObject(tvStore)
        }
        .sheet(isPresented: $showingGuestMode) {
            GuestModeView { showingGuestMode = false }
                .environmentObject(scheduler)
                .environmentObject(coordinator)
        }
        .sheet(isPresented: $showingInkPreview) {
            EInkPreviewView(items: coordinator.items.filter(\.isIncluded), displays: activeFrame.map { [$0] } ?? []) { showingInkPreview = false }
        }
        .sheet(isPresented: $showingSendToDisplays) {
            SendToDisplaysView(
                onManage: {
                    showingSendToDisplays = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { showingDisplays = true }
                },
                onDone: { showingSendToDisplays = false }
            )
            .environmentObject(coordinator)
        }
        .alert(
            coordinator.summary?.title ?? "",
            isPresented: Binding(
                get: { coordinator.summary != nil },
                set: { if !$0 { coordinator.summary = nil } }
            )
        ) {
            if (coordinator.summary?.failed ?? 0) > 0, coordinator.failedCount > 0, activeFrame == nil {
                Button("Retry Failed") { coordinator.retryFailed() }
            }
            Button("OK") {}
        } message: {
            Text(coordinator.summary?.message ?? "")
        }
    }

    /// The photo list and the upload bar.
    private var photosTab: some View {
        VStack(spacing: 0) {
            Group {
                if coordinator.items.isEmpty {
                    LastSeenView(onOpenTVPhotos: { showingTVPhotos = true }) {
                        emptyState
                    } addBar: {
                        addBar
                    }
                } else {
                    PhotoGrid()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                        .padding(8)
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                coordinator.add(urls: urls)
                return true
            } isTargeted: { isDropTargeted = $0 }

            Divider()
            bottomBar
        }
    }

    private func open(_ feature: ProFeature) {
        switch feature {
        case .modes: showingGuestMode = true
        case .smartFolders: showingSmartFolders = true
        case .morning: showingMorningScreen = true
        case .agent: showingAgent = true
        case .godMode: showingGodMode = true
        }
    }

    /// The Frame Setup menu lists Pro features whether or not they're unlocked: a locked one leads to the Pro tab.
    private func openFromMenu(_ feature: ProFeature) {
        tab = .pro
        if Premium.isUnlocked { open(feature) }
    }

    /// "Add Photos" in Other Frames: point the window at that frame, close the sheet, then open the chooser.
    private func addPhotos(to frameID: UUID, from route: AddPhotosRoute) {
        displayStore.selectFrame(frameID)
        tab = .photos
        showingDisplays = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            switch route {
            case .folders: chooseFolders()
            case .photosAlbums: showingAlbumPicker = true
            case .art: showingArtBrowser = true
            }
        }
    }

    /// The ticked photos go to this frame instead of the TV.
    private var activeFrame: SavedDisplay? { displayStore.activeFrame }

    private var otherSheetShowing: Bool {
        showingAlbumPicker || showingAIArt || showingAgent || showingTVSetup || showingFirstRunSetup || showingFrameSetup || showingTVManager || showingTVCheck || showingConnectedAlbums || showingSmartFolders || showingTVPhotos || showingDisplays || showingSendToDisplays || showingInkPreview || showingGuestMode || showingRemoteFrames || showingMorningScreen || unlockingLocation != nil || openPartyCode != nil
    }

    /// The short form of `emptyState`, above what was last on the TVs and frames.
    private var addBar: some View {
        VStack(spacing: 8) {
            Text("Drop folders of photos here")
                .font(.headline)
            addButtons
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var addButtons: some View {
        HStack {
            Button("Choose Folders…", action: chooseFolders)
            Button("Choose Photos Albums…") { showingAlbumPicker = true }
            Button("Connect Shared Albums…") { showingConnectedAlbums = true }
            Button("Browse Public Domain Art…") { showingArtBrowser = true }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "photo.stack")
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(.secondary)
            Text("Drop folders of photos here")
                .font(.title2.weight(.semibold))
            Text("Landscape photos are cropped to fill the screen around faces and subjects.\nPortrait photos are shown whole on a blurred background.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            addButtons
                .controlSize(.large)
            Button {
                showingAIArt = true
            } label: {
                Label("Curate Generative AI Art…", systemImage: "wand.and.stars")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .help("Type or say a picture; OpenAI or your Fraimic credits paint it for your Frame TV, Fraimic or other frames")
        }
        .padding(40)
    }

    private var bottomBar: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                if let frame = activeFrame {
                    Text(coordinator.statusText.isEmpty ? (displayStore.statusLines[frame.id] ?? "\(frame.kind.title): \(frame.destinationLabel)") : coordinator.statusText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                } else if tvHost.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.circle")
                            .foregroundStyle(.orange)
                        Text(tvStore.hasSeveralTVs ? "“\(tvStore.activeTV.name)” isn't set up yet." : "No TV set up yet.")
                        Button("Find My TV…") { showingTVSetup = true }
                            .buttonStyle(.link)
                    }
                } else {
                    Text(coordinator.statusText.isEmpty ? "\(tvStore.activeTV.name): \(tvHost)" : coordinator.statusText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                }
                if coordinator.isWorking {
                    ProgressView(value: coordinator.progress)
                        .frame(maxWidth: 320)
                }
            }

            Spacer()

            Button {
                showingAIArt = true
            } label: {
                Label("Curate Generative AI Art", systemImage: "wand.and.stars")
            }
            .help("Type or say a picture; OpenAI or your Fraimic credits paint it for your Frame TV, Fraimic or other frames")

            VStack(alignment: .leading, spacing: 4) {
                if activeFrame != nil {
                    Toggle("Skip photos the frame already has", isOn: $frameSkipDuplicates)
                } else {
                    Toggle("Skip photos already on the TV", isOn: $skipDuplicates)
                }
                Toggle(similarToggleTitle, isOn: $skipSimilar)
                    .help("Finds photos that look alike, such as bursts or near-identical shots, and uploads only one of each set. Click a skipped photo to upload it anyway. How alike they must be is in Settings › Uploads.")
                if activeFrame != nil {
                    Toggle("Replace my previous send", isOn: $frameReplacePrevious)
                        .help("Removes photos this app sent to the frame earlier that aren't in this batch. Works for Fraimic, Meural, Google Photos albums and folders; email can't take photos back.")
                } else {
                    Toggle("Replace my previous upload", isOn: $replacePrevious)
                        .help("Removes photos you uploaded earlier with this app that aren't in this batch. Photos from connected albums, and photos added to the TV any other way, are never touched.")
                }
                HStack(spacing: 4) {
                    Toggle(artMixInTitle, isOn: $artMixIn)
                        .help("Mixes copyright-free artworks, picked at random, in among your photos. They show in the list first, so you can skip any you don't want.")
                    Button("Choose…") { showingMixInOptions = true }
                        .buttonStyle(.link)
                        .font(.caption)
                        .popover(isPresented: $showingMixInOptions, arrowEdge: .top) {
                            ArtMixInOptionsView(
                                count: $artMixInCount,
                                source: $artMixInSource,
                                onMixAgain: { coordinator.mixInArt(count: artMixInCount, from: artMixInSource) },
                                onBrowse: {
                                    showingMixInOptions = false
                                    showingArtBrowser = true
                                }
                            )
                            .disabled(coordinator.isWorking)
                        }
                }
            }
            .toggleStyle(.checkbox)
            .disabled(coordinator.isWorking)

            if coordinator.isWorking {
                Button("Stop") { coordinator.cancelUpload() }
                    .controlSize(.large)
            } else {
                if coordinator.failedCount > 0, activeFrame == nil {
                    Button("Retry \(coordinator.failedCount) Failed") { coordinator.retryFailed() }
                        .controlSize(.large)
                        .help("Upload only the photos marked with a warning. Previous uploads are left in place.")
                }
                if let frame = activeFrame {
                    if frame.isEInk {
                        Button("Preview on E Ink…") { showingInkPreview = true }
                            .controlSize(.large)
                            .disabled(coordinator.includedCount == 0)
                            .help("See each photo the way the frame will show it, in its six ink colors, before sending")
                    }
                    Button {
                        coordinator.sendToDisplays(DisplaySendOptions(displayIDs: [frame.id], skipDuplicates: frameSkipDuplicates, replacePrevious: frameReplacePrevious))
                    } label: {
                        Label(sendToFrameTitle(frame), systemImage: frame.kind.systemImage)
                    }
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(coordinator.includedCount == 0)
                    .help("Send the ticked photos to \(frame.destinationLabel), sized for its screen. Choose the TV again in the menu at the top left to upload to the TV.")
                } else {
                    if !displayStore.displays.isEmpty {
                        Button {
                            showingSendToDisplays = true
                        } label: {
                            Label("Send to Frames…", systemImage: "photo.artframe")
                        }
                        .controlSize(.large)
                        .disabled(coordinator.includedCount == 0)
                        .help("Send the ticked photos to your other frames, each sized for its own screen")
                    }
                    if let location = tvStore.location(tvStore.activeTV.locationID), tvStore.isLocked(location.id) {
                        Button {
                            unlockingLocation = location
                        } label: {
                            Label("Unlock “\(location.name)”…", systemImage: "lock.fill")
                        }
                        .controlSize(.large)
                        .buttonStyle(.borderedProminent)
                        .help("An extra location: its TVs get no photos until it's unlocked")
                    } else {
                        Button {
                            coordinator.startUpload()
                        } label: {
                            Label(uploadButtonTitle, systemImage: "tv")
                        }
                        .controlSize(.large)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(coordinator.includedCount == 0 || tvHost.isEmpty)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private var similarToggleTitle: String {
        let count = coordinator.similarCount
        if coordinator.isFindingSimilar { return String(localized: "Skip similar photos (checking…)") }
        return count == 0 || !skipSimilar ? String(localized: "Skip similar photos") : String(localized: "Skip similar photos (\(count) found)")
    }

    private var artMixInTitle: String {
        if coordinator.isMixingInArt { return String(localized: "Mix in public domain art (finding…)") }
        let count = coordinator.mixedInArt.count
        return count == 0 || !artMixIn ? String(localized: "Mix in public domain art") : String(localized: "Mix in public domain art (\(count))")
    }

    private func remix() {
        if artMixIn, !coordinator.items.isEmpty || !coordinator.mixedInArt.isEmpty {
            coordinator.mixInArt(count: artMixInCount, from: artMixInSource)
        }
    }

    private func sendToFrameTitle(_ frame: SavedDisplay) -> String {
        let count = coordinator.includedCount
        return count == 0 ? String(localized: "Send to \(frame.name)") : String(localized: "Send \(count) Photos to \(frame.name)")
    }

    private var uploadButtonTitle: String {
        let count = coordinator.includedCount
        return count == 0 ? String(localized: "Upload to TV") : String(localized: "Upload \(count) Photos")
    }

    private func chooseFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.folder, .image]
        panel.prompt = String(localized: "Add")
        panel.message = String(localized: "Choose folders (subfolders are included) or individual photos.")
        if panel.runModal() == .OK {
            coordinator.add(urls: panel.urls)
        }
    }
}

private struct PhotoGrid: View {
    @EnvironmentObject private var coordinator: UploadCoordinator
    @State private var editingItem: PhotoItem?
    @State private var artDetail: ArtWork?
    @State private var artLoader = AlbumThumbnailLoader()
    @State private var inkItem: PhotoItem?
    @ObservedObject private var displayStore = DisplayStore.shared

    /// The E Ink frame the photos go to, if that's what is chosen: previews show its six colors.
    private var inkFrame: SavedDisplay? { displayStore.activeFrame.flatMap { $0.isEInk ? $0 : nil } }
    private var inkFrames: [SavedDisplay] {
        inkFrame.map { [$0] } ?? displayStore.displays.filter(\.isEInk)
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210, maximum: 300), spacing: 14)], spacing: 18) {
                ForEach(coordinator.items) { item in
                    PhotoCell(item: item, inkSpec: inkFrame?.renderSpec) { editingItem = item }
                        .onTapGesture { coordinator.toggleIncluded(item.id) }
                        .contextMenu {
                            Button("Adjust Crop…") { editingItem = item }
                                .disabled(coordinator.isWorking)
                            if !inkFrames.isEmpty {
                                Button("Preview on E Ink…") { inkItem = item }
                            }
                            Button(item.isIncluded ? "Don't Upload This Photo" : "Upload This Photo") {
                                coordinator.toggleIncluded(item.id)
                            }
                            if item.isSimilarDuplicate {
                                Button("Upload This One Instead of the Similar Photo") {
                                    coordinator.keepInstead(item.id)
                                }
                                .disabled(coordinator.isWorking)
                            }
                            if case .file(let url) = item.origin {
                                Button("Show in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([url])
                                }
                            }
                            if let work = item.origin.artWork {
                                Button("About This Artwork…") { artDetail = work }
                                if let page = work.pageURL.flatMap(URL.init(string:)) {
                                    Link("Open on \(work.institution) Website", destination: page)
                                }
                            }
                            Divider()
                            Button("Remove from List", role: .destructive) {
                                coordinator.remove(item.id)
                            }
                        }
                }
            }
            .padding(16)

            Text(inkFrame.map { String(localized: "Previews show the six ink colors \($0.name) will display. Right-click a photo for a larger preview, click it to leave it out, or use the menu under it to change how it fits.") }
                ?? String(localized: "Previews show exactly what the TV will display. Click a photo to leave it out (or put back one that was skipped), or use the menu under it to change how it fits."))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.bottom, 16)
        }
        .sheet(item: $editingItem) { item in
            CropEditorView(item: item) { adjustment in
                coordinator.setAdjustment(adjustment, for: item.id)
            }
        }
        .sheet(item: $inkItem) { item in
            EInkPreviewView(items: coordinator.items, displays: inkFrames, startingAt: item.id) { inkItem = nil }
        }
        .sheet(item: $artDetail) { work in
            ArtWorkDetailView(
                work: work,
                isPicked: coordinator.items.contains { $0.origin.artWork == work && $0.isIncluded },
                loader: artLoader,
                pickLabels: (String(localized: "Don't Upload"), String(localized: "Upload")),
                onTogglePick: {
                    if let item = coordinator.items.first(where: { $0.origin.artWork == work }) {
                        coordinator.toggleIncluded(item.id)
                    }
                }
            )
        }
    }
}

private struct PhotoCell: View {
    @EnvironmentObject private var coordinator: UploadCoordinator
    let item: PhotoItem
    /// The E Ink frame it's shown for; nil is the TV.
    let inkSpec: RenderSpec?
    let onAdjustCrop: () -> Void
    @State private var preview: PhotoPreview?
    @State private var loadFailed = false

    private var aspect: CGFloat {
        guard let inkSpec, inkSpec.size.height > 0 else { return 16.0 / 9.0 }
        return inkSpec.size.width / inkSpec.size.height
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.secondary.opacity(0.15))
                    .aspectRatio(aspect, contentMode: .fit)
                    .overlay {
                        if let preview {
                            Image(nsImage: preview.image)
                                .resizable()
                                .aspectRatio(aspect, contentMode: .fill)
                        } else if loadFailed {
                            Image(systemName: "photo.badge.exclamationmark")
                                .foregroundStyle(.secondary)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay {
                        if !item.isIncluded {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(.black.opacity(0.55))
                                .overlay {
                                    if item.isSimilarDuplicate {
                                        Label("Similar photo skipped", systemImage: "square.on.square")
                                            .foregroundStyle(.white)
                                    } else {
                                        Label("Skipped", systemImage: "eye.slash")
                                            .foregroundStyle(.white)
                                    }
                                }
                        }
                    }

                StatusBadge(status: item.status)
                    .padding(6)
            }
            .overlay(alignment: .topLeading) {
                if item.similarKeeper != nil {
                    SimilarBadge(item: item, others: coordinator.similarPhotos(to: item.id))
                        .padding(6)
                }
            }

            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let reason = item.status.failureReason {
                        Text(reason)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .help(reason)
                            .textSelection(.enabled)
                    } else if item.isSimilarDuplicate,
                              let keeper = coordinator.items.first(where: { $0.id == item.similarKeeper }) {
                        Text("Looks like \(keeper.name)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                        Text(item.group)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .help(item.origin.artWork?.attribution ?? item.group)
                    }
                }
                Spacer(minLength: 4)
                if let preview {
                    fitMenu(currentMode: preview.mode)
                }
            }
        }
        .contentShape(Rectangle())
        // Re-render whenever the fit or crop changes.
        .task(id: "\(item.id)|\(item.adjustment.key)|\(inkSpec?.key ?? "")") {
            let loaded = await coordinator.previews.preview(for: item, spec: inkSpec)
            if !Task.isCancelled {
                preview = loaded
                loadFailed = loaded == nil
            }
        }
    }
}

extension PhotoCell {
    /// The pull-down under each photo for switching between automatic, smart crop and blurred fill.
    fileprivate func fitMenu(currentMode: FitMode) -> some View {
        Menu {
            Picker("Fit", selection: Binding(
                get: { item.adjustment.fit },
                set: { fit in
                    var adjustment = item.adjustment
                    adjustment.fit = fit
                    // A hand-placed crop only belongs to smart crop.
                    if fit != .smartCrop { adjustment.crop = nil }
                    coordinator.setAdjustment(adjustment, for: item.id)
                }
            )) {
                ForEach(PhotoAdjustment.Fit.allCases, id: \.self) { fit in
                    Text(fit.label).tag(fit)
                }
            }
            .pickerStyle(.inline)
            Divider()
            Button("Adjust Crop…", action: onAdjustCrop)
        } label: {
            Label(menuTitle(currentMode: currentMode), systemImage: currentMode.systemImage)
                .labelStyle(.titleAndIcon)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .font(.caption2)
        .disabled(coordinator.isWorking)
        .help("Change how this photo fills the TV")
    }

    private func menuTitle(currentMode: FitMode) -> String {
        if item.adjustment.crop != nil { return String(localized: "Custom crop") }
        return currentMode.label
    }
}

private struct StatusBadge: View {
    let status: UploadStatus

    var body: some View {
        switch status {
        case .pending:
            EmptyView()
        case .waiting:
            badge("clock", .secondary, help: String(localized: "Waiting"))
        case .preparing, .uploading:
            ProgressView()
                .controlSize(.small)
                .padding(4)
                .background(.thinMaterial, in: Circle())
                .help(status == .uploading ? "Uploading" : "Preparing")
        case .uploaded:
            badge("checkmark.circle.fill", .green, help: String(localized: "Uploaded"))
        case .alreadyOnTV:
            badge("checkmark.circle", .blue, help: String(localized: "Already on the TV"))
        case .failed(let message):
            badge("exclamationmark.triangle.fill", .orange, help: message)
        }
    }

    private func badge(_ symbol: String, _ color: Color, help: String) -> some View {
        Image(systemName: symbol)
            .font(.title3)
            .foregroundStyle(color)
            .padding(3)
            .background(.thinMaterial, in: Circle())
            .help(help)
    }
}

/// Marks a photo that belongs to a set of similar photos: the one being uploaded, or one skipped in its favor.
private struct SimilarBadge: View {
    let item: PhotoItem
    let others: [PhotoItem]

    var body: some View {
        Label(title, systemImage: "square.on.square")
            .labelStyle(.titleAndIcon)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(.thinMaterial, in: Capsule())
            .foregroundStyle(item.isSimilarKeeper ? Color.primary : Color.orange)
            .help(help)
    }

    private var title: String {
        item.isSimilarKeeper ? String(localized: "Keeping 1 of \(others.count + 1)") : String(localized: "Similar")
    }

    private var help: String {
        var names = others.prefix(4).map(\.name).joined(separator: ", ")
        if others.count > 4 { names = String(localized: "\(names) and \(others.count - 4) more") }
        if item.isSimilarKeeper {
            return String(localized: "Looks like \(names). This one is uploaded and the others are skipped unless you click them.")
        }
        return String(localized: "Looks like \(names). Click to upload it anyway, or right-click to upload it instead.")
    }
}
