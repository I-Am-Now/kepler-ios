import Foundation

enum BridgeError: LocalizedError {
    case invalidURL
    case missingToken
    case httpStatus(Int, String)
    case decodingFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Bridge URL is invalid. Check Settings."
        case .missingToken:
            return "Bridge token is missing. Paste your Mac token in Settings."
        case .httpStatus(let code, let body):
            if code == 401 {
                return "Unauthorized (401). Double check your bridge token in Settings."
            }
            return "Mac bridge returned HTTP \(code): \(body)"
        case .decodingFailed(let detail):
            return "Could not read response from Mac: \(detail)"
        }
    }
}

struct SSEFrameParser: Sendable {
    private var lineBuffer: [UInt8] = []
    private var currentEvent: String = ""
    private var dataLines: [String] = []

    mutating func feed(_ byte: UInt8) -> BridgeSSEEvent? {
        if byte == 0x0A { // '\n'
            if lineBuffer.last == 0x0D { // strip '\r'
                lineBuffer.removeLast()
            }
            let line = String(decoding: lineBuffer, as: UTF8.self)
            lineBuffer.removeAll(keepingCapacity: true)
            return processLine(line)
        } else {
            lineBuffer.append(byte)
            return nil
        }
    }

    mutating func feed<S: Sequence>(_ bytes: S) -> [BridgeSSEEvent] where S.Element == UInt8 {
        var events: [BridgeSSEEvent] = []
        for b in bytes {
            if let evt = feed(b) {
                events.append(evt)
            }
        }
        return events
    }

    mutating func finish() -> [BridgeSSEEvent] {
        var events: [BridgeSSEEvent] = []
        if !lineBuffer.isEmpty {
            if lineBuffer.last == 0x0D {
                lineBuffer.removeLast()
            }
            let line = String(decoding: lineBuffer, as: UTF8.self)
            lineBuffer.removeAll()
            if let evt = processLine(line) {
                events.append(evt)
            }
        }
        if let evt = flushEvent() {
            events.append(evt)
        }
        return events
    }

    private mutating func processLine(_ rawLine: String) -> BridgeSSEEvent? {
        if rawLine.isEmpty {
            return flushEvent()
        }
        if rawLine.hasPrefix(":") {
            return nil
        }
        if rawLine.hasPrefix("event:") {
            currentEvent = rawLine.dropFirst(6).trimmingCharacters(in: .whitespaces)
        } else if rawLine.hasPrefix("data:") {
            var val = String(rawLine.dropFirst(5))
            if val.hasPrefix(" ") {
                val.removeFirst()
            }
            dataLines.append(val)
        }
        return nil
    }

    private mutating func flushEvent() -> BridgeSSEEvent? {
        guard !currentEvent.isEmpty, !dataLines.isEmpty else {
            currentEvent = ""
            dataLines.removeAll(keepingCapacity: true)
            return nil
        }
        let eventName = currentEvent
        let joined = dataLines.joined(separator: "\n")
        currentEvent = ""
        dataLines.removeAll(keepingCapacity: true)
        guard let data = joined.data(using: .utf8) else { return nil }
        return BridgeSSEEvent.parse(eventName: eventName, jsonData: data)
    }
}

struct BridgeClient: Sendable {
    let baseURL: URL
    let token: String

    private func authorizedRequest(path: String, method: String = "GET", timeout: TimeInterval = 25) throws -> URLRequest {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw BridgeError.missingToken
        }
        guard let url = URL(string: path, relativeTo: baseURL) else {
            throw BridgeError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("Bearer \(trimmed)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        return req
    }

    func checkHealthWithLatency() async throws -> (HealthResponse, Int) {
        guard let url = URL(string: "/healthz", relativeTo: baseURL) else {
            throw BridgeError.invalidURL
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let start = Date()
        let (data, response) = try await URLSession.shared.data(for: req)
        let latencyMs = max(1, Int(Date().timeIntervalSince(start) * 1000))
        try validateHTTP(response: response, data: data)
        let health = try decode(HealthResponse.self, from: data)
        return (health, latencyMs)
    }

    func fetchProjects() async throws -> [KeplerProject] {
        let req = try authorizedRequest(path: "/api/projects")
        let (data, response) = try await URLSession.shared.data(for: req)
        try validateHTTP(response: response, data: data)
        return try decode(ProjectsResponse.self, from: data).projects
    }

    func fetchSessions() async throws -> [KeplerSession] {
        let req = try authorizedRequest(path: "/api/sessions")
        let (data, response) = try await URLSession.shared.data(for: req)
        try validateHTTP(response: response, data: data)
        return try decode(SessionsResponse.self, from: data).sessions
    }

    func fetchSessionDetail(conversationId: String) async throws -> MessagesResponse {
        let req = try authorizedRequest(path: "/api/sessions/\(conversationId)/messages")
        let (data, response) = try await URLSession.shared.data(for: req)
        try validateHTTP(response: response, data: data)
        return try decode(MessagesResponse.self, from: data)
    }

    func uploadAttachment(filename: String, mimeType: String, data: Data) async throws -> UploadedAttachment {
        var req = try authorizedRequest(path: "/api/uploads", method: "POST", timeout: 90)
        req.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        let encodedName = filename.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "attachment"
        req.setValue(encodedName, forHTTPHeaderField: "X-Filename")
        req.httpBody = data
        let (respData, response) = try await URLSession.shared.data(for: req)
        try validateHTTP(response: response, data: respData)
        return try decode(UploadedAttachment.self, from: respData)
    }

    func fetchUploadData(storedName: String) async throws -> Data {
        let encoded = storedName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? storedName
        let req = try authorizedRequest(path: "/api/uploads/\(encoded)", timeout: 45)
        let (data, response) = try await URLSession.shared.data(for: req)
        try validateHTTP(response: response, data: data)
        return data
    }

    func startRun(request payload: StartRunRequest) async throws -> RunSnapshot {
        var req = try authorizedRequest(path: "/api/runs", method: "POST", timeout: 20)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(payload)
        let (data, response) = try await URLSession.shared.data(for: req)
        try validateHTTP(response: response, data: data)
        return try decode(RunSnapshot.self, from: data)
    }

    func fetchRun(runId: String) async throws -> RunSnapshot {
        let req = try authorizedRequest(path: "/api/runs/\(runId)", timeout: 15)
        let (data, response) = try await URLSession.shared.data(for: req)
        try validateHTTP(response: response, data: data)
        return try decode(RunSnapshot.self, from: data)
    }

    func fetchRuns() async throws -> [RunSnapshot] {
        let req = try authorizedRequest(path: "/api/runs", timeout: 15)
        let (data, response) = try await URLSession.shared.data(for: req)
        try validateHTTP(response: response, data: data)
        return try decode(RunsResponse.self, from: data).runs
    }

    func cancelRun(runId: String) async {
        guard let req = try? authorizedRequest(path: "/api/runs/\(runId)/cancel", method: "POST", timeout: 10) else {
            return
        }
        _ = try? await URLSession.shared.data(for: req)
    }

    func streamRunEvents(runId: String, afterSeq: Int) -> AsyncThrowingStream<BridgeSSEEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var req = try authorizedRequest(
                        path: "/api/runs/\(runId)/events?after=\(afterSeq)",
                        method: "GET",
                        timeout: 900
                    )
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")

                    let (bytes, response) = try await URLSession.shared.bytes(for: req)
                    if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                        var errBytes: [UInt8] = []
                        for try await b in bytes {
                            errBytes.append(b)
                            if errBytes.count >= 300 { break }
                        }
                        let errText = String(decoding: errBytes, as: UTF8.self)
                        throw BridgeError.httpStatus(http.statusCode, errText)
                    }

                    var parser = SSEFrameParser()
                    for try await byte in bytes {
                        if Task.isCancelled { break }
                        if let parsed = parser.feed(byte) {
                            continuation.yield(parsed)
                        }
                    }

                    for parsed in parser.finish() {
                        continuation.yield(parsed)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private func validateHTTP(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw BridgeError.httpStatus(http.statusCode, String(body.prefix(240)))
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw BridgeError.decodingFailed(error.localizedDescription)
        }
    }
}
