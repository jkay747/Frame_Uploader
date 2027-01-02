// Checks that a hub only reads a picture list when it changed. From the repository's root:
//   swiftc Checks/Hub/main.swift PixtureFrame/Hub/VersionedLists.swift -o /tmp/hub-checks && /tmp/hub-checks
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok    \(what)" : "FAIL  \(what)")
    if !ok { failures += 1 }
}

struct Offline: Error {}

let start = Date(timeIntervalSince1970: 1_800_000_000)
let lists = VersionedLists<String>()
var cloud = ["beach"]
var reads = 0
@MainActor func ask(_ version: UUID?, frame key: String = "den", after seconds: Double = 0) async throws -> [String] {
    try await lists.items(key, version: version, now: start.addingTimeInterval(seconds)) { reads += 1; return cloud }
}

let first = UUID(), second = UUID()
for number in 0..<100 { _ = try await ask(first, after: Double(number) * 30) }
check(reads == 1, "read once while nothing changes")
cloud = ["beach", "dog"]
let changed = try await ask(second, after: 3000)
check(changed == cloud && reads == 2, "read again when the version changes")
_ = try await ask(second, frame: "hall", after: 3000)
check(reads == 3, "each frame has its own list")
_ = try await ask(second, after: 3000 + VersionedLists<String>.recheckAfter)
check(reads == 4, "read again after a few hours anyway")
_ = try await ask(second, after: 0)
check(reads == 5, "read again when the clock went back")
_ = try await ask(nil); _ = try await ask(nil)
check(reads == 7, "always read when the cloud gives no version")

let third = UUID()
do {
    _ = try await lists.items("den", version: third, now: start) { throw Offline() }
    check(false, "a failed read is an error")
} catch { check(error is Offline, "a failed read is an error, not an empty list") }
let retried = try await ask(third)
check(retried == cloud && reads == 8, "and is tried again")
lists.forget()
_ = try await ask(third)
check(reads == 9, "forgotten after signing out")

exit(failures == 0 ? 0 : 1)
