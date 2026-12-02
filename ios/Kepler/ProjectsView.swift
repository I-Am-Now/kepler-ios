import SwiftUI

struct ProjectsView: View {
    @Environment(AppState.self) private var appState
    @State private var searchText = ""
    @State private var activeChat: ChatLaunchContext?

    private var pinnedProjects: [KeplerProject] {
        appState.projects.filter { appState.settings.isPinned($0.path) }
    }

    private var groupedProjects: [(String, [KeplerProject])] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matching = q.isEmpty
            ? appState.projects
            : appState.projects.filter {
                $0.name.lowercased().contains(q)
                    || $0.path.lowercased().contains(q)
                    || $0.group.lowercased().contains(q)
            }
        let order = ["Home", "Projects", "Agents", "Code"]
        let dict = Dictionary(grouping: matching, by: \.group)
        return order.compactMap { key in
            guard let items = dict[key], !items.isEmpty else { return nil }
            return (key, items)
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                KeplerTheme.pageSurface.ignoresSafeArea()

                List {
                    if searchText.isEmpty && !pinnedProjects.isEmpty {
                        Section("Pinned") {
                            ForEach(pinnedProjects) { project in
                                projectRow(project)
                            }
                        }
                    }

                    if groupedProjects.isEmpty && !appState.isLoading {
                        ContentUnavailableView(
                            "No Projects Loaded",
                            systemImage: "folder.badge.questionmark",
                            description: Text("Pull down to refresh your Mac project directories.")
                        )
                        .listRowBackground(Color.clear)
                    } else {
                        ForEach(groupedProjects, id: \.0) { group, items in
                            Section(group) {
                                ForEach(items) { project in
                                    projectRow(project)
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
            .navigationTitle("Projects")
            .searchable(text: $searchText, prompt: "Search Mac folders")
            .navigationDestination(item: $activeChat) { ctx in
                ChatView(launchContext: ctx)
            }
            .onAppear {
                Task { await appState.refreshIfStale() }
            }
        }
    }

    private func projectRow(_ project: KeplerProject) -> some View {
        let pinned = appState.settings.isPinned(project.path)
        let activeRun = appState.activeRun(forWorkspace: project.path)
        let existingSession = appState.latestSession(forWorkspace: project.path)
        let hasHistory = activeRun != nil || existingSession != nil || appState.cache.lastSessionId(forWorkspace: project.path) != nil
        return Button {
            Haptics.light()
            activeChat = appState.resumeContext(for: project)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: project.isGit ? "chevron.left.forwardslash.chevron.right" : "folder.fill")
                    .font(.body)
                    .foregroundStyle(project.isGit ? KeplerTheme.tealAction : KeplerTheme.goldEmphasis)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(project.name)
                            .font(.headline)
                            .foregroundStyle(KeplerTheme.mainInk)
                        if pinned {
                            Image(systemName: "pin.fill")
                                .font(.caption2)
                                .foregroundStyle(KeplerTheme.goldEmphasis)
                        }
                        if activeRun != nil {
                            Text("LIVE")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(KeplerTheme.tealAction.opacity(0.18), in: Capsule())
                                .foregroundStyle(KeplerTheme.tealAction)
                        } else if hasHistory {
                            Image(systemName: "bubble.left.and.bubble.right.fill")
                                .font(.caption2)
                                .foregroundStyle(KeplerTheme.tealAction.opacity(0.85))
                        }
                    }
                    if let preview = existingSession?.preview, !preview.isEmpty {
                        Text(preview)
                            .font(.caption)
                            .foregroundStyle(KeplerTheme.secondaryInk)
                            .lineLimit(1)
                    } else {
                        Text(abbreviatePath(project.path))
                            .font(.caption.monospaced())
                            .foregroundStyle(KeplerTheme.secondaryInk)
                            .lineLimit(1)
                    }
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(KeplerTheme.secondaryInk)
            }
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
        .listRowBackground(KeplerTheme.secondarySurface)
        .contextMenu {
            Button {
                Haptics.light()
                activeChat = ChatLaunchContext(
                    conversationId: nil,
                    title: project.name,
                    workspacePath: project.path,
                    forceNew: true
                )
            } label: {
                Label("Start New Chat", systemImage: "square.and.pencil")
            }

            Button {
                appState.settings.togglePin(project.path)
                Haptics.light()
            } label: {
                Label(pinned ? "Unpin Project" : "Pin Project", systemImage: pinned ? "pin.slash" : "pin")
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                appState.settings.togglePin(project.path)
                Haptics.light()
            } label: {
                Label(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin")
            }
            .tint(KeplerTheme.goldEmphasis)
        }
    }

    private func abbreviatePath(_ path: String) -> String {
        guard !path.isEmpty else { return "~" }
        if let home = appState.health?.homeDir, !home.isEmpty, path.hasPrefix(home) {
            let suffix = String(path.dropFirst(home.count))
            return suffix.isEmpty ? "~" : "~" + suffix
        }
        return path
    }
}
