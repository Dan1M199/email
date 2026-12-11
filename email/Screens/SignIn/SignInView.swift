import AuthenticationServices
import SwiftUI

/// First launch: sign in to the backend. Sign in with Apple is the real path (SPEC A2); Debug builds also
/// offer the developer sign-in (backend APP_ENV=dev) and a server address for testing on a real iPhone.
/// TODO(spec): no mockup for this screen; built from DS components and HIG. Review with Dan.
struct SignInView: View {
    @Environment(AppSession.self) private var session
    @Environment(\.colorScheme) private var colorScheme

    @State private var error: String?
    @State private var isWorking = false
    @State private var server = ""
    @State private var code = ""
    @FocusState private var focused: Field?

    private enum Field { case server, code }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.stack) {
                VStack(alignment: .leading, spacing: DS.Space.tight) {
                    Text("Gmail, iCloud and Outlook in one place")
                        .textStyle(DS.TextStyle.label.weight(.semibold))
                        .foregroundStyle(DS.Color.muted)
                    Text("Paper Mail").textStyle(.displayXL)
                }
                .padding(.bottom, DS.Space.inner)

                SignInWithAppleButton(.signIn) { request in
                    request.requestedScopes = []
                } onCompletion: { result in
                    Task { await appleCompleted(result) }
                }
                .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                .frame(height: DS.Size.buttonL)
                .clipShape(Capsule())
                .disabled(isWorking)

                if let error {
                    Text(error)
                        .textStyle(.label)
                        .foregroundStyle(DS.Color.muted)
                        .padding(.horizontal, DS.Space.s16)
                        .accessibilityAddTraits(.updatesFrequently)
                }

                #if DEBUG
                developerSignIn
                #endif
            }
            .padding(.horizontal, DS.Space.screenH)
            .padding(.top, DS.Space.topInset + DS.Space.cardPadHero)
            .padding(.bottom, DS.Space.cardPadHero)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(DS.Color.bg)
        .foregroundStyle(DS.Color.ink)
        .onAppear { server = session.serverURL.absoluteString }
    }

    #if DEBUG
    private var developerSignIn: some View {
        VStack(alignment: .leading, spacing: DS.Space.rowGap) {
            GroupLabel(title: "Developer")
                .padding(.leading, DS.Space.s16)
                .padding(.top, DS.Space.inner)
            field("Server", text: $server, field: .server)
                .keyboardType(.URL)
                .textContentType(.URL)
            field("Developer code", text: $code, field: .code)
                .textContentType(.oneTimeCode)
            PrimaryButton(title: "Sign in for development", isEnabled: !code.isEmpty && !isWorking) {
                Task { await devSignIn() }
            }
            Text("Uses DEV_LOGIN_CODE from backend/.env. Works only while the backend runs with APP_ENV=dev.")
                .textStyle(.caption)
                .foregroundStyle(DS.Color.muted)
                .padding(.horizontal, DS.Space.s16)
        }
    }

    private func field(_ placeholder: LocalizedStringKey, text: Binding<String>, field: Field) -> some View {
        TextField(placeholder, text: text)
            .font(DS.Font.bitter(16, .regular))
            .foregroundStyle(DS.Color.ink)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused($focused, equals: field)
            .padding(.horizontal, DS.Space.s16)
            .frame(height: DS.Size.fieldSearch)
            .background(DS.Color.card, in: Capsule())
    }

    private func devSignIn() async {
        guard applyServer() else { return }
        await run { try await session.signInForDevelopment(code: code.trimmingCharacters(in: .whitespaces)) }
    }
    #endif

    /// Debug builds can point the app at another backend (e.g. the tunnel URL on a real iPhone).
    private func applyServer() -> Bool {
        let trimmed = server.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: trimmed), url.scheme == "http" || url.scheme == "https", url.host() != nil else {
            error = "Enter the server address, like http://localhost:8000"
            return false
        }
        session.setServer(url)
        return true
    }

    private func appleCompleted(_ result: Result<ASAuthorization, Error>) async {
        switch result {
        case let .success(authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let data = credential.identityToken,
                  let token = String(data: data, encoding: .utf8)
            else {
                error = "Apple didn't return a sign-in token. Try again."
                return
            }
            #if DEBUG
            guard applyServer() else { return }
            #endif
            await run { try await session.signInWithApple(identityToken: token) }
        case let .failure(failure):
            if (failure as? ASAuthorizationError)?.code == .canceled { return }
            // Without the Sign in with Apple capability (paid developer membership) this fails here.
            error = "Sign in with Apple isn't available in this build yet."
        }
    }

    private func run(_ work: () async throws -> Void) async {
        isWorking = true
        error = nil
        defer { isWorking = false }
        do {
            try await work()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

#Preview {
    let _ = DS.Font.registerFonts()
    SignInView()
        .environment(AppSession())
}
