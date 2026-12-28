import AppKit
import SwiftUI

struct AlbumPickerView: View {
    var title = String(localized: "Choose Photos Albums")
    var actionTitle = String(localized: "Add")
    /// List iCloud shared albums before the rest (when connecting albums).
    var sharedFirst = false
    let onAdd: ([PhotoAlbum]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var albums: [PhotoAlbum] = []
    @State private var selection: Set<PhotoAlbum.ID> = []
    @State private var state: LoadState = .loading

    private enum LoadState {
        case loading, loaded, denied
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)

            Group {
                switch state {
                case .loading:
                    ProgressView("Reading your Photos library…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .denied:
                    VStack(spacing: 10) {
                        Text(PhotoLibraryError.accessDenied.localizedDescription)
                            .multilineTextAlignment(.center)
                        Button("Open Privacy Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .loaded where albums.isEmpty:
                    Text("No albums with photos were found.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .loaded:
                    List(albums, selection: $selection) { album in
                        HStack {
                            Image(systemName: album.isShared ? "person.2.crop.square.stack" : "rectangle.stack")
                                .foregroundStyle(.secondary)
                            Text(album.title)
                            if album.isShared {
                                Text("Shared")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("\(album.count)")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    .listStyle(.bordered)
                    Text("Hold ⌘ to select more than one album.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(actionTitle) {
                    // Keep the library's order rather than the order of clicks.
                    onAdd(albums.filter { selection.contains($0.id) })
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selection.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440, height: 500)
        .task { await load() }
    }

    private func load() async {
        guard await PhotoLibrary.requestAccess() else {
            state = .denied
            return
        }
        let found = await Task.detached(priority: .userInitiated) { PhotoLibrary.albums() }.value
        // Library order within each group.
        albums = sharedFirst ? found.filter(\.isShared) + found.filter { !$0.isShared } : found
        state = .loaded
    }
}
