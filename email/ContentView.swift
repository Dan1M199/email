import SwiftData
import SwiftUI

/// Signed out → sign in. Signed in → the app on real mail.
struct ContentView: View {
    @State private var session = AppSession()
    @AppStorage(AppAppearance.storageKey) private var appearance = AppAppearance.system

    var body: some View {
        Group {
            #if DEBUG
            // Screenshots and UI checks: launch with `-previewData YES` to run on the bundled preview mail.
            if UserDefaults.standard.bool(forKey: "previewData") {
                RootView()
            } else if session.isSignedIn {
                LiveApp()
                    .id(session.serverURL)
            } else {
                SignInView()
                    .transition(.opacity)
            }
            #else
            if session.isSignedIn {
                LiveApp()
                    .id(session.serverURL)
            } else {
                SignInView()
                    .transition(.opacity)
            }
            #endif
        }
        .animation(DS.Motion.quick, value: session.isSignedIn)
        #if DEBUG
        .task {
            // UI testing: launch with `-devSignInCode <code>` to skip the sign-in screen.
            if !session.isSignedIn, let code = UserDefaults.standard.string(forKey: "devSignInCode") {
                try? await session.signInForDevelopment(code: code)
            }
        }
        #endif
        .environment(session)
        .onChange(of: appearance, initial: true) { _, value in value.apply() }
    }
}

/// Owns the cache and the sync engine for one signed-in session.
private struct LiveApp: View {
    @Environment(AppSession.self) private var session
    @Environment(\.scenePhase) private var scenePhase

    @State private var engine: SyncEngine?

    /// How often to check for new mail while the app is open (push to the phone arrives in M9).
    private static let syncInterval = Duration.seconds(30)

    var body: some View {
        Group {
            if let engine {
                RootView(store: engine.store)
                    .environment(engine)
            } else {
                ZStack(alignment: .topLeading) {
                    DS.Color.bg.ignoresSafeArea()
                    VStack(alignment: .leading, spacing: DS.Space.rowGap) {
                        Text("Inbox").textStyle(.cardTitle).redacted(reason: .placeholder)
                        ForEach(0..<6, id: \.self) { _ in SkeletonMailRow() }
                    }
                    .padding(.horizontal, DS.Space.screenH)
                    .padding(.top, DS.Space.topInset)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Loading mail")
                }
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            if engine == nil {
                await Task.yield()
                guard !Task.isCancelled else { return }
                engine = SyncEngine(session: session, container: MailCache.container())
            }
            guard let engine else { return }
            while !Task.isCancelled {
                await engine.sync()
                try? await Task.sleep(for: Self.syncInterval)
            }
        }
        .onChange(of: session.isSignedIn) { _, signedIn in
            if !signedIn { engine?.reset() }
        }
    }
}

#Preview {
    let _ = DS.Font.registerFonts()
    ContentView()
}
