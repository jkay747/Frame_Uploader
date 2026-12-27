import SwiftUI

/// Setting up the morning screen: when it shows, which calendars and Kay2-dos are on it, and which frames.
struct MorningScreenView: View {
    var onDone: () -> Void

    @EnvironmentObject private var scheduler: RefreshScheduler
    @EnvironmentObject private var tvStore: TVStore
    @ObservedObject private var morning = MorningScreen.shared
    @ObservedObject private var calendars = CalendarAccess.shared
    @ObservedObject private var kay2do = Kay2DoAccount.shared
    @ObservedObject private var displays = DisplayStore.shared
    @ObservedObject private var guest = GuestMode.shared
    @AppStorage(Premium.guestModeKey, store: .standard) private var unlocked = false

    @State private var preview: CGImage?
    @State private var email = ""
    @State private var pasted = ""
    @State private var emailSent = false
    @State private var isShowing = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Morning Calendar & Kay2-dos").font(.title2.bold())
                Text("PLUS")
                    .font(.caption2.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.tint.opacity(0.2), in: Capsule())
                Spacer()
                Button("Done", action: onDone).keyboardShortcut(.defaultAction)
            }
            .padding()
            Divider()
            if unlocked {
                form
            } else {
                locked
            }
        }
        .frame(width: 640, height: 700)
        // Redraws the preview shortly after the last change.
        .task(id: PreviewKey(settings: morning.settings, state: calendars.state, accounts: calendars.accounts, kay2do: kay2do.email, unlocked: unlocked)) {
            guard unlocked else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            let agenda = await morning.agenda()
            guard !Task.isCancelled else { return }
            preview = agenda.flatMap { MorningCardRenderer.render($0, style: morning.style, size: CGSize(width: 1200, height: 675)) }
        }
        .onDisappear {
            // Changes go to the frames now instead of at the next minute.
            Task { await scheduler.checkMorningScreen() }
        }
    }

    private struct PreviewKey: Equatable {
        var settings: MorningSettings
        var state: CalendarAccess.State
        var accounts: [CalendarAccess.Account]
        var kay2do: String?
        var unlocked: Bool
    }

    private var form: some View {
        Form {
            whenSection
            calendarSection
            kay2doSection
            framesSection
            previewSection
        }
        .formStyle(.grouped)
    }

    // MARK: When

    private var whenSection: some View {
        Section {
            Toggle("Show the morning screen", isOn: $morning.settings.enabled)
            if morning.settings.enabled {
                DatePicker("From", selection: time(\.startMinute), displayedComponents: .hourAndMinute)
                DatePicker("Until", selection: time(\.endMinute), displayedComponents: .hourAndMinute)
                if morning.settings.endMinute <= morning.settings.startMinute {
                    Text("It ends before it starts, so it stays up until midnight.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                LabeledContent("Days") {
                    HStack(spacing: 4) {
                        ForEach(DaySchedule.orderedDays, id: \.self) { day in
                            Toggle(DaySchedule.shortDayName(day), isOn: Binding(
                                get: { morning.settings.days.contains(day) },
                                set: { on in
                                    if on { morning.settings.days.insert(day) } else { morning.settings.days.remove(day) }
                                }
                            ))
                            .toggleStyle(.button)
                            .controlSize(.small)
                        }
                    }
                }
                HStack {
                    Button("Show It Again Today") {
                        isShowing = true
                        Task {
                            morning.forgetDismissals()
                            await scheduler.checkMorningScreen()
                            isShowing = false
                        }
                    }
                    .disabled(isShowing || morning.settings.activeWindow(at: Date()) == nil || guest.mode != .home)
                    .help("Puts it back up if someone put it away on the TV")
                    if isShowing { ProgressView().controlSize(.small) }
                }
                if guest.mode != .home {
                    Text("\(guest.mode.title) mode is on, so the morning screen stays off until you switch back to Home.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        } footer: {
            Text("Your pictures come back when the time is up. Picking another picture on the TV puts the morning screen away until tomorrow, and it waits while someone is watching TV. It never shows in Guest or Party mode. This Mac needs to be awake with PixtureFrame running.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func time(_ key: WritableKeyPath<MorningSettings, Int>) -> Binding<Date> {
        Binding(
            get: {
                let minute = morning.settings[keyPath: key]
                return Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                morning.settings[keyPath: key] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }
        )
    }

    // MARK: Calendars

    private var calendarSection: some View {
        Section {
            Toggle("Show the day's calendar", isOn: $morning.settings.showCalendar)
            if morning.settings.showCalendar {
                switch calendars.state {
                case .notAsked:
                    Button("Connect My Calendars…") { Task { await calendars.requestAccess() } }
                case .denied:
                    Text("PixtureFrame isn't allowed to read your calendars. Turn on full access for it in System Settings › Privacy & Security › Calendars.")
                        .foregroundStyle(.orange)
                    Button("Open System Settings") { CalendarAccess.openPrivacySettings() }
                case .allowed:
                    ForEach(calendars.accounts) { account in
                        accountRows(account)
                    }
                    if calendars.accounts.isEmpty {
                        Text("No calendars on this Mac yet. Add an account below.").foregroundStyle(.secondary)
                    }
                    Toggle("Show where events are", isOn: $morning.settings.showLocations)
                }
                Button("Add a Google, Outlook or iCloud Account…") { CalendarAccess.openInternetAccounts() }
            }
        } header: {
            Text("Calendar")
        } footer: {
            Text("Calendars come from this Mac. Add an account in System Settings › Internet Accounts (choose Microsoft Exchange for Outlook) and turn on Calendars for it, and it appears here. PixtureFrame only reads events, and they go straight from this Mac to your frames.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func accountRows(_ account: CalendarAccess.Account) -> some View {
        HStack(spacing: 6) {
            Text(account.title).font(.callout.weight(.medium))
            if let kind = account.kind { Text(kind).font(.caption).foregroundStyle(.secondary) }
        }
        ForEach(account.calendars) { calendar in
            Toggle(isOn: Binding(
                get: { morning.settings.calendarIDs?.contains(calendar.id) ?? true },
                set: { on in setCalendar(calendar.id, on) }
            )) {
                HStack(spacing: 6) {
                    Circle().fill(Self.color(calendar.color)).frame(width: 10, height: 10)
                    Text(calendar.title)
                }
            }
            .toggleStyle(.checkbox)
        }
    }

    private func setCalendar(_ id: String, _ on: Bool) {
        // The first change turns "all of them" into a list, so a calendar added later isn't shown unasked.
        var chosen = morning.settings.calendarIDs ?? Set(calendars.accounts.flatMap { $0.calendars.map(\.id) })
        if on { chosen.insert(id) } else { chosen.remove(id) }
        morning.settings.calendarIDs = chosen
    }

    private static func color(_ rgb: UInt32) -> Color {
        Color(.sRGB, red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }

    // MARK: Kay2-Do

    private var kay2doSection: some View {
        Section {
            Toggle("Show my Kay2-dos", isOn: $morning.settings.showTasks)
            if morning.settings.showTasks {
                if let signedIn = kay2do.email {
                    HStack {
                        Label(signedIn, systemImage: "person.crop.circle.badge.checkmark")
                        Spacer()
                        Button("Sign Out") { kay2do.signOut() }
                    }
                    Picker("Which ones", selection: $morning.settings.taskScope) {
                        ForEach(MorningTaskScope.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Only mine", isOn: $morning.settings.onlyMyTasks)
                        .help("Tasks assigned to you or shared with you, and ones you added that nobody is assigned to")
                } else {
                    signIn
                }
                if let problem = kay2do.problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
        } header: {
            Text("Kay2-dos")
        }
    }

    @ViewBuilder
    private var signIn: some View {
        TextField("Kay2-Do email", text: $email, prompt: Text("you@example.com"))
        if emailSent {
            Text("Paste the 6-digit code from the email. If it only has a sign-in link, don't click the link: right-click it, choose Copy Link, and paste that here.")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextField("Code or link", text: $pasted)
            HStack {
                Button("Sign In") {
                    Task {
                        await kay2do.signIn(email: address, pasted: pasted)
                        if kay2do.isSignedIn {
                            pasted = ""
                            emailSent = false
                        }
                    }
                }
                .disabled(pasted.isEmpty || kay2do.isBusy)
                Button("Send Another Email") { sendEmail() }.disabled(kay2do.isBusy)
            }
        } else {
            Button("Email Me a Sign-In Code") { sendEmail() }
                .disabled(!address.contains("@") || kay2do.isBusy)
        }
    }

    private var address: String { email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    private func sendEmail() {
        Task { if await kay2do.sendCode(to: address) { emailSent = true } }
    }

    // MARK: Frames

    private var framesSection: some View {
        Section {
            ForEach(tvStore.tvs) { tv in
                Toggle(isOn: Binding(
                    get: { morning.isChosen(tv) },
                    set: { on in
                        var chosen = morning.settings.tvIDs ?? Set(tvStore.tvs.map(\.id))
                        if on { chosen.insert(tv.id) } else { chosen.remove(tv.id) }
                        morning.settings.tvIDs = chosen
                    }
                )) {
                    frameLabel(tv.name, place: tvStore.locations.count > 1 ? tvStore.location(tv.locationID)?.name : nil, status: morning.status[tv.id])
                }
                .toggleStyle(.checkbox)
            }
            ForEach(displays.displays.filter(MorningScreen.supports)) { display in
                Toggle(isOn: Binding(
                    get: { morning.settings.displayIDs.contains(display.id) },
                    set: { on in
                        if on { morning.settings.displayIDs.insert(display.id) } else { morning.settings.displayIDs.remove(display.id) }
                    }
                )) {
                    frameLabel(display.name, place: nil, status: morning.status[display.id])
                }
                .toggleStyle(.checkbox)
            }
            Picker("Look", selection: $morning.settings.style) {
                ForEach(HostCardStyle.allCases) { Text($0.title).tag($0.rawValue) }
            }
        } header: {
            Text("Frames")
        } footer: {
            if displays.displays.contains(where: { $0.kind == .fraimic }) {
                Text("A Fraimic only changes while it's awake, so a sleeping one gets the morning screen late, and keeps showing it until it next wakes. It always uses the light look.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func frameLabel(_ name: String, place: String?, status: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(place.map { "\(name) (\($0))" } ?? name)
            if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
        }
    }

    // MARK: Preview

    private var previewSection: some View {
        Section("Today's screen") {
            if let preview {
                Image(decorative: preview, scale: 2)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Text("Connect your calendars or sign in to Kay2-Do to see it here.").foregroundStyle(.secondary)
            }
            if let problem = morning.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    // MARK: Not bought yet

    private var locked: some View {
        VStack(spacing: 14) {
            Image(systemName: "calendar").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("Wake up to your day on the wall").font(.title3.bold())
            Text("Each morning your frames show the day's events from your Google, Outlook and iCloud calendars, and your Kay2-dos if you like. Then your pictures come back.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 460)
            Text("This will be part of PixtureFrame Plus. Purchasing isn't built yet.")
                .font(.callout)
            Button("Unlock Plus for Testing") { unlocked = true }
                .buttonStyle(.borderedProminent)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
