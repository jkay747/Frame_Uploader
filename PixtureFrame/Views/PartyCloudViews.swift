import SwiftUI

/// Signing in to a PixtureFrame account with a code sent by email.
struct CloudSignInView: View {
    var emailLabel = String(localized: "Party Host's Email")
    @ObservedObject private var cloud = PartyCloud.shared
    @State private var email = ""
    @State private var code = ""
    @State private var codeSent = false

    var body: some View {
        if let signedIn = cloud.email {
            HStack {
                Label(signedIn, systemImage: "person.crop.circle.badge.checkmark")
                Spacer()
                Button("Sign Out") { cloud.signOut() }
            }
        } else {
            TextField(emailLabel, text: $email, prompt: Text("you@example.com"))
            if codeSent {
                Text("Type the 6-digit code from the email here. Don't tap the link in the email, especially on your phone: it can't sign in this Mac, and it uses up the code.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                TextField("Code from the email", text: $code)
                HStack {
                    Button("Sign In") { Task { await cloud.verify(email: email.trimmingCharacters(in: .whitespaces), code: code.trimmingCharacters(in: .whitespaces)) } }
                        .disabled(code.count < 6 || cloud.isBusy)
                    Button("Send a New Code") { Task { await cloud.sendCode(to: email) } }
                        .disabled(cloud.isBusy)
                }
            } else {
                Button("Email Me a Sign-In Code") {
                    Task {
                        await cloud.sendCode(to: email.trimmingCharacters(in: .whitespaces))
                        codeSent = cloud.problem == nil
                    }
                }
                .disabled(!email.contains("@") || cloud.isBusy)
            }
        }
    }
}

/// The cloud party controls in the Party set-up.
struct PartyCloudSection: View {
    @ObservedObject private var cloud = PartyCloud.shared
    @ObservedObject private var hosted: LocationParty
    @ObservedObject private var uploads: PartyUploads
    // So the button follows a plan being bought.
    @ObservedObject private var store = ProStore.shared
    @ObservedObject private var purchases = AccountPurchases.shared
    @State private var message = ""
    @State private var emailResult: String?
    @State private var choosingHowToLeave = false

    init(place: LocationGuests) {
        hosted = place.cloud
        uploads = place.uploads
    }

    var body: some View {
        Section("Start a Pixture Party") {
            if !PartyCloudConfig.isConfigured {
                Text("The PixtureFrame party service isn't connected in this build yet.")
                    .foregroundStyle(.secondary)
            } else {
                CloudSignInView()
                if cloud.isSignedIn {
                    if let party = hosted.party {
                        LabeledContent("Party", value: String(localized: "\(party.name) (code \(party.code))"))
                        LabeledContent("Guests signed up", value: "\(hosted.guests.count)")
                        LabeledContent("Photos in the party", value: "\(hosted.photoCount)")
                        Toggle("Guests can still add photos", isOn: Binding(
                            get: { party.uploadsOpen },
                            set: { open in Task { await hosted.setUploadsOpen(open) } }
                        ))
                        TextField("A note for the email (optional)", text: $message, axis: .vertical)
                        HStack {
                            Button("Email Guests Their Links") {
                                Task { emailResult = await hosted.emailGuests(message: message) }
                            }
                            .disabled(cloud.isBusy || hosted.guests.filter(\.wantsLink).isEmpty)
                            Spacer()
                            Button("Leave This Party…") { choosingHowToLeave = true }
                                .disabled(cloud.isBusy)
                                .confirmationDialog("Delete the party, or leave it online?", isPresented: $choosingHowToLeave) {
                                    Button("Delete the Party and Its Photos", role: .destructive) {
                                        Task {
                                            _ = await hosted.deleteParty()
                                            await uploads.syncWithMode()
                                        }
                                    }
                                    Button("Leave It Online") {
                                        hosted.leaveParty()
                                        Task { await uploads.syncWithMode() }
                                    }
                                } message: {
                                    Text("Deleting takes the party, its guest list and everyone's photos offline right away, and can't be undone. If you leave it online, guests can use their link until 12 months after the last photo was added. Photos already on your TVs stay there either way.")
                                }
                        }
                        if let emailResult {
                            Text(emailResult).font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        CloudPlanNotice()
                        Button("Start the Party") {
                            Task {
                                await hosted.startParty(named: uploads.partyName)
                                if !uploads.enabled { await uploads.setEnabled(true) } else { await uploads.syncWithMode() }
                            }
                        }
                        .disabled(cloud.isBusy || !CloudAccess.isActive)
                    }
                }
                if let problem = cloud.problem ?? hosted.problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                Text("Guests scan the QR code, sign up with their email and add photos from anywhere, even on mobile data. After the party, each guest who asked gets an email with a link to everyone's photos, and a link that opens the party in PixtureFrame on a Mac with the photos already in the list.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Opening a party link (pixtureframe://party/<code>): the party's photos go into the main list.
struct OpenPartyView: View {
    let code: String
    var onDone: () -> Void

    @EnvironmentObject private var coordinator: UploadCoordinator
    @ObservedObject private var cloud = PartyCloud.shared
    @State private var result: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Open Party Photos", systemImage: "party.popper").font(.title2.bold())
            Text("Sign in with the email you used at the party to get everyone's photos into the list, ready to send to your frames.")
                .foregroundStyle(.secondary)
            Form { CloudSignInView() }
                .formStyle(.grouped)
                .frame(height: 150)
            if let problem = cloud.problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if let result {
                Text(result)
            }
            HStack {
                Spacer()
                Button("Cancel", action: onDone)
                Button(cloud.isBusy ? "Getting Photos…" : "Get the Photos") {
                    Task {
                        guard let opened = await cloud.openParty(code: code) else { return }
                        coordinator.add(urls: opened.urls)
                        result = String(localized: "Added \(opened.urls.count) photos from \(opened.name).")
                        onDone()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!cloud.isSignedIn || cloud.isBusy)
            }
        }
        .padding(24)
        .frame(width: 480)
    }
}
