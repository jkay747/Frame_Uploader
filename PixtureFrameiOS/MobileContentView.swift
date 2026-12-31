import PhotosUI
import SwiftUI

/// The app's one screen: the picked photos as the TV will show them, and the button that sends them.
struct MobileContentView: View {
    @EnvironmentObject private var tvStore: TVStore
    @EnvironmentObject private var list: MobilePhotoList
    @EnvironmentObject private var sender: MobileSender

    @State private var picked: [PhotosPickerItem] = []
    @State private var isPicking = false
    /// The TV being set up in the sheet.
    @State private var setup: FrameTV?

    private var tv: FrameTV { tvStore.activeTV }
    private var isSetUp: Bool { !tv.host.isEmpty }

    var body: some View {
        NavigationStack {
            Group {
                if !isSetUp {
                    ContentUnavailableView {
                        Label("Set Up Your Frame TV", systemImage: "tv")
                    } description: {
                        Text("PixtureFrame looks for Samsung Frame TVs on the Wi-Fi this device is on.")
                    } actions: {
                        Button("Search for Frames") { setup = tv }.buttonStyle(.borderedProminent)
                    }
                } else if list.photos.isEmpty && list.loading == 0 {
                    ContentUnavailableView {
                        Label("Choose photos for \(tv.name)", systemImage: "photo.on.rectangle")
                    } description: {
                        Text("Every photo is fitted to the TV's screen. You see how it will look before you send it.")
                    } actions: {
                        Button("Choose Photos") { isPicking = true }.buttonStyle(.borderedProminent)
                    }
                } else {
                    MobilePhotoGrid()
                }
            }
            .navigationTitle(isSetUp ? tv.name : "PixtureFrame")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .safeAreaInset(edge: .bottom) { MobileSendBar(tv: tv, isSetUp: isSetUp) }
        }
        .photosPicker(isPresented: $isPicking, selection: $picked, matching: .images, preferredItemEncoding: .current)
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            Task { await list.add(items) }
        }
        .sheet(item: $setup) { tv in
            NavigationStack {
                MobileFrameFinderView(tvID: tv.id) {
                    select(tv.id)
                    setup = nil
                }
                .navigationTitle("Set Up Your Frame TV")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { setup = nil }
                    }
                }
            }
        }
        .onChange(of: setup) { old, new in
            // A TV added but never paired shouldn't stay in the list.
            if new == nil, let old, let saved = tvStore.tv(old.id), saved.host.isEmpty { tvStore.removeTV(old.id) }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            if isSetUp {
                Menu {
                    ForEach(tvStore.tvs.filter { !$0.host.isEmpty }) { saved in
                        Button { select(saved.id) } label: {
                            if saved.id == tv.id {
                                Label(saved.name, systemImage: "checkmark")
                            } else {
                                Text(saved.name)
                            }
                        }
                    }
                    Divider()
                    Button("Add a Frame", systemImage: "plus") { setup = tvStore.addTV(in: tv.locationID) }
                    if tvStore.hasSeveralTVs {
                        Button("Remove “\(tv.name)”", systemImage: "trash", role: .destructive) { tvStore.removeTV(tv.id) }
                    }
                } label: {
                    Label("Frame TVs", systemImage: "tv")
                }
                .disabled(sender.isSending)
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if isSetUp {
                MobileMatMenu(tv: tv)
                    .id(tv.id)
                    .disabled(sender.isSending)
                Button("Choose Photos", systemImage: "plus") { isPicking = true }
                    .disabled(sender.isSending)
            }
        }
    }

    private func select(_ id: UUID) {
        guard id != tvStore.activeTVID else { return }
        tvStore.select(id)
        // Photos that are on the other TV haven't been sent to this one.
        list.resetStatuses()
        sender.result = nil
    }
}

/// The mat the TV draws around the photos. Remembered for each TV.
private struct MobileMatMenu: View {
    @AppStorage private var type: String
    @AppStorage private var color: String
    private let types: [String]
    private let colors: [String]

    init(tv: FrameTV) {
        let defaults = tv.defaults
        _type = AppStorage(wrappedValue: AppSettings.defaultMatteType, SettingsKey.matteType, store: defaults)
        _color = AppStorage(wrappedValue: AppSettings.defaultMatteColor, SettingsKey.matteColor, store: defaults)
        types = Matte.availableTypes(in: defaults)
        colors = Matte.availableColors(in: defaults)
    }

    var body: some View {
        Menu {
            Picker("Style", selection: $type) {
                ForEach(types, id: \.self) { Text(Matte.displayName($0)).tag($0) }
            }
            if type != "none" {
                Picker("Color", selection: $color) {
                    ForEach(colors, id: \.self) { Text(Matte.displayName($0)).tag($0) }
                }
                .pickerStyle(.menu)
            }
        } label: {
            Label("Mat", systemImage: "rectangle.inset.filled")
        }
    }
}

private struct MobilePhotoGrid: View {
    @EnvironmentObject private var list: MobilePhotoList
    @EnvironmentObject private var sender: MobileSender
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        ScrollView {
            // Two columns on an iPhone held upright.
            LazyVGrid(columns: [GridItem(.adaptive(minimum: width == .compact ? 150 : 220), spacing: 16, alignment: .top)], spacing: 16) {
                ForEach(list.photos) { photo in
                    MobilePhotoCell(photo: photo, isLocked: sender.isSending)
                }
            }
            .padding()
        }
    }
}

private struct MobilePhotoCell: View {
    let photo: MobilePhoto
    /// Nothing can be changed while photos are being sent.
    let isLocked: Bool
    @EnvironmentObject private var list: MobilePhotoList

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.black
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    if let preview = photo.preview {
                        Image(decorative: preview, scale: 1).resizable().scaledToFit()
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .topTrailing) { badge.padding(8) }
            HStack {
                Menu {
                    Picker("Fit", selection: Binding(
                        get: { photo.fit },
                        set: { fit in Task { await list.setFit(fit, for: photo.id) } }
                    )) {
                        ForEach(PhotoAdjustment.Fit.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                } label: {
                    Label(photo.fit.label, systemImage: "crop")
                        .font(.subheadline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                Spacer()
                Button(role: .destructive) { list.remove(photo.id) } label: {
                    Label("Remove from List", systemImage: "trash").labelStyle(.iconOnly)
                }
            }
            .disabled(isLocked)
            if case .failed(let reason) = photo.status {
                Text(reason).font(.caption).foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder private var badge: some View {
        switch photo.status {
        case .pending:
            EmptyView()
        case .preparing, .sending:
            ProgressView().padding(6).background(.regularMaterial, in: Circle())
        case .sent:
            Label("On the TV", systemImage: "checkmark.circle.fill")
                .font(.caption.bold())
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.regularMaterial, in: Capsule())
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .padding(6)
                .background(.regularMaterial, in: Circle())
        }
    }
}

/// Progress while sending, how the last send went, and the Send button.
private struct MobileSendBar: View {
    let tv: FrameTV
    let isSetUp: Bool
    @EnvironmentObject private var list: MobilePhotoList
    @EnvironmentObject private var sender: MobileSender

    var body: some View {
        if isSetUp, sender.isSending || !list.photos.isEmpty || list.loading > 0 || list.unreadable > 0 {
            VStack(alignment: .leading, spacing: 10) {
                if sender.isSending {
                    sending
                } else {
                    if let result = sender.result { summary(result) }
                    if list.unreadable > 0 {
                        Label("\(list.unreadable) photos couldn't be read.", systemImage: "exclamationmark.triangle")
                    }
                    if list.loading > 0 {
                        HStack {
                            ProgressView()
                            Text("Adding \(list.loading) photos…").foregroundStyle(.secondary)
                        }
                    }
                    HStack {
                        Button("Clear") {
                            list.removeAll()
                            list.unreadable = 0
                            sender.result = nil
                        }
                        Spacer()
                        Button("Send \(list.waiting.count) Photos to \(tv.name)") { sender.send(list, to: tv) }
                            .buttonStyle(.borderedProminent)
                            .disabled(list.waiting.isEmpty || list.loading > 0)
                    }
                }
            }
            .padding()
            .background(.bar)
        }
    }

    private var sending: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: sender.progress)
                Text(sender.isStopping ? String(localized: "Stopping…") : sender.statusText)
                backgroundNote
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("Stop", role: .destructive) { sender.stop() }
                .buttonStyle(.bordered)
                .disabled(sender.isStopping)
        }
    }

    private var backgroundNote: Text {
        if #available(iOS 26.0, *) {
            return Text("You can use other apps while your photos are sent.")
        }
        return Text("Keep PixtureFrame open until it's done. If you leave, it carries on when you come back.")
    }

    @ViewBuilder private func summary(_ result: MobileSendResult) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let reason = result.stopReason {
                Label(reason, systemImage: "exclamationmark.triangle")
            } else if result.cancelled {
                Label("Stopped before it finished.", systemImage: "stop.circle")
            }
            if result.failed > 0 {
                Text("Uploaded \(result.sent) photos, but failed to upload \(result.failed).")
            } else if result.sent > 0 {
                Label("Uploaded \(result.sent) photos.", systemImage: "checkmark.circle")
            }
            Group {
                if result.sent > 0, result.seconds > 0 {
                    Text("Sent \(megabytes(result)) MB in \(seconds(result.seconds)) s (about \(seconds(result.seconds / Double(result.sent))) s per photo).")
                }
                if result.reconnects > 0 {
                    Text("The connection to the TV dropped and was restored \(result.reconnects) times.")
                }
                ForEach(result.notes, id: \.self) { Text($0) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func megabytes(_ result: MobileSendResult) -> String {
        (Double(result.bytes) / 1_000_000).formatted(.number.precision(.fractionLength(1)))
    }

    private func seconds(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0)))
    }
}
