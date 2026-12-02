import Foundation

struct HealthResponse: Codable, Sendable {
    let ok: Bool
    let service: String
    let version: String?
    let host: String
    let homeDir: String?
    let models: [String]
    let defaultModel: String
    let modes: [String]?
    let defaultMode: String?
    let activeRuns: Int?
    let uploads: Bool?
    let maxUploadBytes: Int?
    let time: String

    enum CodingKeys: String, CodingKey {
        case ok, service, version, host, models, modes, uploads, time
        case homeDir = "home_dir"
        case defaultModel = "default_model"
        case defaultMode = "default_mode"
        case activeRuns = "active_runs"
        case maxUploadBytes = "max_upload_bytes"
    }
}

struct ProjectsResponse: Codable, Sendable {
    let projects: [KeplerProject]
}

struct KeplerProject: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let path: String
    let group: String
    let isGit: Bool
    let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id, name, path, group
        case isGit = "is_git"
        case updatedAt = "updated_at"
    }
}

struct SessionsResponse: Codable, Sendable {
    let sessions: [KeplerSession]
}

struct KeplerSession: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let status: String
    let size: String
    let modified: String
    let messageCount: Int?
    let preview: String?
    let updatedAt: String?
    let model: String?
    let workspace: String?
    let activeRunId: String?

    enum CodingKeys: String, CodingKey {
        case id, title, status, size, modified, preview, model, workspace
        case messageCount = "message_count"
        case updatedAt = "updated_at"
        case activeRunId = "active_run_id"
    }

    var isRunning: Bool {
        status.lowercased() == "running" || activeRunId != nil
    }

    var displaySubtitle: String {
        if let preview, !preview.isEmpty {
            return preview
        }
        return modified.isEmpty ? id.prefix(8).description : modified
    }

    var shortWorkspaceName: String? {
        guard let ws = workspace, !ws.isEmpty else { return nil }
        if ws == AppSettings.defaultWorkspacePath { return "~" }
        return URL(fileURLWithPath: ws).lastPathComponent
    }
}

struct MessagesResponse: Codable, Sendable {
    let conversationId: String
    let workspace: String?
    let activeRunId: String?
    let messages: [ChatMessage]

    enum CodingKeys: String, CodingKey {
        case conversationId = "conversation_id"
        case workspace
        case activeRunId = "active_run_id"
        case messages
    }
}

struct UploadedAttachment: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let filename: String
    let storedName: String
    let path: String
    let mimeType: String
    let sizeBytes: Int
    let kind: String

    enum CodingKeys: String, CodingKey {
        case id, filename, path, kind
        case storedName = "stored_name"
        case mimeType = "mime_type"
        case sizeBytes = "size_bytes"
    }

    var isImage: Bool { kind == "image" || mimeType.hasPrefix("image/") }

    var formattedSize: String {
        guard sizeBytes > 0 else { return "" }
        return ByteCountFormatter.string(fromByteCount: Int64(sizeBytes), countStyle: .file)
    }

    var iconName: String {
        switch kind {
        case "image": return "photo.fill"
        case "pdf": return "doc.richtext.fill"
        case "audio": return "waveform"
        case "video": return "film.fill"
        default: return "doc.text.fill"
        }
    }
}

struct PendingAttachment: Identifiable, Equatable, Sendable {
    let id: String
    let filename: String
    let mimeType: String
    let data: Data
    let kind: String
    let thumbnailData: Data?

    var isImage: Bool { kind == "image" || mimeType.hasPrefix("image/") }

    var sizeBytes: Int { data.count }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
    }

    var iconName: String {
        switch kind {
        case "image": return "photo.fill"
        case "pdf": return "doc.richtext.fill"
        case "audio": return "waveform"
        case "video": return "film.fill"
        default: return "doc.text.fill"
        }
    }
}

struct ChatMessage: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let role: String
    var content: String
    let createdAt: String
    let model: String
    var attachments: [UploadedAttachment]?

    init(
        id: String,
        role: String,
        content: String,
        createdAt: String,
        model: String,
        attachments: [UploadedAttachment]? = nil
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.createdAt = createdAt
        self.model = model
        self.attachments = attachments
    }

    enum CodingKeys: String, CodingKey {
        case id, role, content, model, attachments
        case createdAt = "created_at"
    }

    var isUser: Bool { role == "user" }
}

struct RunStep: Codable, Identifiable, Equatable, Sendable {
    let index: Int
    let kind: String
    let label: String
    let state: String
    let durationSeconds: Double?

    var id: String { "\(kind)-\(index)-\(label)" }
    var isDone: Bool { state.uppercased() == "DONE" }

    enum CodingKeys: String, CodingKey {
        case index, kind, label, state
        case durationSeconds = "duration_seconds"
    }
}

struct RunsResponse: Codable, Sendable {
    let runs: [RunSnapshot]
}

struct RunSnapshot: Codable, Identifiable, Equatable, Sendable {
    let runId: String
    let conversationId: String
    let prompt: String?
    let attachments: [UploadedAttachment]?
    let status: String
    let cwd: String
    let model: String
    let mode: String
    let sandbox: Bool
    let createdAt: String
    let finishedAt: String?
    let elapsedSeconds: Double
    let durationSeconds: Double
    let text: String
    let currentActivity: String
    let stepCount: Int
    let steps: [RunStep]
    let error: String?
    let lastSeq: Int

    var id: String { runId }
    var isRunning: Bool { status == "running" }

    enum CodingKeys: String, CodingKey {
        case prompt, attachments, status, cwd, model, mode, sandbox, text, steps, error
        case runId = "run_id"
        case conversationId = "conversation_id"
        case createdAt = "created_at"
        case finishedAt = "finished_at"
        case elapsedSeconds = "elapsed_seconds"
        case durationSeconds = "duration_seconds"
        case currentActivity = "current_activity"
        case stepCount = "step_count"
        case lastSeq = "last_seq"
    }
}

struct StartRunRequest: Codable, Sendable {
    let prompt: String
    let conversationId: String?
    let cwd: String
    let model: String
    let mode: String
    let sandbox: Bool
    let attachments: [UploadedAttachment]?

    init(
        prompt: String,
        conversationId: String?,
        cwd: String,
        model: String,
        mode: String,
        sandbox: Bool,
        attachments: [UploadedAttachment]? = nil
    ) {
        self.prompt = prompt
        self.conversationId = conversationId
        self.cwd = cwd
        self.model = model
        self.mode = mode
        self.sandbox = sandbox
        self.attachments = attachments
    }

    enum CodingKeys: String, CodingKey {
        case prompt, cwd, model, mode, sandbox, attachments
        case conversationId = "conversation_id"
    }
}

enum BridgeSSEEvent: Equatable, Sendable {
    case run(seq: Int, runId: String, conversationId: String, activity: String)
    case initialized(seq: Int, conversationId: String, model: String, cwd: String)
    case delta(seq: Int, text: String, conversationId: String)
    case activity(seq: Int, step: RunStep, activity: String, conversationId: String)
    case status(seq: Int, stepType: String, state: String, activity: String)
    case result(seq: Int, conversationId: String, response: String, durationSeconds: Double)
    case error(seq: Int, message: String)
    case done(seq: Int, conversationId: String, status: String)

    var seq: Int {
        switch self {
        case .run(let s, _, _, _),
             .initialized(let s, _, _, _),
             .delta(let s, _, _),
             .activity(let s, _, _, _),
             .status(let s, _, _, _),
             .result(let s, _, _, _),
             .error(let s, _),
             .done(let s, _, _):
            return s
        }
    }

    static func parse(eventName: String, jsonData: Data) -> BridgeSSEEvent? {
        guard let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            return nil
        }
        let seq = (obj["seq"] as? Int) ?? 0
        let cid = (obj["conversation_id"] as? String) ?? ""
        switch eventName {
        case "run":
            let runId = (obj["run_id"] as? String) ?? ""
            let act = (obj["activity"] as? String) ?? "Starting on Mac..."
            return .run(seq: seq, runId: runId, conversationId: cid, activity: act)
        case "init":
            let model = (obj["model"] as? String) ?? ""
            let cwd = (obj["cwd"] as? String) ?? ""
            return .initialized(seq: seq, conversationId: cid, model: model, cwd: cwd)
        case "delta":
            let text = (obj["text"] as? String) ?? ""
            return .delta(seq: seq, text: text, conversationId: cid)
        case "activity":
            let act = (obj["activity"] as? String) ?? "Working..."
            if let stepDict = obj["step"] as? [String: Any],
               let stepData = try? JSONSerialization.data(withJSONObject: stepDict),
               let step = try? JSONDecoder().decode(RunStep.self, from: stepData)
            {
                return .activity(seq: seq, step: step, activity: act, conversationId: cid)
            }
            return .status(seq: seq, stepType: "tool", state: "ACTIVE", activity: act)
        case "status":
            let stepType = (obj["step_type"] as? String) ?? ""
            let state = (obj["state"] as? String) ?? ""
            let act = (obj["activity"] as? String) ?? (stepType.replacingOccurrences(of: "_", with: " ").capitalized + "...")
            return .status(seq: seq, stepType: stepType, state: state, activity: act)
        case "result":
            let response = (obj["response"] as? String) ?? ""
            let duration = (obj["duration_seconds"] as? Double) ?? 0
            return .result(seq: seq, conversationId: cid, response: response, durationSeconds: duration)
        case "error":
            let err = (obj["error"] as? String) ?? "Unknown bridge error"
            return .error(seq: seq, message: err)
        case "done":
            let st = (obj["status"] as? String) ?? "completed"
            return .done(seq: seq, conversationId: cid, status: st)
        default:
            return nil
        }
    }
}

struct ChatLaunchContext: Identifiable, Hashable, Sendable {
    let id: String
    let conversationId: String?
    let title: String
    let workspacePath: String
    let activeRunId: String?
    let forceNew: Bool

    init(
        conversationId: String?,
        title: String,
        workspacePath: String,
        activeRunId: String? = nil,
        forceNew: Bool = false
    ) {
        self.id = forceNew
            ? "new-\(workspacePath)-\(UUID().uuidString)"
            : (conversationId ?? activeRunId ?? "new-\(workspacePath)-\(UUID().uuidString)")
        self.conversationId = conversationId
        self.title = title
        self.workspacePath = workspacePath
        self.activeRunId = activeRunId
        self.forceNew = forceNew
    }
}
