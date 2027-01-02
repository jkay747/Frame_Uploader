import Foundation

/// The yearly PixtureFrame Cloud plans. They pay for what runs in the cloud: hubs and remote frames, web feeds,
/// and parties guests join from anywhere. Everything on the Mac itself works without one.
enum CloudPlan: String, CaseIterable, Identifiable {
    // Also in supabase/functions/record-purchase/index.ts and Config/PixtureFrame.storekit.
    case homes5 = "com.kay2ventures.FrameUploader.cloud5"
    case homes10 = "com.kay2ventures.FrameUploader.cloud10"
    case homes20 = "com.kay2ventures.FrameUploader.cloud20"

    var id: String { rawValue }

    var homes: Int {
        switch self {
        case .homes5: return 5
        case .homes10: return 10
        case .homes20: return 20
        }
    }
}

/// How many homes a plan covers, and until when.
struct CloudCover: Codable, Equatable {
    var homes: Int
    var until: Date

    /// A plan keeps working this long past its date: renewing can take a while to get here, and a hub at an empty
    /// house shouldn't stop because of that.
    static let grace: TimeInterval = 14 * 24 * 60 * 60

    func homes(at now: Date) -> Int { now < until.addingTimeInterval(Self.grace) ? homes : 0 }

    /// The biggest plan that still counts. Products that aren't plans are left out.
    static func best(_ bought: [(productID: String, until: Date?)], now: Date = Date()) -> CloudCover? {
        bought
            .compactMap { item -> CloudCover? in
                guard let plan = CloudPlan(rawValue: item.productID), let until = item.until else { return nil }
                return CloudCover(homes: plan.homes, until: until)
            }
            .filter { $0.homes(at: now) > 0 }
            .max { ($0.homes, $0.until) < ($1.homes, $1.until) }
    }
}
