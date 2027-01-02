# Shipping PixtureFrame to testers with TestFlight

The project is already set up for an App Store Connect upload:

| Setting | Value |
|---|---|
| Bundle ID | `com.kay2ventures.FrameUploader` |
| Team | Jason Kay (`Z23YAGB3MU`), automatic signing |
| Version / build | 1.0 (8) |
| Minimum macOS | 14.0 |
| Entitlements | `Config/PixtureFrame.entitlements`: App Sandbox, outgoing and incoming network (TV + SSDP discovery), Photos library, user-selected files (read-only) |
| Hardened Runtime | On |
| Encryption | `ITSAppUsesNonExemptEncryption = NO` (only standard HTTPS/TLS), so no export compliance question on each build |
| Category | Photography |

To sign with the Morgan Rose, LLC team instead, pick it under Signing & Capabilities. The bundle ID can stay the same.

## 1. Check the sandboxed build on your Mac (5 min)

The app now runs in the App Sandbox, so it keeps its settings in a new place. Your own copy will start fresh once: you'll re-add your TV and accept the prompt on the TV again.

1. Open `PixtureFrame.xcodeproj` and press ⌘R.
2. Check the three things the sandbox affects: **find the TV** (discovery), **pick an Apple Photos album**, and **Add a folder** of photos. Then upload one photo.
3. If any of these fails, tell Claude what you saw before going on.

## 2. Create the app record in App Store Connect

1. Go to [App Store Connect › Apps](https://appstoreconnect.apple.com/apps), click **+ › New App**.
2. Platform **macOS**, Name **PixtureFrame** (must be unique on the store; add a word if it's taken), Primary language English (U.S.), Bundle ID **com.kay2ventures.FrameUploader**, SKU anything (e.g. `frameuploader`), Full Access.
   - If the bundle ID isn't in the list, register it at [Certificates, IDs & Profiles › Identifiers](https://developer.apple.com/account/resources/identifiers/list) (App ID, explicit, same ID), then come back.

## 3. Archive and upload

1. In Xcode, set the run destination to **My Mac (Any Mac)**.
2. **Product › Archive**. When the Organizer opens, select the archive and click **Distribute App**.
3. Choose **TestFlight & App Store** (or **App Store Connect › Upload**), keep the defaults (automatic signing), and click **Upload**.
4. The build shows up under the app's **TestFlight** tab after 10 to 30 minutes of processing. Apple emails you when it's ready.

For every later upload, raise the build number first (target › General › Build). Do it for both targets, PixtureFrame and PixtureFrameiOS, so they stay the same.

### Or let GitHub do it

**Actions › Upload to App Store Connect › Run workflow** archives and uploads the Mac app and the iPhone and iPad app, with the build number in the Xcode project. It only runs when someone starts it. Set it up once:

1. In App Store Connect, open the app and add the **iOS** platform (next to **macOS App** in the sidebar), if it isn't there.
2. In [Users and Access › Integrations](https://appstoreconnect.apple.com/access/integrations/api), make a team API key with the **Admin** role, which signing in the cloud needs. The `.p8` file can only be downloaded once.
3. In this repository's **Settings › Secrets and variables › Actions**, add `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_KEY_P8` (the whole text of the file).

## 4. Add the tester

**External testing (anyone with an Apple Account):**

1. TestFlight tab › **Test Information** (left side): fill in Beta App Description, Feedback Email, and contact info. "Sign-in required" is No. In the review notes, mention that the app needs a Samsung Frame TV on the local network, so the reviewer may only be able to check that it launches.
2. **External Testing › +** to create a group (e.g. "Friends"), add the build, and add tester **jason@jasonrubin.com**.
3. Submit for **Beta App Review**. The first build usually clears within a day; later builds with the same version often go straight through.

**Internal testing (skips review):** if jason@jasonrubin.com is added as a user on your team in [Users and Access](https://appstoreconnect.apple.com/access/users) (any role, e.g. Developer), you can put it in an internal group instead and it's available as soon as the build finishes processing.

## 5. What the tester does

1. Install **TestFlight** from the Mac App Store (needs macOS 14 or later).
2. Open the invitation email from Apple, click **View in TestFlight**, then **Install**.
3. On first use the app asks for Local Network and Photos access. Both are needed.
