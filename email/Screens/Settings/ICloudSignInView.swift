import SwiftUI

/// Settings → Add account → iCloud (and "Sign in to iCloud again"). Apple has no sign-in page for other
/// mail apps, so iCloud Mail takes the address and an app-specific password, which the backend checks
/// with iCloud and keeps encrypted (SPEC A2). Never stored on the phone.
// TODO(spec): no mockup for this page; built from Settings' own parts (SettingsGroup rows, notes, PrimaryButton).
struct ICloudSignInView: View {
    /// The address to sign in again with; nil when adding an account.
    let email: String?

    @Environment(MailStore.self) private var store
    @Environment(UndoCenter.self) private var toasts
    @Environment(Router.self) private var router
    @Environment(\.openURL) private var openURL

    @State private var address = ""
    @State private var password = ""
    @State private var isConnecting = false
    @FocusState private var focus: Field?

    private enum Field { case address, password }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.section) {
                ScreenHeader(title: email == nil ? "Add iCloud" : "Sign in to iCloud")

                SettingsGroup(label: "Your iCloud Mail") {
                    field(.address)
                    field(.password)
                }
                note("Use an app-specific password, not your Apple Account password. It goes to your Paper Mail server once and is kept encrypted there.")

                SettingsGroup(label: "Get an app-specific password") {
                    SettingsRow(title: "Open Apple Account", subtitle: "account.apple.com", showsChevron: false) {
                        if let url = URL(string: "https://account.apple.com/account/manage/section/security") {
                            openURL(url)
                        }
                    } leading: {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: DS.Icon.button, weight: .semibold))
                            .foregroundStyle(DS.Color.link)
                            .frame(width: DS.Size.avatarSettings, height: DS.Size.avatarSettings)
                    }
                }
                note("Sign in, open Sign-In and Security, then App-Specific Passwords. Make one called “Paper Mail” and paste it above. You can revoke it there anytime.")

                PrimaryButton(title: isConnecting ? "Connecting…" : "Connect iCloud", isEnabled: canConnect) {
                    Task { await connect() }
                }
            }
            .padding(.horizontal, DS.Space.screenH)
            .padding(.top, DS.Space.topInset)
            .padding(.bottom, DS.Space.s32)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(DS.Color.bg)
        .onAppear {
            address = email ?? address
            focus = email == nil ? .address : .password
        }
    }

    private var canConnect: Bool {
        !isConnecting && address.contains("@") && !password.trimmingCharacters(in: .whitespaces).isEmpty
    }

    @ViewBuilder
    private func field(_ which: Field) -> some View {
        Group {
            switch which {
            case .address:
                TextField("name@icloud.com", text: $address)
                    .keyboardType(.emailAddress)
                    .textContentType(.username)
                    .submitLabel(.next)
                    .onSubmit { focus = .password }
                    .accessibilityLabel("iCloud email address")
                    .disabled(email != nil)
            case .password:
                SecureField("xxxx-xxxx-xxxx-xxxx", text: $password)
                    .submitLabel(.go)
                    .onSubmit { if canConnect { Task { await connect() } } }
                    .accessibilityLabel("App-specific password")
            }
        }
        .textStyle(.bodyStrong)
        .foregroundStyle(which == .address && email != nil ? DS.Color.muted : DS.Color.ink)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .focused($focus, equals: which)
        // The whole row is the field, so a tap anywhere on it starts typing.
        .frame(maxWidth: .infinity, minHeight: DS.Size.settingsRow, alignment: .leading)
        .padding(.horizontal, DS.Space.s12)
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .textStyle(.caption)
            .foregroundStyle(DS.Color.muted)
            .padding(.horizontal, DS.Space.s16)
            // A note belongs to the block above it.
            .padding(.top, DS.Space.rowGap - DS.Space.section)
    }

    private func connect() async {
        guard let sync = store.sync else {
            toasts.show("Preview data · nothing to connect")
            return
        }
        focus = nil
        isConnecting = true
        defer { isConnecting = false }
        let result = await sync.connectICloud(
            email: address.trimmingCharacters(in: .whitespaces).lowercased(),
            password: password.trimmingCharacters(in: .whitespaces)
        )
        switch result {
        case .connected:
            password = ""
            toasts.signalSuccess()
            toasts.show("iCloud connected")
            // Back to where adding started (Settings), or to the account page after signing in again.
            if let start = router.path.firstIndex(of: .addAccount) {
                router.path.removeSubrange(start...)
            } else {
                router.path.removeLast()
            }
        case .cancelled:
            break
        case let .failed(message):
            toasts.showError(message)
            focus = .password
        }
    }
}
