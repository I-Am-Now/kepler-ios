import Foundation

struct PersistedSessionCache: Codable, Equatable {
    var messagesBySession: [String: [ChatMessage]] = [:]
    var messagesByRun: [String: [ChatMessage]] = [:]
    var lastSessionByWorkspace: [String: String] = [:]
    var activeRunByWorkspace: [String: String] = [:]
    var activeRunBySession: [String: String] = [:]
    var draftsByKey: [String: String] = [:]
}

@MainActor
final class SessionCacheStore {
    private let fileURL: URL
    private(set) var data: PersistedSessionCache

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.fileURL = appSupport
                .appendingPathComponent("Kepler", isDirectory: true)
                .appendingPathComponent("session_cache.json")
        }
        self.data = Self.loadFromDisk(url: self.fileURL)
    }

    nonisolated static func normalizeWorkspace(_ path: String) -> String {
        var trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed.isEmpty ? AppSettings.defaultWorkspacePath : trimmed
    }

    func cachedMessages(conversationId: String?, runId: String?) -> [ChatMessage] {
        if let cid = conversationId, !cid.isEmpty, let msgs = data.messagesBySession[cid], !msgs.isEmpty {
            return msgs
        }
        if let rid = runId, !rid.isEmpty, let msgs = data.messagesByRun[rid], !msgs.isEmpty {
            return msgs
        }
        return []
    }

    func saveMessages(
        _ messages: [ChatMessage],
        conversationId: String?,
        runId: String?,
        workspacePath: String
    ) {
        let cleaned = messages.filter { $0.isUser || !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let ws = Self.normalizeWorkspace(workspacePath)

        if let cid = conversationId, !cid.isEmpty {
            if !cleaned.isEmpty {
                data.messagesBySession[cid] = cleaned
                pruneSessionCacheIfNeeded()
            }
            data.lastSessionByWorkspace[ws] = cid
        }
        if let rid = runId, !rid.isEmpty, !cleaned.isEmpty {
            data.messagesByRun[rid] = cleaned
            pruneRunCacheIfNeeded()
        }
        persist()
    }

    func recordActiveRun(runId: String, conversationId: String?, workspacePath: String) {
        guard !runId.isEmpty else { return }
        let ws = Self.normalizeWorkspace(workspacePath)
        data.activeRunByWorkspace[ws] = runId
        if let cid = conversationId, !cid.isEmpty {
            data.activeRunBySession[cid] = runId
            data.lastSessionByWorkspace[ws] = cid
        }
        persist()
    }

    func promoteRun(runId: String, toConversationId cid: String, workspacePath: String) {
        guard !cid.isEmpty else { return }
        let ws = Self.normalizeWorkspace(workspacePath)
        data.lastSessionByWorkspace[ws] = cid
        if !runId.isEmpty {
            if data.activeRunByWorkspace[ws] == runId {
                data.activeRunBySession[cid] = runId
            }
            if let runMsgs = data.messagesByRun[runId], !runMsgs.isEmpty {
                let existing = data.messagesBySession[cid] ?? []
                if runMsgs.count >= existing.count {
                    data.messagesBySession[cid] = runMsgs
                }
            }
        }
        persist()
    }

    func clearActiveRun(runId: String?, conversationId: String?, workspacePath: String) {
        let ws = Self.normalizeWorkspace(workspacePath)
        if let rid = runId, !rid.isEmpty {
            if data.activeRunByWorkspace[ws] == rid {
                data.activeRunByWorkspace.removeValue(forKey: ws)
            }
            data.activeRunBySession = data.activeRunBySession.filter { $0.value != rid }
            data.messagesByRun.removeValue(forKey: rid)
        }
        if let cid = conversationId, !cid.isEmpty {
            if runId == nil || data.activeRunBySession[cid] == runId {
                data.activeRunBySession.removeValue(forKey: cid)
            }
        }
        persist()
    }

    func syncFromServer(sessions: [KeplerSession], activeRuns: [RunSnapshot]) {
        // Keep only active runs that the Mac confirms are still running
        let runningById = Dictionary(uniqueKeysWithValues: activeRuns.map { ($0.runId, $0) })
        data.activeRunByWorkspace = data.activeRunByWorkspace.filter { runningById[$0.value] != nil }
        data.activeRunBySession = data.activeRunBySession.filter { runningById[$0.value] != nil }

        for run in activeRuns {
            let ws = Self.normalizeWorkspace(run.cwd)
            data.activeRunByWorkspace[ws] = run.runId
            if !run.conversationId.isEmpty {
                data.activeRunBySession[run.conversationId] = run.runId
                data.lastSessionByWorkspace[ws] = run.conversationId
            }
        }

        // Fill in latest known session per workspace from authoritative server ordering (newest first)
        var newestByWS: [String: String] = [:]
        for session in sessions {
            guard let rawWS = session.workspace, !rawWS.isEmpty else { continue }
            let ws = Self.normalizeWorkspace(rawWS)
            if newestByWS[ws] == nil {
                newestByWS[ws] = session.id
            }
        }
        for (ws, cid) in newestByWS {
            if data.lastSessionByWorkspace[ws] == nil {
                data.lastSessionByWorkspace[ws] = cid
            }
        }
        persist()
    }

    func lastSessionId(forWorkspace path: String) -> String? {
        data.lastSessionByWorkspace[Self.normalizeWorkspace(path)]
    }

    func activeRunId(forConversation cid: String?, workspacePath: String) -> String? {
        if let cid, !cid.isEmpty, let rid = data.activeRunBySession[cid] {
            return rid
        }
        return data.activeRunByWorkspace[Self.normalizeWorkspace(workspacePath)]
    }

    func draft(forKey key: String) -> String {
        data.draftsByKey[key] ?? ""
    }

    func saveDraft(_ text: String, forKey key: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            if data.draftsByKey.removeValue(forKey: key) != nil {
                persist()
            }
        } else if data.draftsByKey[key] != text {
            data.draftsByKey[key] = text
            persist()
        }
    }

    /// Merges server transcript messages with any local in-flight messages so closing and reopening
    /// a session mid-turn never wipes out what the user just wrote.
    nonisolated static func mergeServerMessages(
        server: [ChatMessage],
        local: [ChatMessage],
        isRunActive: Bool
    ) -> [ChatMessage] {
        if server.isEmpty {
            return local
        }
        guard isRunActive, !local.isEmpty else {
            return server
        }

        var merged = server
        // If local has a trailing user message not yet persisted into transcript.jsonl, preserve it
        if let lastLocalUser = local.last(where: { $0.isUser }) {
            let lastServerUser = server.last(where: { $0.isUser })
            if lastServerUser?.content != lastLocalUser.content {
                merged.append(lastLocalUser)
            }
        }
        return merged
    }

    private func pruneSessionCacheIfNeeded() {
        let maxSessions = 60
        guard data.messagesBySession.count > maxSessions else { return }
        let keep = Set(data.lastSessionByWorkspace.values)
        for key in data.messagesBySession.keys where !keep.contains(key) {
            data.messagesBySession.removeValue(forKey: key)
            if data.messagesBySession.count <= maxSessions {
                break
            }
        }
    }

    private func pruneRunCacheIfNeeded() {
        let maxRuns = 20
        guard data.messagesByRun.count > maxRuns else { return }
        let active = Set(data.activeRunByWorkspace.values).union(data.activeRunBySession.values)
        for key in data.messagesByRun.keys where !active.contains(key) {
            data.messagesByRun.removeValue(forKey: key)
            if data.messagesByRun.count <= maxRuns {
                break
            }
        }
    }

    private func persist() {
        do {
            let dir = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoded = try JSONEncoder().encode(data)
            try encoded.write(to: fileURL, options: .atomic)
        } catch {
            // Non-fatal: cache still works in memory
        }
    }

    private static func loadFromDisk(url: URL) -> PersistedSessionCache {
        guard let raw = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(PersistedSessionCache.self, from: raw)
        else {
            return PersistedSessionCache()
        }
        return decoded
    }
}
