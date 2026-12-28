import Foundation

/// UserDefaults keys shared by the settings screens (via @AppStorage) and the upload pipeline.
enum SettingsKey {
    static let tvHost = "tvHost"
    static let matteType = "matteType"
    static let matteColor = "matteColor"
    static let slideshowEnabled = "slideshowEnabled"
    static let slideshowMinutes = "slideshowMinutes"
    static let slideshowShuffle = "slideshowShuffle"
    static let replacePrevious = "replacePrevious"
    static let skipDuplicates = "skipDuplicates"
    static let tvMatteTypes = "tvMatteTypes"
    static let tvMatteColors = "tvMatteColors"
    static let autoRefreshEnabled = "autoRefreshEnabled"
    static let refreshFrequency = "refreshFrequency"
    static let refreshMinuteOfDay = "refreshMinuteOfDay"
    static let refreshWeekday = "refreshWeekday"
    /// For the "Every … minutes" schedule, 1–120.
    static let refreshIntervalMinutes = "refreshIntervalMinutes"
    /// When the schedule last ran (seconds since 1970). Scheduled times are counted from here.
    static let lastScheduledRefresh = "lastScheduledRefresh"
    /// Different connected albums on different days of the week.
    static let dayScheduleEnabled = "dayScheduleEnabled"
    /// When the day's albums change over, in minutes after midnight.
    static let dayChangeMinuteOfDay = "dayChangeMinuteOfDay"
    /// Weekdays (1 = Sunday … 7) whose photos are shuffled.
    static let shuffledDays = "shuffledDays"
    /// The day (see `DaySchedule.dayKey`) whose albums were last put on the TV.
    static let appliedScheduleDay = "appliedScheduleDay"
    /// The `FrameMode` (home, guest, party) the TV was last changed over to.
    static let appliedGuestMode = "appliedGuestMode"
    /// Look for photos that resemble each other and skip all but one of each set.
    static let skipSimilar = "skipSimilar"
    /// A `SimilarityLevel` raw value.
    static let similarityLevel = "similarityLevel"
    /// Leave photos that look boring (no clear subject, blurry, receipts) unticked in the selection sheet.
    static let skipBoring = "skipBoring"
    /// How much more forgiving the boring-photo check has become (0 … 0.3) because the user keeps
    /// ticking flagged photos back.
    static let boringLeniency = "boringLeniency"
    /// A free Flickr API key, needed to search Flickr Commons.
    static let flickrAPIKey = "flickrAPIKey"
    /// Mix a few public-domain artworks into the upload list.
    static let artMixInEnabled = "artMixInEnabled"
    /// How many artworks to mix in.
    static let artMixInCount = "artMixInCount"
    /// Where they come from: "preset:<id>" (see `ArtPreset`) or "album:<uuid>" (see `ArtAlbumStore`).
    static let artMixInSource = "artMixInSource"
    /// What identifies the TV (see `TVIdentity`), and the address it was learned at.
    static let tvIdentity = "tvIdentity"
    static let tvIdentityHost = "tvIdentityHost"

    /// Settings each TV has its own copy of, in its `TVSettings` store. The rest (similar photos,
    /// art mix-in, the Flickr key, the automatic refresh switch) are the app's, in UserDefaults.standard.
    static let perTV = [
        tvHost, tvIdentity, tvIdentityHost, matteType, matteColor,
        slideshowEnabled, slideshowMinutes, slideshowShuffle, replacePrevious, skipDuplicates,
        tvMatteTypes, tvMatteColors, refreshFrequency, refreshMinuteOfDay, refreshWeekday,
        refreshIntervalMinutes, lastScheduledRefresh, dayScheduleEnabled, dayChangeMinuteOfDay,
        shuffledDays, appliedScheduleDay, appliedGuestMode,
    ]
}

enum AppSettings {
    // Keep these in sync with the default values on the @AppStorage properties in the views.
    static let defaultMatteType = "none"
    static let defaultMatteColor = "polar"
    static let defaultSlideshowEnabled = true
    static let defaultSlideshowMinutes = 15
    static let defaultSlideshowShuffle = true
    static let defaultReplacePrevious = true
    static let defaultSkipDuplicates = true
    static let defaultAutoRefreshEnabled = false
    static let defaultRefreshFrequency = RefreshFrequency.daily.rawValue
    static let defaultRefreshMinuteOfDay = 6 * 60
    static let defaultRefreshWeekday = 2
    static let defaultRefreshIntervalMinutes = 15
    static let defaultDayScheduleEnabled = false
    static let defaultDayChangeMinuteOfDay = 5 * 60
    static let defaultSkipSimilar = true
    static let defaultSimilarityLevel = SimilarityLevel.balanced.rawValue
    static let defaultSkipBoring = false
    static let defaultArtMixInEnabled = false
    static let defaultArtMixInCount = 10
    static let defaultArtMixInSource = "preset:hokusai"

    static func registerDefaults() {
        registerTVDefaults(on: .standard)
        UserDefaults.standard.register(defaults: [
            SettingsKey.autoRefreshEnabled: defaultAutoRefreshEnabled,
            SettingsKey.skipSimilar: defaultSkipSimilar,
            SettingsKey.similarityLevel: defaultSimilarityLevel,
            SettingsKey.skipBoring: defaultSkipBoring,
            SettingsKey.boringLeniency: 0.0,
            SettingsKey.flickrAPIKey: "",
            SettingsKey.artMixInEnabled: defaultArtMixInEnabled,
            SettingsKey.artMixInCount: defaultArtMixInCount,
            SettingsKey.artMixInSource: defaultArtMixInSource,
        ])
    }

    /// Defaults for one TV's own settings.
    static func registerTVDefaults(on defaults: UserDefaults) {
        defaults.register(defaults: [
            SettingsKey.tvHost: "",
            SettingsKey.matteType: defaultMatteType,
            SettingsKey.matteColor: defaultMatteColor,
            SettingsKey.slideshowEnabled: defaultSlideshowEnabled,
            SettingsKey.slideshowMinutes: defaultSlideshowMinutes,
            SettingsKey.slideshowShuffle: defaultSlideshowShuffle,
            SettingsKey.replacePrevious: defaultReplacePrevious,
            SettingsKey.skipDuplicates: defaultSkipDuplicates,
            SettingsKey.refreshFrequency: defaultRefreshFrequency,
            SettingsKey.refreshMinuteOfDay: defaultRefreshMinuteOfDay,
            SettingsKey.refreshWeekday: defaultRefreshWeekday,
            SettingsKey.refreshIntervalMinutes: defaultRefreshIntervalMinutes,
            SettingsKey.dayScheduleEnabled: defaultDayScheduleEnabled,
            SettingsKey.dayChangeMinuteOfDay: defaultDayChangeMinuteOfDay,
            SettingsKey.shuffledDays: Array(1...7),
        ])
    }

    /// Accepts "192.168.1.20", "http://192.168.1.20/", " frame.local " and returns the bare host.
    static func normalizedHost(_ raw: String) -> String {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = host.range(of: "://") {
            host = String(host[range.upperBound...])
        }
        if let slash = host.firstIndex(of: "/") {
            host = String(host[..<slash])
        }
        // Drop a port if one was typed; the app picks the TV's ports itself.
        if host.filter({ $0 == ":" }).count == 1, let colon = host.firstIndex(of: ":") {
            host = String(host[..<colon])
        }
        return host
    }
}

/// A snapshot of the settings that drive one upload run.
struct UploadOptions {
    /// The TV this run is for.
    var tvID: UUID
    /// The TV's saved address. The TV may turn out to be somewhere else; see `TVLocator`.
    var host: String
    var matteID: String
    var skipDuplicates: Bool
    var replacePrevious: Bool
    var slideshowEnabled: Bool
    var slideshowMinutes: Int
    var slideshowShuffle: Bool
    /// Whose photos these are: "replace previous" only removes photos with the same owner.
    var owner: UploadOwner = .manual
    /// Shown before "Photo 3 of 20" in the status line, e.g. the album being refreshed.
    var label: String?
    /// A refresh: don't change which photo the TV shows unless something changed.
    var isRefresh = false

    /// Upload history and pairing for the TV are filed under this.
    var tvKey: String { tvID.uuidString }

    /// The TV's settings as they are now.
    static func current(for tv: FrameTV) -> UploadOptions {
        let defaults = tv.defaults
        return UploadOptions(
            tvID: tv.id,
            host: AppSettings.normalizedHost(defaults.string(forKey: SettingsKey.tvHost) ?? ""),
            matteID: Matte.id(
                type: defaults.string(forKey: SettingsKey.matteType) ?? AppSettings.defaultMatteType,
                color: defaults.string(forKey: SettingsKey.matteColor) ?? AppSettings.defaultMatteColor
            ),
            skipDuplicates: defaults.bool(forKey: SettingsKey.skipDuplicates),
            replacePrevious: defaults.bool(forKey: SettingsKey.replacePrevious),
            slideshowEnabled: defaults.bool(forKey: SettingsKey.slideshowEnabled),
            slideshowMinutes: defaults.integer(forKey: SettingsKey.slideshowMinutes),
            slideshowShuffle: defaults.bool(forKey: SettingsKey.slideshowShuffle)
        )
    }
}

/// Samsung's mat ("matte") identifiers are "<style>_<color>", or "none" for a full-screen photo.
enum Matte {
    /// Styles that suit a full 16:9 photo. The TV's own list replaces this once the app has connected.
    static let defaultTypes = ["none", "modernthin", "modern", "modernwide", "flexible", "shadowbox"]
    static let defaultColors = [
        "polar", "black", "neutral", "antique", "warm", "sand", "seafoam", "sage",
        "burgandy", "navy", "apricot", "byzantine", "lavender", "redorange", "skyblue", "turqoise",
    ]

    static func id(type: String, color: String) -> String {
        type == "none" ? "none" : "\(type)_\(color)"
    }

    static func displayName(_ raw: String) -> String {
        let names = [
            "none": String(localized: "None (full screen)"),
            "modernthin": String(localized: "Modern – thin"),
            "modern": String(localized: "Modern"),
            "modernwide": String(localized: "Modern – wide"),
            "flexible": String(localized: "Flexible"),
            "shadowbox": String(localized: "Shadow box"),
            "panoramic": String(localized: "Panoramic"),
            "triptych": String(localized: "Triptych"),
            "mix": String(localized: "Mix"),
            "squares": String(localized: "Squares"),
            "polar": String(localized: "Polar white"),
            "black": String(localized: "Black"),
            "neutral": String(localized: "Neutral"),
            "antique": String(localized: "Antique"),
            "warm": String(localized: "Warm"),
            "sand": String(localized: "Sand"),
            "seafoam": String(localized: "Seafoam"),
            "sage": String(localized: "Sage"),
            "navy": String(localized: "Navy"),
            "apricot": String(localized: "Apricot"),
            "byzantine": String(localized: "Byzantine"),
            "lavender": String(localized: "Lavender"),
            "burgandy": String(localized: "Burgundy"),
            "redorange": String(localized: "Red-orange"),
            "skyblue": String(localized: "Sky blue"),
            "turqoise": String(localized: "Turquoise"),
        ]
        if let name = names[raw] { return name }
        return raw.prefix(1).uppercased() + String(raw.dropFirst())
    }

    /// The mats this TV offered when it was last connected, from its settings store.
    static func availableTypes(in defaults: UserDefaults) -> [String] {
        let stored = defaults.stringArray(forKey: SettingsKey.tvMatteTypes) ?? []
        return stored.isEmpty ? defaultTypes : stored
    }

    static func availableColors(in defaults: UserDefaults) -> [String] {
        let stored = defaults.stringArray(forKey: SettingsKey.tvMatteColors) ?? []
        return stored.isEmpty ? defaultColors : stored
    }
}

/// Slideshow intervals offered by the TV's own Art Mode menu, in minutes.
struct SlideshowInterval: Identifiable {
    let minutes: Int
    let label: String

    var id: Int { minutes }

    static let options = [
        SlideshowInterval(minutes: 3, label: String(localized: "Every 3 minutes")),
        SlideshowInterval(minutes: 15, label: String(localized: "Every 15 minutes")),
        SlideshowInterval(minutes: 60, label: String(localized: "Every hour")),
        SlideshowInterval(minutes: 720, label: String(localized: "Every 12 hours")),
        SlideshowInterval(minutes: 1440, label: String(localized: "Every day")),
        SlideshowInterval(minutes: 10080, label: String(localized: "Every week")),
    ]

    /// For the middle of a sentence: "every 3 minutes".
    static func label(for minutes: Int) -> String {
        minutes == 10_080 ? String(localized: "every week") : IntervalUnit.describeEvery(minutes)
    }
}

/// Pairing tokens issued by each TV. They're filed under the TV's ID, because two houses can
/// easily have TVs at the same address. (Before several TVs, they were filed under the address.)
enum TokenStore {
    private static func key(_ tvID: UUID) -> String { "tvToken.\(tvID.uuidString)" }

    static func token(forTV tvID: UUID) -> String? {
        UserDefaults.standard.string(forKey: key(tvID))
    }

    static func save(_ token: String, forTV tvID: UUID) {
        UserDefaults.standard.set(token, forKey: key(tvID))
    }

    static func remove(forTV tvID: UUID) {
        UserDefaults.standard.removeObject(forKey: key(tvID))
    }

    /// A token saved under an address by an older version of the app.
    static func legacyToken(for host: String) -> String? {
        UserDefaults.standard.string(forKey: "tvToken.\(host)")
    }
}

enum TVHelp {
    static let findIPAddress = String(localized: """
        Press the Home button on your Samsung remote.

        1. Go to Settings.
        2. Select General (or Connection / System depending on your Tizen year).
        3. Choose Network or Device Name.
        """)
}
