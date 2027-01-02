# PixtureFrame

A Mac app that sends folders of photos, or Apple Photos albums, to a Samsung Frame TV (2022 or newer). Every photo is reshaped to the TV's 16:9 screen (3840×2160) before it's uploaded:

- **Landscape photos** are cropped to fill the screen. The crop centers on faces when there are any, otherwise on the main subject (found with Apple's Vision framework).
- **Portrait and square photos** are shown whole on a soft, blurred copy of themselves, so nothing gets cut off.

The window shows a preview of exactly what the TV will display before you upload. You can change any photo:

- **Fit pull-down:** the menu under each photo switches it between **Automatic**, **Smart crop** and **Blurred fill**. Smart crop works on portrait photos too.
- **Adjust Crop…:** opens an editor with a TV-shaped frame over the photo. Drag the photo to choose what's in frame, and zoom with the slider, the − / + buttons, or a trackpad pinch. **Reset to Automatic** goes back to the app's own choice. The editor is also in the photo's right-click menu.

If you change a photo that's already on the TV, the next upload sends the new version and removes the old one.

Fit and crop choices are remembered between sessions: add the same photo again and it comes back the way you left it. Finder photos are matched by file location, so a moved or renamed file starts fresh. Photos from the Photos app are matched by their library entry. **Settings › Uploads › Forget Crop Choices** clears them all.

## Features

- Drag folders, or individual photos, onto the window. Subfolders are included.
- Add albums straight from Apple Photos, including Favorites and shared albums.
- **Connected albums:** connect iCloud shared albums from Apple Photos, or Google Photos albums by their share link, and refresh them on the TV whenever you like or on a schedule. A refresh sends new photos and removes ones that left the album.
- **Albums by day:** in Connected Albums, turn on **Show different albums on different days**, then **Choose Days…** to tick the weekdays each album is on the TV. At the change time each day (5:00 AM unless you pick another), that day's albums go up, the other connected albums come off, and the Art Mode slideshow plays the day's photos. Tick **Shuffle** for a day to mix the photos from all of its albums together. Your own uploads and albums with Auto refresh turned off are left alone.
- Reads JPEG, PNG, HEIC (iPhone), TIFF, RAW and other formats macOS understands. Everything is converted to JPEG for the TV.
- **Skip duplicates:** photos already on the TV are recognized by their content, even if renamed or moved, and aren't uploaded again.
- **Replace previous upload:** after uploading, removes photos you uploaded earlier with this app that aren't in the new batch. Photos from connected albums, and photos you added to the TV any other way, are never touched.
- **Mats:** pick any of the TV's mat styles and colors, or none for edge-to-edge.
- **Sized for 4K:** each photo is decoded only at the resolution the 3840×2160 output needs and saved as an sRGB JPEG, usually 1–3 MB. The next photo is prepared while the current one uploads.
- **Slideshow:** optionally starts the Art Mode slideshow (shuffled or in order) when the upload finishes.
- **Public domain art:** the toolbar's **Public Domain Art** button searches copyright-free collections through their official open-access APIs: the Art Institute of Chicago, The Met (for example Hokusai's woodblock prints), the Cleveland Museum of Art, the Library of Congress, NASA's Image Library and Flickr Commons (which includes the Library of Congress and NASA on the Commons). Only works the source itself marks as public domain, CC0 or "no known restrictions" are shown. Narrow the results by **Type**, **Category**, **Subject** and **Artist**, click works to select them, then **Add to Upload List**, or **Save to Album** to keep them as a local album that shows in Connected Albums (refresh it, preview it, or give it days of the week). Each work keeps its title, artist, date, credit line, rights statement and a link to its page; right-click it in the list and choose **About This Artwork…**. **Ideas** has ready-made searches. Flickr Commons needs a free Flickr API key in **Settings › Art**. pdimagearchive.org isn't included because it has no public API or reuse terms to rely on.
- **Mix in public domain art:** tick the checkbox under the photos to drop a few artworks, picked at random, in among your own photos. **Choose…** sets how many and where they come from (an idea or one of your art albums), and **Mix Again** picks a fresh set. They appear in the list like any other photo, so you can preview, re-crop or skip them before uploading. Untick it to take them back out.
- **What was last on each TV and frame:** while the photo list is empty, the main window shows the last known pictures of every TV and frame, with the date, as soon as the app opens. It works from copies on this Mac, so nothing has to answer. Frames other than TVs show what PixtureFrame sent them; pictures sent before this was added show only a placeholder on Google Photos, email and folder frames.
- **Photos on TV:** the toolbar's **Photos on TV** button shows everything in My Photos on the TV, with previews and where each photo came from, next to a **To Upload** list of photos that haven't gone to the TV yet. Click photos to select them (or **Select All**), then **Delete…** to remove them from the TV after a confirmation. A photo that's still in a connected album comes back at the album's next refresh.
- **Several TVs and locations:** the TV menu at the left of the toolbar switches between your Frame TVs, grouped by location (for example **Home** with Living Room and Bedroom, and **Beach House** with its own). Each TV has its own connected albums, refresh schedule, albums by day, mat and slideshow settings, pairing and upload history. **Manage TVs & Locations…** (also a tab in Settings) adds, renames, moves and removes TVs and locations. The app works out where the Mac is by asking each saved TV at its last address; TVs that answer put you at their location, which happens at launch, when the Mac changes networks and when it wakes. Scheduled refreshes only run for TVs at that location. You can also pick **This Mac is at** by hand. Settings that belong to you rather than a TV (similar photos, art mix-in, the Flickr key, the automatic refresh switch) are shared by all TVs. The first location is free; each extra one is a one-time purchase. A locked location can be set up, but its TVs get no photos until it's unlocked. A yearly plan also unlocks as many as it has homes, while it's active.
- **Pro tab:** the window has two tabs, **Photos** and **Pro**. The Pro tab holds the paid features: **Home, Guest & Party** (with Host cards), **Smart Folders**, **Morning Calendar & Kay2-dos**, **AI Agent** and **Omnipotent Mode**. They're locked until Pro is unlocked, which opens all of them at once. Pro is an App Store purchase, and **Restore Purchases** brings it to another Mac. Builds from Xcode and TestFlight also have **Unlock for Testing** (and **Lock Pro Again**); App Store copies don't. Running from Xcode uses the pretend store in `Config/PixtureFrame.storekit`, so buying there costs nothing. For the real store, App Store Connect needs an in-app purchase with the ID `com.kay2ventures.FrameUploader.pro`. Extra locations need five more, `com.kay2ventures.FrameUploader.location1` to `location5`, all alike: a purchase that restores can be bought only once, so the app offers the next one that isn't owned. When you're signed in to a PixtureFrame account, purchases are also recorded there by the `record-purchase` function (`supabase/functions/record-purchase`), after it checks Apple's signature. That needs the `20261229000000_purchases.sql` migration and the function deployed; without them the app carries on as usual.
- **PixtureFrame Cloud (yearly):** web feeds, hubs with remote frames, and Pixture Parties (guests adding photos from anywhere) need a yearly plan for up to 5, 10 or 20 homes: `com.kay2ventures.FrameUploader.cloud5`, `cloud10` and `cloud20`, one subscription group with 20 homes as the highest level. Party mode with photos picked on the Mac, or added by guests on the same Wi-Fi, is part of Pro and needs no plan. A plan counts on a Mac whose Apple Account bought it, or that's signed in to the PixtureFrame account it's recorded on, so a house's hub can use another Apple Account (see `CloudAccess`). It carries on for 14 days past its date in case a renewal is late. Without a plan, hubs stop, web feeds get no new pictures, and no new party can be started; what's online stays until it's removed, and a party under way carries on. The app decides this, not the cloud, and the Raspberry Pi hub doesn't check it yet. Recording needs the `20270102010000_purchases_expire.sql` migration and `record-purchase` deployed again, in that order.
- **Guests per location:** the Home, Guest or Party mode, the party and the Host messages belong to a location, picked at the top of **Home, Guest & Party**. **Allow multiple messages at this location** lets each TV show its own, for example one per suite. **Omnipotent Mode** shows what each location's hub reports now, and falls back to what the Mac last saved when there's no hub or it's offline.
- **E Ink preview:** with a Fraimic chosen in the TV menu, the photo list shows its six ink colors, and **Preview on E Ink…** shows each photo exactly as it's sent.
- **Morning calendar and Kay2-dos (Pro):** **Morning Calendar & Kay2-dos** on the Pro tab puts the day's events, your open Kay2-dos, or both on your frames between two times each morning (6:00 to 9:00 unless you change it), then your pictures return. Calendars come from the Mac's own Calendar, so Google, Outlook (Microsoft 365, Exchange, Outlook.com) and iCloud all work: add the account in **System Settings › Internet Accounts** with **Calendars** turned on, allow PixtureFrame to read your calendars, and tick the ones to show. Kay2-dos need you to sign in with your Kay2-Do email. Choose which TVs show it, and any Fraimic or Meural. Picking another picture on the TV puts it away until tomorrow, it waits while someone is watching TV, and it never shows in Guest or Party mode. The Mac has to be awake with PixtureFrame running.
- **Hub mode and remote frames:** leave a Mac running at a house and change its frames from another Mac, wherever you are. On the Mac that stays there, open **Frame Setup › Remote Frames & Hub…**, sign in with your email and turn on **Use this Mac as a hub**. On your own Mac, open the same window with the same account: you can send ticked photos to a frame there, take them back, change its slideshow, refresh its albums, and switch the house between Home, Guest and Party. Changes go through your PixtureFrame account, so there's no port to open and no VPN. A TV that's asleep catches up when it answers. The hub stays awake while hub mode is on, and each TV has to be paired with it once (someone presses **Allow** on the TV).
- **Your PixtureFrame account:** hubs, web feed links and parties use an account you sign in to with your email. **Settings › Account** shows it, and **Delete Account…** there deletes it with everything stored with it: your email address, hubs and the photos sent to them, web feeds, parties you started (with their guests' photos), photos you added to other parties, and the record of your purchases. Photos already on your frames stay, and Pro and extra locations stay unlocked, because the App Store keeps those. Anything new that stores data for an account has to go with it: a table should reference `auth.users` with `on delete cascade`, and files need a line in `account_files` (see `supabase/migrations/20261230000000_delete_account.sql`).
- **What stays online, and for how long:** removing a web feed in **Other Frames** deletes its pictures from the cloud first; if that fails, the feed stays in the list so it can be tried again. **Leave This Party…** can delete an online party with everyone's photos. Otherwise the `expire-parties` function deletes it 12 months after its last photo (change `private.party_is_over` in `supabase/migrations`). Guests can delete their own photos on the party page, and get the email with the link only if they tick the box; every such email has a link that stops them. The web pages load nothing from other sites: supabase-js is in `site/vendor`.
- **Raspberry Pi hub (prototype):** a small Raspberry Pi can be a house's hub instead of a Mac. It appears in **Remote Frames & Hub** like any other hub, for sending pictures and changing the slideshow. Setup and limits are in [pi-hub/README.md](pi-hub/README.md).
- **AI agent with a wake phrase (Pro):** open **AI Agent** on the Pro tab, choose ChatGPT, Claude, Gemini or your own agent (anything with an OpenAI-style chat address, such as Ollama), add its API key, pick a TV or frame, and turn on **Listen for the wake phrase**. Then say “Hey Frame, what's the weather tomorrow?” near the Mac. The answer goes on the frame for a few minutes, then the picture that was there comes back. You can change the phrase. The Mac's microphone does the listening, so the app has to be running (its window can be closed) and the Mac within earshot. Speech is turned into words on the Mac and nothing is recorded; only the question goes to the agent. It never listens in Guest mode. A TV that isn't in Art Mode isn't interrupted: the answer waits in the AI Agent window. A sleeping Fraimic can't show answers.
- **Local index of each TV:** the app keeps what it knows about every TV on the Mac, in `~/Library/Application Support/FrameUploader/`: `tvs.json` (locations and TVs), each TV's settings, its connected albums (`sources.json`), its upload history (`uploads.json`), and under `TVs/<TV id>/` the list of photos in its My Photos with a preview of each. **Photos on TV** shows that saved list straight away and, when the TV can't be reached (it's in another house, or asleep off Wi-Fi), says when it was last read. The app reads each TV in the background when it opens and every few hours while it runs, if the TV answers, and keeps a small copy of every photo it sends, also to other frames (`Displays/<frame id>/saved/`).

## Requirements

- macOS 14 Sonoma or later
- Xcode 16 or later (free from the Mac App Store)
- A Samsung Frame TV from 2022 or later, on the same network as your Mac

## Build and run

1. Open `PixtureFrame.xcodeproj` in Xcode.
2. Choose **Product › Run** (⌘R).

No Apple developer account is needed. The app is signed to run on your own Mac. To keep a copy outside Xcode, choose **Product › Archive**, then **Distribute App › Copy App**, and drag `PixtureFrame.app` into Applications.

## iPhone and iPad app (test version)

`PixtureFrameiOS` is a second app in the same project, for iPhone and iPad on iOS or iPadOS 17 and later. It finds a Frame TV (or takes its IP address), pairs with it, and sends photos you pick, with Smart crop or Blurred fill and a mat. It has none of the Mac app's albums, schedules, Pro features or hub, and doesn't remember which photos it sent, so sending a photo again puts it on the TV twice.

To put it on an iPhone or iPad:

1. Connect it to the Mac with a cable, unlock it, and tap **Trust**.
2. On the iPhone or iPad, turn on **Settings › Privacy & Security › Developer Mode** (it restarts). The switch appears once it has been connected to Xcode.
3. In Xcode, choose the **PixtureFrameiOS** scheme and your iPhone or iPad at the top of the window, then **Product › Run** (⌘R).
4. Tap **Allow** when it asks about your local network, and choose **Allow** on the TV when it asks. The TV asks separately for each device.

On iOS and iPadOS 26 and later a send carries on when you switch to another app. Before that it pauses after about half a minute and carries on when you come back. This app doesn't use SSDP or Wake-on-LAN to find TVs, because both need an entitlement Apple hands out on request.

It uses the Mac app's own files for the TV, imaging and settings. To share another file with it, tick **PixtureFrameiOS** under **Target Membership** in Xcode's File inspector.

## First-time setup

1. Turn the TV on (Art Mode is fine) and launch the app. It searches your network for Frame TVs automatically. macOS will ask to let the app find devices on your local network; click **Allow**.
2. Choose your TV from the list. If none is found, the app shows how to look up the TV's IP address, and you can type it in:

   > Press the Home button on your Samsung remote.
   >
   > 1. Go to Settings.
   > 2. Select General (or Connection / System depending on your Tizen year).
   > 3. Choose Network or Device Name.

3. On your first upload, or when you click **Settings › TV › Connect & Pair**, the TV asks whether to allow "PixtureFrame". Choose **Allow** with the remote. The app remembers the pairing.

If the TV later gets a new IP address from your router, the app finds it again on its own and keeps the pairing and upload history.

## Using it

1. Drop folders onto the window, or click **Add Folder** / **Add Photos Album** in the toolbar.
2. A **Choose Photos** sheet shows every photo found, grouped by folder or album. Click photos to untick the ones you don't want (or use **Select All** / **Select None**, per folder too), and hover a photo to see it larger. Photos that look like another one start unticked, with a **Similar** tag. Only ticked photos join the list, and nothing is sent yet. The same sheet has the **Replace my previous upload** checkbox, so you can see which way the upload will go.
3. Check the previews. Click a photo to leave it out, use the pull-down under it to change how it fits, or right-click for more options.
4. Click **Upload**. Each photo shows a check mark when it's done. A summary appears at the end.

The mat style, mat color and slideshow options are under **Settings › Art Mode**. The upload history is under **Settings › Uploads**.

## Connected albums

Click **Connected Albums** in the toolbar.

- **Apple Photos:** click **Connect Apple Photos Album…**. Shared albums (yours, and ones people shared with you) are listed first. Any album works.
- **Google Photos:** in Google Photos, open the album, click **Share › Create link** (or **Copy link**), then click **Connect Google Photos Link…** and paste it. The link has to have link sharing turned on. No Google sign-in is needed.

When you connect an album, a **Choose Photos** sheet shows its photos first (similar ones start unticked). Click **Connect and Upload** to connect it and send the ticked photos. Unticked photos stay off the TV on every refresh, while photos added to the album later are sent as usual. To change your picks later, use **Choose Which Photos Go to the TV…** in the album's ••• menu. After that, a **refresh** makes the TV match the album: new photos are sent, photos taken out of the album are removed, and photos already there are left alone (and aren't downloaded again). Click the ↻ button on an album to refresh it now.

Each album keeps its own set of photos on the TV. A refresh only removes photos that came from that album, and a photo stays as long as any connected album, or one of your own uploads, still includes it. "Replace my previous upload" doesn't touch connected-album photos. When you disconnect an album, you choose whether to remove its photos from the TV or keep them as if you'd uploaded them yourself.

### Refreshing on a schedule

1. Turn on **Refresh connected albums automatically** at the bottom of the Connected Albums window.
2. Choose how often: every few minutes (1 to 120; pick a common interval from the **minutes** menu or type your own), every hour, every 6 hours, every day at a time, or every week on a day and time.
3. Tick **Auto refresh** next to each album that should follow the schedule. Albums without it only refresh when you click ↻.
4. Optionally turn on **Open PixtureFrame at login**.

Refreshes run while the app is running. With automatic refresh on, closing the window leaves the app in the menu bar (the picture-frame icon), with **Refresh Connected Albums Now**, the next refresh time, and **Quit**. If the Mac was asleep or the app was closed at refresh time, the refresh runs soon after. If the TV can't be reached, the app tries again every 30 minutes, up to three times. Each album shows when it was last refreshed and what changed.

Refreshes use the mat and slideshow settings under **Settings › Art Mode**. The TV only changes what it's showing when a refresh added or removed something.

### Limits

- **Google Photos** stopped letting apps read shared albums through its API in March 2025. PixtureFrame reads the album's public share page instead, the same page a browser shows. If Google changes that page, Google albums may stop refreshing until the app is updated; Apple Photos albums aren't affected. Very large Google albums may not list every photo. Videos in a Google album can show up as still frames.
- An album that comes back empty leaves the TV unchanged, in case the read went wrong. To clear an album's photos off the TV, disconnect it and choose **Remove Its Photos from the TV**.
- Connected albums and their settings are saved in `~/Library/Application Support/FrameUploader/sources.json`.

## Local network access

macOS 15 and later ask before an app may talk to devices on your home network. If PixtureFrame can't reach the TV, the app now says so. In Xcode's log it shows up as `Local network prohibited`, often next to a misleading "The Internet connection appears to be offline".

1. Open **System Settings › Privacy & Security › Local Network** and turn on **PixtureFrame**.
2. Quit and reopen the app.

If the switch is already on, or the app isn't listed, macOS may be confused by rebuilt copies of the app. By default the project is signed "to run locally", which gives every build a slightly different identity. Signing with your free Apple ID makes the identity stable:

1. In Xcode, select the **PixtureFrame** project, then the **PixtureFrame** target, then **Signing & Capabilities**.
2. Turn on **Automatically manage signing**, and choose your **Personal Team** (add your Apple ID under Xcode › Settings › Accounts if it isn't listed).
3. Build and run again. Allow the local network prompt when it appears.

As a last resort, turning the Local Network switch off and on, or restarting the Mac, clears a stuck permission.

## Troubleshooting

| Problem | Try this |
| --- | --- |
| Xcode's log is full of messages | Most are harmless macOS noise: `linkd.autoShortcut`, `Accessibility: Not vending elements`, `ViewBridge`, `CMPhotoDecompressionContainer`, `fopen failed`, `com.apple.accounts`, and `tcp_input … [R]`, which is the TV closing a finished transfer. Lines worth reporting mention `Local network prohibited` or come from `FrameUploader` itself. |
| "No TV answered" | Make sure the TV is on or in Art Mode (not fully off), and that the Mac is on the same Wi-Fi/network. Check the IP address. |
| The TV refused the connection | Click **Forget Pairing**, then **Connect & Pair**, and choose **Allow** on the TV. On the TV you can also check **Settings › All Settings › Connection › External Device Manager › Device Connection Manager › Device List** (on 2021 and older Frames: **Settings › General › External Device Manager**). |
| Upload fails with "Couldn't reach your Frame" or "waiting for you to allow PixtureFrame", though the TV is found | The TV holds the connection open without answering, then drops it after 30 seconds. On the TV, open **Settings › All Settings › Connection › External Device Manager › Device Connection Manager** and set **Access Notification** to **First Time Only** (when it's **Off**, the TV ignores new apps without asking). Then upload again and choose **Allow** on the TV. |
| The mat isn't accepted | Some mat/color combinations aren't available on every model. The app uploads without a mat and says so. |
| Some photos didn't upload | Each one is marked with an orange warning and the reason under its name, and the end-of-upload summary lists them. Click **Retry Failed** to send just those (earlier uploads are left alone). If the connection drops mid-batch, the app reconnects on its own, up to five times. |
| Uploads are slow | Open the **Console** app, search for `FrameUploader`, and upload a few photos. Each one logs how long preparing, the transfer, and the TV's own processing took. The summary at the end shows the average time per photo. |
| "macOS is blocking access to your local network" | See **Local network access** above. |
| Photos access was denied | **System Settings › Privacy & Security › Photos**, then turn on PixtureFrame. |

Because the app is signed locally, macOS may ask for Photos or local network permission again after you rebuild it in Xcode.

## Languages

The app is in English, French, Italian, German and Spanish, and follows the Mac's language. To use another one just for PixtureFrame, choose it in **System Settings › General › Language & Region › Applications**. The text it draws on the TV (host cards, the morning screen, the party QR card) and the party page guests open use the app's language.

- All the text is in `PixtureFrame/Localizable.xcstrings`, and macOS's permission prompts are in `PixtureFrame/InfoPlist.xcstrings`. Xcode opens both as tables.
- New text in SwiftUI views is picked up when you build. Anywhere else, write `String(localized: "…")`. Use whole sentences, and give anything with a count singular and plural forms in the catalog (English too), rather than adding an "s" in code.
- `deno test --allow-env --allow-read supabase/functions/record-purchase/` checks how purchase signatures are verified.
- `deno test supabase/functions/delete-account/` checks the order an account is deleted in.
- `swiftc Checks/Cloud/main.swift PixtureFrame/Store/CloudPlan.swift -o /tmp/cloud-checks && /tmp/cloud-checks` checks which yearly plan counts, and for how long.
- `swiftc Checks/Hub/main.swift PixtureFrame/Hub/VersionedLists.swift -o /tmp/hub-checks && /tmp/hub-checks` checks that a hub only reads a picture list when it changed. In `pi-hub`, `python3 -m unittest discover tests` does the same for the Raspberry Pi, among other things.
- `python3 Checks/Localization/check.py` lists text with no translation or with mismatched placeholders. Its first lines say how to check it against the code as well.
- The wake phrase starts as "Hey Frame", "Dis Cadre", "Ehi Cornice", "Hey Rahmen" or "Oye Marco". Speech is recognized in the Mac's language.
- A Smart Folder's theme words stay in English, because that's how Apple's Vision labels photos.
- The website's home page is written in `site/index.html` in English. `python3 Checks/Localization/site.py` builds the pages in `site/fr`, `it`, `de` and `es` from it and `Checks/Localization/site-text.json`, so don't edit those by hand. The party, sign-in and web feed pages follow the browser's language with `site/words.js`. Add `--check` to see if anything is missing or out of date.

## How it works

| Folder | What's there |
| --- | --- |
| `PixtureFrame/TV` | Art Mode protocol: a websocket to `wss://<tv>:8002/api/v2/channels/com.samsung.art-app` for commands, plus the TCP socket the TV opens for each image transfer. The rest of the app reaches a TV through `SamsungFrameTarget`, the Frame's `DisplayTarget`. |
| `PixtureFrame/Imaging` | Subject detection (Vision), crop geometry, blurred-fill rendering, JPEG encoding. |
| `PixtureFrame/Library` | Folder scanning and Apple Photos (PhotoKit) access. |
| `PixtureFrame/Sources` | Connected albums, reading Google Photos share links, and the refresh schedule. |
| `PixtureFrame/Morning` | The morning screen: calendars (EventKit), Kay2-Do sign-in and tasks, drawing the screen, and putting it up and taking it down. |
| `PixtureFrame/Upload` | Upload flow, duplicate/replace bookkeeping, preview generation. |
| `PixtureFrame/Views` | SwiftUI windows and settings. |
| `PixtureFrameiOS` | The iPhone and iPad app's own screens, photo list and sending. |

The upload history lives in `~/Library/Application Support/FrameUploader/uploads.json`, and crop choices in `adjustments.json` in the same folder.

The Art Mode protocol isn't documented by Samsung. This implementation follows the open-source [samsung-tv-ws-api](https://github.com/xchwarze/samsung-tv-ws-api) project.

## Names

The app, Xcode project, scheme and source folder are all **PixtureFrame**. A few internal names keep the old FrameUploader name on purpose, so existing installs carry over: the bundle ID `com.kay2ventures.FrameUploader` (tied to App Store Connect and TestFlight), the `~/Library/Application Support/FrameUploader/` data folder, the per-TV settings and Keychain keys, and the log subsystem.
