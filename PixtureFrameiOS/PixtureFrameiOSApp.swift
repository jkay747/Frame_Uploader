import SwiftUI

/// PixtureFrame for iPhone and iPad: finds a Frame TV, pairs with it and sends it photos from the photo picker.
///
/// It shares the TV protocol, imaging and settings code with the Mac app. The files it uses from
/// `PixtureFrame/` are listed in the project under "Exceptions for PixtureFrame folder".
@main
struct PixtureFrameiOSApp: App {
    @StateObject private var tvStore = TVStore.shared
    @StateObject private var photos = MobilePhotoList()
    @StateObject private var sender = MobileSender()

    init() {
        AppSettings.registerDefaults()
    }

    var body: some Scene {
        WindowGroup {
            MobileContentView()
                .environmentObject(tvStore)
                .environmentObject(photos)
                .environmentObject(sender)
        }
    }
}
