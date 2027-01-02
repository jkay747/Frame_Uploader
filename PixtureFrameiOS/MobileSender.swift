import SwiftUI
import UIKit
import os

/// How a send went, for the window.
struct MobileSendResult {
    var sent = 0
    var failed = 0
    var reconnects = 0
    var bytes = 0
    var seconds = 0.0
    var cancelled = false
    /// Why the send stopped before the end, if it did.
    var stopReason: String?
    var notes: [String] = []
}

/// Sends the waiting photos to a Frame TV, one after another, reconnecting when the TV drops the connection.
@MainActor
final class MobileSender: ObservableObject {
    @Published private(set) var isSending = false
    @Published private(set) var isStopping = false
    @Published private(set) var progress = 0.0
    @Published private(set) var statusText = ""
    @Published var result: MobileSendResult?

    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "ios-send")
    private let background = MobileBackgroundSend()
    private var task: Task<Void, Never>?

    func send(_ list: MobilePhotoList, to tv: FrameTV) {
        let photos = list.waiting
        guard !isSending, !photos.isEmpty else { return }
        isSending = true
        isStopping = false
        progress = 0
        result = nil
        UIApplication.shared.isIdleTimerDisabled = true
        let title = String(localized: "Sending photos to \(tv.name)")
        background.begin(total: photos.count, title: title) { [weak self] in self?.stop() }
        task = Task {
            let started = ContinuousClock.now
            var result = await run(photos, in: list, tv: tv, title: title)
            result.seconds = Double((ContinuousClock.now - started).components.seconds)
            background.end(success: result.stopReason == nil && !result.cancelled)
            UIApplication.shared.isIdleTimerDisabled = false
            self.result = result
            statusText = ""
            isSending = false
            isStopping = false
        }
    }

    func stop() {
        guard isSending else { return }
        isStopping = true
        task?.cancel()
    }

    private func run(_ photos: [MobilePhoto], in list: MobilePhotoList, tv: FrameTV, title: String) async -> MobileSendResult {
        var result = MobileSendResult()
        var matteID = UploadOptions.current(for: tv).matteID
        let target = SamsungFrameTarget(tvID: tv.id)
        var onTV: Set<String> = []
        var firstID: String?
        var next: Task<RenderedImage, Error>?

        /// Opens a fresh connection. Coming back from the background, Wi-Fi can need a moment.
        func reconnect() async throws {
            statusText = String(localized: "Lost the connection to the TV. Reconnecting…")
            result.reconnects += 1
            for wait in [1, 3] {
                do {
                    return try await target.reconnect()
                } catch let error as FrameTVError where error.isUnreachable {
                    log.error("Reconnecting failed: \(error.localizedDescription, privacy: .public)")
                    try await Task.sleep(for: .seconds(wait))
                }
            }
            try await target.reconnect()
        }

        /// Sends one photo. If the TV went quiet halfway, reconnects and checks whether it kept the photo
        /// before sending it once more, so the same photo isn't on the TV twice.
        func send(_ image: RenderedImage) async throws -> String {
            do {
                return try await target.send(image, matteID: matteID)
            } catch let error as FrameTVError {
                switch error {
                case .notConnected, .connectionLost, .timeout, .uploadNotConfirmed:
                    log.error("Trying again after: \(error.localizedDescription, privacy: .public)")
                    try Task.checkCancellation()
                    try await reconnect()
                    let new = Set(try await target.list().map(\.id)).subtracting(onTV)
                    if new.count == 1, let id = new.first { return id }
                    return try await target.send(image, matteID: matteID)
                case .tvError("send_image", let code) where matteID != "none":
                    // Maybe the mat is the problem. If the photo also fails without one, report that error.
                    let rejected = matteID
                    let id = try await target.send(image, matteID: "none")
                    matteID = "none"
                    result.notes.append(String(localized: "The TV didn't accept the mat “\(Matte.displayName(rejected))” (Samsung error \(code)), so photos were uploaded without a mat."))
                    return id
                default:
                    throw error
                }
            }
        }

        func startPreparing(_ index: Int) -> Task<RenderedImage, Error>? {
            guard index < photos.count else { return nil }
            let photo = photos[index]
            list.setStatus(.preparing, for: photo.id)
            return Task.detached(priority: .utility) {
                let data = try Data(contentsOf: photo.file)
                let (jpeg, mode) = try PhotoProcessor.shared.makeTVImage(from: data, adjustment: photo.adjustment)
                return RenderedImage.jpeg(jpeg, mode: mode)
            }
        }

        do {
            statusText = String(localized: "Connecting to \(tv.name)… The first time, select Allow on the TV with your remote.")
            try await target.prepare { statusText = $0 }
            onTV = Set(try await target.list().map(\.id))

            next = startPreparing(0)
            for (index, photo) in photos.enumerated() {
                try Task.checkCancellation()
                statusText = String(localized: "Sending \(index + 1) of \(photos.count)…")
                background.update(done: index, title: title, subtitle: statusText)
                guard let current = next else { break }
                // Resize the next photo while this one is on its way to the TV.
                next = startPreparing(index + 1)
                do {
                    let image = try await current.value
                    try Task.checkCancellation()
                    list.setStatus(.sending, for: photo.id)
                    let id = try await send(image)
                    onTV.insert(id)
                    if firstID == nil { firstID = id }
                    result.sent += 1
                    result.bytes += image.payload.count
                    list.setStatus(.sent, for: photo.id)
                } catch is CancellationError {
                    throw CancellationError()
                } catch let error as FrameTVError where error.isConnectionFatal {
                    throw error
                } catch {
                    log.error("\(photo.name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                    result.failed += 1
                    list.setStatus(.failed(error.localizedDescription), for: photo.id)
                }
                progress = Double(index + 1) / Double(photos.count)
                background.update(done: index + 1, title: title, subtitle: statusText)
            }
            // Put the first new photo on screen, so it's clear they arrived.
            if let firstID { try? await target.show(firstID) }
        } catch {
            if Task.isCancelled || error is CancellationError {
                result.cancelled = true
            } else {
                log.error("Send stopped: \(error.localizedDescription, privacy: .public)")
                result.stopReason = error.localizedDescription
            }
        }

        next?.cancel()
        await target.finish()
        // Photos it never got to can be sent again.
        for photo in list.photos where photo.status == .preparing || photo.status == .sending {
            list.setStatus(.pending, for: photo.id)
        }
        return result
    }
}
