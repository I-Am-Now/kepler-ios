import Foundation
import Observation
import UIKit

@MainActor
enum Haptics {
    static func light() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    static func medium() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    static func warning() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}

@MainActor
@Observable
final class AppState {
    let settings = AppSettings()
    let cache = SessionCacheStore()

    var health: HealthResponse?
    var latencyMs: Int?
    var projects: [KeplerProject] = []
    var sessions: [KeplerSession] = []
    var activeRuns: [RunSnapshot] = []
    var isLoading = false
    var connectionError: String?
    var lastRefreshed: Date?

    var availableModels: [String] {
        if let models = health?.models, !models.isEmpty {
            return models
        }
        return [
            "Gemini 4 Neon (High)",
            "Gemini 4 Neon (Medium)",
            "Gemini 4 Neon (XHigh)",
            "Gemini 4 Carbon (High)",
            "Gemini 4 Carbon (Medium)",
            "Gemini 3.8 Flash (High)",
        ]
    }

    var availableModes: [String] {
        if let modes = health?.modes, !modes.isEmpty {
            return modes
        }
        return ["standard", "plan", "accept-edits"]
    }

    var isConnected: Bool {
        health?.ok == true && connectionError == nil
    }

    func makeClient() throws -> BridgeClient {
        guard let url = settings.normalizedBaseURL else {
            throw BridgeError.invalidURL
        }
        return BridgeClient(baseURL: url, token: settings.bearerToken)
    }

    func testConnectionOnly() async -> String {
        do {
            let client = try makeClient()
            let (h, ms) = try await client.checkHealthWithLatency()
            self.health = h
            self.latencyMs = ms
            if settings.bearerToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.connectionError = "Bridge is reachable on \(h.host) (\(ms) ms), but token is missing."
                return self.connectionError!
            }
            _ = try await client.fetchSessions()
            self.connectionError = nil
            Haptics.success()
            let ver = h.version.map { "v\($0)" } ?? ""
            return "Connected to \(h.host) \(ver) (\(ms) ms, \(h.models.count) models)."
        } catch {
            self.connectionError = error.localizedDescription
            Haptics.warning()
            return error.localizedDescription
        }
    }

    func refreshAll(silent: Bool = false) async {
        if !silent {
            isLoading = true
        }
        defer {
            if !silent {
                isLoading = false
            }
        }

        do {
            let client = try makeClient()
            let (h, ms) = try await client.checkHealthWithLatency()
            self.health = h
            self.latencyMs = ms

            async let loadedProjects = client.fetchProjects()
            async let loadedSessions = client.fetchSessions()
            async let loadedRuns = client.fetchRuns()

            self.projects = try await loadedProjects
            self.sessions = try await loadedSessions
            let runs = (try? await loadedRuns) ?? []
            self.activeRuns = runs.filter { $0.isRunning }
            self.cache.syncFromServer(sessions: self.sessions, activeRuns: self.activeRuns)
            self.connectionError = nil
            self.lastRefreshed = Date()
        } catch {
            self.connectionError = error.localizedDescription
        }
    }

    func refreshIfStale(minInterval: TimeInterval = 3) async {
        guard !settings.bearerToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        guard !isLoading else { return }
        if let lastRefreshed, Date().timeIntervalSince(lastRefreshed) < minInterval, !sessions.isEmpty {
            return
        }
        await refreshAll(silent: !sessions.isEmpty)
    }

    func activeRun(forWorkspace path: String) -> RunSnapshot? {
        let norm = SessionCacheStore.normalizeWorkspace(path)
        return activeRuns.first { SessionCacheStore.normalizeWorkspace($0.cwd) == norm }
    }

    func latestSession(forWorkspace path: String) -> KeplerSession? {
        let norm = SessionCacheStore.normalizeWorkspace(path)
        if let preferredId = cache.lastSessionId(forWorkspace: norm),
           let matched = sessions.first(where: { $0.id == preferredId })
        {
            return matched
        }
        return sessions.first {
            guard let ws = $0.workspace, !ws.isEmpty else { return false }
            return SessionCacheStore.normalizeWorkspace(ws) == norm
        }
    }

    func resumeContext(for project: KeplerProject) -> ChatLaunchContext {
        let norm = SessionCacheStore.normalizeWorkspace(project.path)

        if let run = activeRun(forWorkspace: norm) {
            let cid = !run.conversationId.isEmpty ? run.conversationId : cache.lastSessionId(forWorkspace: norm)
            return ChatLaunchContext(
                conversationId: cid,
                title: project.name,
                workspacePath: project.path,
                activeRunId: run.runId
            )
        }

        if let cachedRunId = cache.activeRunId(forConversation: nil, workspacePath: norm) {
            return ChatLaunchContext(
                conversationId: cache.lastSessionId(forWorkspace: norm),
                title: project.name,
                workspacePath: project.path,
                activeRunId: cachedRunId
            )
        }

        if let cachedSessionId = cache.lastSessionId(forWorkspace: norm) {
            let matchingSession = sessions.first { $0.id == cachedSessionId }
            return ChatLaunchContext(
                conversationId: cachedSessionId,
                title: matchingSession?.title ?? project.name,
                workspacePath: project.path,
                activeRunId: matchingSession?.activeRunId
            )
        }

        if let latest = latestSession(forWorkspace: norm) {
            return ChatLaunchContext(
                conversationId: latest.id,
                title: latest.title,
                workspacePath: project.path,
                activeRunId: latest.activeRunId
            )
        }

        return ChatLaunchContext(
            conversationId: nil,
            title: project.name,
            workspacePath: project.path
        )
    }
}
