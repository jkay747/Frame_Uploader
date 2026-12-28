// Prints a few texts from a built app in every language, to see plurals and placeholders at work.
// swift Checks/Localization/plurals.swift path/to/PixtureFrame.app
import Foundation

guard CommandLine.arguments.count > 1, let app = Bundle(path: CommandLine.arguments[1]) else {
    print("Pass the path of a built PixtureFrame.app")
    exit(1)
}

let samples: [(String, [CVarArg])] = [
    ("%lld photos", [1]), ("%lld photos", [5]),
    ("Send %lld Photos to %@", [1, "Studio"]), ("Send %lld Photos to %@", [3, "Studio"]),
    ("Disconnected “%@” and removed %lld photos from the TV.", ["Paris", 1]),
    ("Disconnected “%@” and removed %lld photos from the TV.", ["Paris", 4]),
    ("%lld of %lld works", [1, 1]), ("%lld of %lld works", [2, 9]),
    ("Found %lld photos that look like others (%lld sets); skipping unless you choose otherwise.", [1, 1]),
    ("Found %lld photos that look like others (%lld sets); skipping unless you choose otherwise.", [7, 3]),
    ("%lld of them are in a connected album, so the next refresh will send them again unless you take them out of the album.", [1]),
    ("%lld of them are in a connected album, so the next refresh will send them again unless you take them out of the album.", [2]),
    ("Sent %lld photos. The hub puts them on “%@” next time it checks.", [1, "Studio"]),
    ("Its %lld TVs and their albums, schedules, settings and upload history are forgotten. Photos already on the TVs stay there.", [1]),
    ("%lld guests sent photos: %lld.", [1, 12]),
    ("Uploaded %lld photos, but failed to upload %lld.", [1, 2]),
    ("%lld%% · %@", [87, "beach"]), ("every %lld minutes", [1]), ("Medium (materials)", []), ("Hey Frame", []),
]

for language in ["en", "fr", "it", "de", "es"] {
    guard let path = app.path(forResource: language, ofType: "lproj"), let bundle = Bundle(path: path) else {
        print("\(language): MISSING")
        continue
    }
    print("— \(language)")
    for (key, arguments) in samples {
        let format = bundle.localizedString(forKey: key, value: "MISSING", table: nil)
        print("  " + String(format: format, locale: Locale(identifier: language), arguments: arguments))
    }
}
