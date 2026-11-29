import SwiftUI

struct ContentView: View {
    @Environment(AppState.self) private var appState
    @State private var selectedTab = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            SessionsView(openSettings: { selectedTab = 2 })
                .tabItem {
                    Label("Sessions", systemImage: "bubble.left.and.bubble.right")
                }
                .tag(0)

            ProjectsView()
                .tabItem {
                    Label("Projects", systemImage: "folder")
                }
                .tag(1)

            SettingsView()
                .tabItem {
                    Label("Settings", systemImage: "gearshape")
                }
                .tag(2)
        }
        .task {
            if appState.settings.bearerToken.isEmpty {
                selectedTab = 2
            } else {
                await appState.refreshAll()
            }
        }
    }
}
