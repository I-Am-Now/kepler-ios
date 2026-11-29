import SwiftUI
import UIKit

struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var showToken = false
    @State private var testStatus: String?
    @State private var isTesting = false

    var body: some View {
        @Bindable var settings = appState.settings

        NavigationStack {
            ZStack {
                KeplerTheme.pageSurface.ignoresSafeArea()

                Form {
                    Section("Mac Studio Bridge (Tailscale)") {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Bridge URL")
                                .font(.caption)
                                .foregroundStyle(KeplerTheme.secondaryInk)
                            TextField(AppSettings.defaultBridgeURL, text: $settings.bridgeURL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                                .font(.footnote.monospaced())
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Bearer Token (stored in iOS Keychain)")
                                    .font(.caption)
                                    .foregroundStyle(KeplerTheme.secondaryInk)
                                Spacer()
                                Button(showToken ? "Hide" : "Show") {
                                    showToken.toggle()
                                }
                                .font(.caption)
                            }

                            HStack {
                                if showToken {
                                    TextField("Paste Mac Studio token", text: $settings.bearerToken)
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                        .font(.footnote.monospaced())
                                } else {
                                    SecureField("Paste Mac Studio token", text: $settings.bearerToken)
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                        .font(.footnote.monospaced())
                                }

                                Button("Paste") {
                                    if let clip = UIPasteboard.general.string {
                                        settings.bearerToken = clip.trimmingCharacters(in: .whitespacesAndNewlines)
                                        Task { await runTestAndSync() }
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }

                        Button {
                            Task { await runTestAndSync() }
                        } label: {
                            HStack {
                                if isTesting {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "antenna.radiowaves.left.and.right")
                                }
                                Text("Test Connection and Sync")
                            }
                        }

                        if let testStatus {
                            Text(testStatus)
                                .font(.footnote)
                                .foregroundStyle(appState.isConnected ? KeplerTheme.statusSuccess : KeplerTheme.statusError)
                        }
                    }

                    Section("Live Diagnostics") {
                        LabeledContent("Status") {
                            Text(appState.isConnected ? "Connected" : "Offline")
                                .foregroundStyle(appState.isConnected ? KeplerTheme.statusSuccess : KeplerTheme.statusWarning)
                                .fontWeight(.semibold)
                        }
                        if let ver = appState.health?.version {
                            LabeledContent("Bridge Version", value: "v\(ver)")
                        }
                        if let ms = appState.latencyMs {
                            LabeledContent("Latency", value: "\(ms) ms")
                        }
                        LabeledContent("Active Runs", value: "\(appState.activeRuns.count)")
                        LabeledContent("Loaded Projects", value: "\(appState.projects.count)")
                        LabeledContent("Loaded Sessions", value: "\(appState.sessions.count)")
                    }

                    Section("Kepler Defaults") {
                        Picker("Default Model", selection: $settings.selectedModel) {
                            ForEach(appState.availableModels, id: \.self) { model in
                                Text(model).tag(model)
                            }
                        }

                        Picker("Execution Mode", selection: $settings.executionMode) {
                            ForEach(appState.availableModes, id: \.self) { mode in
                                Text(AppSettings.modeDisplayName(mode)).tag(mode)
                            }
                        }

                        Toggle("Safe Terminal Sandbox", isOn: $settings.useSandbox)
                        Text(
                            settings.useSandbox
                                ? "Kepler runs turns inside the standard workspace sandbox."
                                : "Kepler runs turns without terminal sandbox limits on your Mac Studio."
                        )
                        .font(.caption)
                        .foregroundStyle(KeplerTheme.secondaryInk)
                    }

                    Section("Connection Notes") {
                        Text("1. Keep Tailscale ON on your iPhone.\n2. Bridge runs privately on your Mac Studio tailnet only (port 8788).\n3. Long turns keep running on Mac Studio even if you lock your phone.")
                            .font(.footnote)
                            .foregroundStyle(KeplerTheme.secondaryInk)
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Settings")
        }
    }

    private func runTestAndSync() async {
        isTesting = true
        testStatus = await appState.testConnectionOnly()
        if appState.isConnected {
            await appState.refreshAll()
        }
        isTesting = false
    }
}
