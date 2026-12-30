import SwiftUI

/// PixtureFrame for iPad: finds a Frame TV, pairs with it and sends it photos from the photo picker.
///
/// It shares the TV protocol, imaging and settings code with the Mac app. The files it uses from
/// `PixtureFrame/` are listed in the project under "Exceptions for PixtureFrame folder".
@main
struct PixtureFrameiPadApp: App {
    @StateObject private var tvStore = TVStore.shared
    @StateObject private var photos = PadPhotoList()
    @StateObject private var sender = PadSender()

    init() {
        AppSettings.registerDefaults()
    }

    var body: some Scene {
        WindowGroup {
            PadContentView()
                .environmentObject(tvStore)
                .environmentObject(photos)
                .environmentObject(sender)
        }
    }
}
