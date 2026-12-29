import AppKit
import SwiftUI

/// The ticked photos as an E Ink frame will show them: the same picture the frame gets, in its six ink colors.
struct EInkPreviewView: View {
    let items: [PhotoItem]
    let displays: [SavedDisplay]
    let onDone: () -> Void

    @State private var index: Int
    @State private var displayID: UUID?
    @State private var image: NSImage?
    @State private var problem: String?

    init(items: [PhotoItem], displays: [SavedDisplay], startingAt itemID: PhotoItem.ID? = nil, onDone: @escaping () -> Void) {
        self.items = items
        self.displays = displays
        self.onDone = onDone
        _index = State(initialValue: items.firstIndex { $0.id == itemID } ?? 0)
        _displayID = State(initialValue: displays.first?.id)
    }

    private var item: PhotoItem? { items.indices.contains(index) ? items[index] : nil }
    private var display: SavedDisplay? { displays.first { $0.id == displayID } ?? displays.first }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("E Ink Preview").font(.title2.weight(.semibold))
                    if let item {
                        Text(item.name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer()
                if displays.count > 1 {
                    Picker("Frame", selection: $displayID) {
                        ForEach(displays) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                    .fixedSize()
                }
            }

            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.12))
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .padding(8)
                        .accessibilityLabel("The photo in the frame's six ink colors")
                } else if let problem {
                    Label(problem, systemImage: "photo.badge.exclamationmark").foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Text("This is the picture the frame gets, made from its six inks: black, white, yellow, red, blue and green. Colors look softer than on this screen's photos, and fine dots blend together from a few steps away.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                if items.count > 1 {
                    Button { index -= 1 } label: { Image(systemName: "chevron.left") }
                        .disabled(index == 0)
                        .keyboardShortcut(.leftArrow, modifiers: [])
                        .accessibilityLabel("Previous photo")
                    Text("\(index + 1) of \(items.count)").monospacedDigit().foregroundStyle(.secondary)
                    Button { index += 1 } label: { Image(systemName: "chevron.right") }
                        .disabled(index >= items.count - 1)
                        .keyboardShortcut(.rightArrow, modifiers: [])
                        .accessibilityLabel("Next photo")
                }
                Spacer()
                Button("Done", action: onDone).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 640, idealWidth: 820, minHeight: 560, idealHeight: 720)
        .task(id: "\(index)|\(display?.id.uuidString ?? "")") { await load() }
    }

    private func load() async {
        image = nil
        problem = nil
        guard let item, let spec = display?.renderSpec else { return }
        do {
            let data = try await PhotoLoader.data(for: item.origin)
            let adjustment = item.adjustment
            let viewable = try await Task.detached(priority: .userInitiated) {
                try PhotoProcessor.shared.makeImage(from: data, spec: spec, adjustment: adjustment).viewable
            }.value
            guard !Task.isCancelled else { return }
            image = NSImage(data: viewable)
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }
}
