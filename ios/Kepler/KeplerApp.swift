import SwiftUI

@main
struct KeplerApp: App {
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(appState)
                .tint(KeplerTheme.tealAction)
        }
    }
}
