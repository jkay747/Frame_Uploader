import SwiftUI

/// The "Choose…" popover next to "Mix in public domain art": how many works, and from where.
struct ArtMixInOptionsView: View {
    @Binding var count: Int
    @Binding var source: String
    let onMixAgain: () -> Void
    let onBrowse: () -> Void

    @ObservedObject private var albums = ArtAlbumStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Mix in public domain art").font(.headline)
            Stepper(value: $count, in: ArtMixIn.countRange) {
                Text("\(count) work\(count == 1 ? "" : "s"), picked at random")
            }
            Picker("From", selection: $source) {
                Section("Ideas") {
                    ForEach(ArtPreset.all) { preset in
                        Text("\(preset.name) (\(preset.provider.name))")
                            .tag(ArtMixIn.Source.preset(preset).rawValue)
                    }
                }
                if !albums.albums.isEmpty {
                    Section("Your art albums") {
                        ForEach(albums.albums) { album in
                            Text("\(album.name) (\(album.works.count))")
                                .tag(ArtMixIn.Source.album(album.id).rawValue)
                        }
                    }
                }
            }
            Text("The works are placed at random spots among your photos, with the same preview, fit and skip controls. Turning the checkbox off takes them back out.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Browse Public Domain Art…", action: onBrowse)
                Spacer()
                Button("Mix Again", action: onMixAgain)
                    .help("Pick a different set of works")
            }
        }
        .padding(16)
        .frame(width: 400)
    }
}
