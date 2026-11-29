import SwiftUI
import UIKit

struct SessionsView: View {
    @Environment(AppState.self) private var appState
    var openSettings: () -> Void

    @State private var searchText = ""
    @State private var showNewSessionSheet = false
    @State private var activeChat: ChatLaunchContext?

    private var filteredSessions: [KeplerSession] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return appState.sessions }
        return appState.sessions.filter {
            $0.title.lowercased().contains(q)
                || $0.displaySubtitle.lowercased().contains(q)
                || ($0.shortWorkspaceName?.lowercased().contains(q) ?? false)
                || $0.id.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                KeplerTheme.pageSurface.ignoresSafeArea()

                List {
                    Section {
                        statusCard
                            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }

                    if !appState.activeRuns.isEmpty {
                        Section("Running on Mac Studio") {
                            ForEach(appState.activeRuns) { run in
                                Button {
                                    activeChat = ChatLaunchContext(
                                        conversationId: run.conversationId.isEmpty ? nil : run.conversationId,
                                        title: URL(fileURLWithPath: run.cwd).lastPathComponent,
                                        workspacePath: run.cwd,
                                        activeRunId: run.runId
                                    )
                                } label: {
                                    HStack(spacing: 12) {
                                        ProgressView()
                                            .tint(KeplerTheme.tealAction)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(run.currentActivity)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(KeplerTheme.mainInk)
                                                .lineLimit(1)
                                            Text("\(URL(fileURLWithPath: run.cwd).lastPathComponent)  |  \(run.stepCount) steps")
                                                .font(.caption)
                                                .foregroundStyle(KeplerTheme.secondaryInk)
                                        }
                                        Spacer()
                                        Text("Open")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(KeplerTheme.tealAction)
                                    }
                                    .padding(.vertical, 4)
                                }
                                .listRowBackground(KeplerTheme.secondarySurface)
                            }
                        }
                    }

                    if filteredSessions.isEmpty && !appState.isLoading {
                        Section {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(appState.settings.bearerToken.isEmpty ? "Connect to Mac Studio" : "No sessions found")
                                    .font(.headline)
                                    .foregroundStyle(KeplerTheme.mainInk)
                                Text(
                                    appState.settings.bearerToken.isEmpty
                                        ? "Open Settings and paste your Kepler bridge token to view and resume your Mac Studio sessions."
                                        : "Tap New Session to start working with Kepler in any project folder."
                                )
                                .font(.subheadline)
                                .foregroundStyle(KeplerTheme.secondaryInk)

                                if appState.settings.bearerToken.isEmpty {
                                    Button("Open Settings", action: openSettings)
                                        .buttonStyle(.borderedProminent)
                                        .padding(.top, 4)
                                }
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(KeplerTheme.secondarySurface, in: RoundedRectangle(cornerRadius: 12))
                            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                        }
                    } else {
                        Section("Mac Studio Sessions") {
                            ForEach(filteredSessions) { session in
                                Button {
                                    activeChat = ChatLaunchContext(
                                        conversationId: session.id,
                                        title: session.title,
                                        workspacePath: session.workspace ?? AppSettings.defaultWorkspacePath,
                                        activeRunId: session.activeRunId
                                    )
                                } label: {
                                    SessionRow(session: session)
                                }
                                .buttonStyle(.plain)
                                .listRowBackground(KeplerTheme.secondarySurface)
                                .contextMenu {
                                    Button {
                                        UIPasteboard.general.string = session.id
                                        Haptics.light()
                                    } label: {
                                        Label("Copy Session ID", systemImage: "doc.on.doc")
                                    }
                                }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .refreshable {
                    await appState.refreshAll()
                }
            }
            .navigationTitle("Kepler")
            .searchable(text: $searchText, prompt: "Search sessions")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await appState.refreshAll() }
                    } label: {
                        if appState.isLoading {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .accessibilityLabel("Refresh sessions")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showNewSessionSheet = true
                    } label: {
                        Label("New Session", systemImage: "square.and.pencil")
                    }
                }
            }
            .navigationDestination(item: $activeChat) { ctx in
                ChatView(launchContext: ctx)
            }
            .onAppear {
                if !appState.settings.bearerToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   appState.sessions.isEmpty,
                   !appState.isLoading
                {
                    Task { await appState.refreshAll() }
                }
            }
            .sheet(isPresented: $showNewSessionSheet) {
                NewSessionSheet { ctx in
                    showNewSessionSheet = false
                    activeChat = ctx
                }
            }
        }
    }

    private var statusCard: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(appState.isConnected ? KeplerTheme.statusSuccess : KeplerTheme.statusWarning)
                .frame(width: 10, height: 10)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(appState.isConnected ? "Mac Studio Online" : "Connection Needed")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(KeplerTheme.mainInk)
                    if let ms = appState.latencyMs, appState.isConnected {
                        Text("\(ms) ms")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(KeplerTheme.secondaryInk)
                    }
                }
                Text(appState.connectionError ?? (appState.health?.host ?? "Tailscale bridge ready"))
                    .font(.caption)
                    .foregroundStyle(KeplerTheme.secondaryInk)
                    .lineLimit(2)
            }

            Spacer()

            if !appState.isConnected {
                Button("Settings", action: openSettings)
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
            }
        }
        .padding(14)
        .background(KeplerTheme.secondarySurface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(KeplerTheme.borderSubtle, lineWidth: 1)
        )
    }
}

private struct SessionRow: View {
    let session: KeplerSession

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(session.title)
                    .font(.headline)
                    .foregroundStyle(KeplerTheme.mainInk)
                    .lineLimit(2)
                Spacer(minLength: 4)
                if session.isRunning {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(KeplerTheme.tealAction)
                            .frame(width: 6, height: 6)
                        Text("LIVE")
                            .font(.caption2.weight(.bold))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(KeplerTheme.tealAction.opacity(0.18), in: Capsule())
                    .foregroundStyle(KeplerTheme.tealAction)
                } else if session.status.lowercased() == "active" {
                    Text("ACTIVE")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(KeplerTheme.goldEmphasis.opacity(0.16), in: Capsule())
                        .foregroundStyle(KeplerTheme.goldEmphasis)
                }
            }

            Text(session.displaySubtitle)
                .font(.subheadline)
                .foregroundStyle(KeplerTheme.secondaryInk)
                .lineLimit(2)

            HStack(spacing: 10) {
                if let ws = session.shortWorkspaceName {
                    Label(ws, systemImage: "folder")
                        .lineLimit(1)
                }
                if !session.modified.isEmpty {
                    Label(session.modified, systemImage: "clock")
                }
                if let count = session.messageCount, count > 0 {
                    Label("\(count)", systemImage: "text.bubble")
                }
            }
            .font(.caption)
            .foregroundStyle(KeplerTheme.secondaryInk)
        }
        .padding(.vertical, 4)
    }
}

private struct NewSessionSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    var onStart: (ChatLaunchContext) -> Void

    @State private var searchText = ""

    private var pinnedProjects: [KeplerProject] {
        appState.projects.filter { appState.settings.isPinned($0.path) }
    }

    private var filteredProjects: [KeplerProject] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return appState.projects }
        return appState.projects.filter {
            $0.name.lowercased().contains(q) || $0.path.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if searchText.isEmpty && !pinnedProjects.isEmpty {
                    Section("Pinned Projects") {
                        ForEach(pinnedProjects) { project in
                            projectButton(project)
                        }
                    }
                }

                Section("All Mac Studio Projects") {
                    ForEach(filteredProjects) { project in
                        projectButton(project)
                    }
                }
            }
            .navigationTitle("New Session")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "Filter projects")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func projectButton(_ project: KeplerProject) -> some View {
        Button {
            Haptics.light()
            onStart(
                ChatLaunchContext(
                    conversationId: nil,
                    title: project.name,
                    workspacePath: project.path
                )
            )
        } label: {
            HStack(spacing: 12) {
                Image(systemName: project.isGit ? "chevron.left.forwardslash.chevron.right" : "folder")
                    .foregroundStyle(KeplerTheme.tealAction)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(project.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(KeplerTheme.mainInk)
                    Text(project.group)
                        .font(.caption)
                        .foregroundStyle(KeplerTheme.secondaryInk)
                }
                Spacer()
                Image(systemName: "arrow.right.circle")
                    .foregroundStyle(KeplerTheme.secondaryInk)
            }
        }
    }
}
