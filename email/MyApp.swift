import SwiftUI

@main struct MyApp: App {
    init() {
        DS.Font.registerFonts()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
