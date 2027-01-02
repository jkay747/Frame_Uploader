// Checks which yearly plan counts, and for how long. From the repository's root:
//   swiftc Checks/Cloud/main.swift PixtureFrame/Store/CloudPlan.swift -o /tmp/cloud-checks && /tmp/cloud-checks
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok    \(what)" : "FAIL  \(what)")
    if !ok { failures += 1 }
}

let now = Date(timeIntervalSince1970: 1_800_000_000)
let day: TimeInterval = 86_400
let five = CloudPlan.homes5.rawValue, twenty = CloudPlan.homes20.rawValue
func homes(_ bought: [(productID: String, until: Date?)]) -> Int { CloudCover.best(bought, now: now)?.homes ?? 0 }

check(homes([]) == 0, "nothing bought, nothing covered")
check(homes([("com.kay2ventures.FrameUploader.pro", nil), ("com.kay2ventures.FrameUploader.location1", nil)]) == 0, "Pro and locations aren't a plan")
check(homes([(five, now + 100 * day)]) == 5, "a plan covers its homes")
check(homes([(five, now + 300 * day), (twenty, now + day)]) == 20, "the biggest plan counts")
check(homes([(five, now + 300 * day), (twenty, now - 30 * day)]) == 5, "but not once it has ended")
check(homes([(five, now - 13 * day)]) == 5, "a late renewal doesn't stop anything")
check(homes([(five, now - 15 * day)]) == 0, "two weeks late does")
check(homes([(five, nil)]) == 0, "a plan without an end date isn't believed")
check(CloudCover(homes: 10, until: now).homes(at: now + 20 * day) == 0, "a saved plan runs out by itself")

exit(failures == 0 ? 0 : 1)
