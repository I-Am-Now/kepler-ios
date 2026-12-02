import XCTest
@testable import Kepler

final class KeplerTests: XCTestCase {
    func testParseSSEDeltaEvent() {
        let json = #"{"seq":4,"run_id":"r1","conversation_id":"c1","text":"Hello"}"#.data(using: .utf8)!
        let event = BridgeSSEEvent.parse(eventName: "delta", jsonData: json)
        XCTAssertEqual(event, .delta(seq: 4, text: "Hello", conversationId: "c1"))
    }

    func testParseSSEResultEvent() {
        let json = #"{"seq":7,"conversation_id":"c1","response":"Done","duration_seconds":1.5}"#.data(using: .utf8)!
        let event = BridgeSSEEvent.parse(eventName: "result", jsonData: json)
        XCTAssertEqual(event, .result(seq: 7, conversationId: "c1", response: "Done", durationSeconds: 1.5))
    }

    func testDecodeHealthResponse() throws {
        let json = """
        {
          "ok": true,
          "service": "kepler-ios-bridge",
          "version": "2.0",
          "host": "my-mac.local",
          "models": ["Gemini 4 Neon (High)"],
          "default_model": "Gemini 4 Neon (High)",
          "modes": ["standard", "plan", "accept-edits"],
          "default_mode": "standard",
          "active_runs": 1,
          "time": "2026-11-28T20:00:00Z"
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(HealthResponse.self, from: json)
        XCTAssertTrue(decoded.ok)
        XCTAssertEqual(decoded.version, "2.0")
        XCTAssertEqual(decoded.defaultModel, "Gemini 4 Neon (High)")
        XCTAssertEqual(decoded.activeRuns, 1)
    }

    func testSSEFrameParserMultiEventStreamWithActivity() {
        let stream = """
        event: run
        data: {"seq":1,"run_id":"r-1","conversation_id":"","activity":"Starting on Mac..."}

        : keepalive

        event: init
        data: {"seq":2,"conversation_id":"conv-42","model":"Gemini 4 Neon (High)","cwd":"/Users/developer"}

        event: activity
        data: {"seq":3,"conversation_id":"conv-42","activity":"Reading ChatView.swift","step":{"index":1,"kind":"tool","label":"Reading ChatView.swift","state":"ACTIVE","duration_seconds":null}}

        event: delta
        data: {"seq":4,"conversation_id":"conv-42","text":"Hello "}

        event: delta
        data: {"seq":5,"conversation_id":"conv-42","text":"world!"}

        event: result
        data: {"seq":6,"conversation_id":"conv-42","response":"Hello world!","duration_seconds":0.8}

        event: done
        data: {"seq":7,"conversation_id":"conv-42","status":"completed"}

        """

        var parser = SSEFrameParser()
        var events = parser.feed(stream.utf8)
        events.append(contentsOf: parser.finish())

        XCTAssertEqual(events.count, 7)
        XCTAssertEqual(events[0], .run(seq: 1, runId: "r-1", conversationId: "", activity: "Starting on Mac..."))
        XCTAssertEqual(events[1], .initialized(seq: 2, conversationId: "conv-42", model: "Gemini 4 Neon (High)", cwd: "/Users/developer"))
        XCTAssertEqual(
            events[2],
            .activity(
                seq: 3,
                step: RunStep(index: 1, kind: "tool", label: "Reading ChatView.swift", state: "ACTIVE", durationSeconds: nil),
                activity: "Reading ChatView.swift",
                conversationId: "conv-42"
            )
        )
        XCTAssertEqual(events[3], .delta(seq: 4, text: "Hello ", conversationId: "conv-42"))
        XCTAssertEqual(events[4], .delta(seq: 5, text: "world!", conversationId: "conv-42"))
        XCTAssertEqual(events[5], .result(seq: 6, conversationId: "conv-42", response: "Hello world!", durationSeconds: 0.8))
        XCTAssertEqual(events[6], .done(seq: 7, conversationId: "conv-42", status: "completed"))
    }

    func testMarkdownBlockParserSplitsCodeAndProse() {
        let sample = """
        Here is a command:

        ```bash
        echo "hello"
        ```

        All done!
        """
        let blocks = MarkdownBlock.parse(sample)
        XCTAssertEqual(blocks.count, 3)
        XCTAssertEqual(blocks[0], .prose(id: 0, text: "Here is a command:"))
        XCTAssertEqual(blocks[1], .code(id: 1, language: "bash", code: "echo \"hello\""))
        XCTAssertEqual(blocks[2], .prose(id: 2, text: "All done!"))
    }

    @MainActor
    func testSessionCachePersistsAndReopensProjectHistory() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("kepler-cache-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = SessionCacheStore(fileURL: tmp)
        let ws = "/Users/developer/Projects/sample-app/"
        let msgs = [
            ChatMessage(id: "u1", role: "user", content: "Yes please GO", createdAt: "2026-11-28T21:21:00Z", model: ""),
            ChatMessage(id: "a1", role: "assistant", content: "All 813 tests passed.", createdAt: "2026-11-28T21:28:00Z", model: "Gemini 4 Neon (High)"),
        ]

        store.recordActiveRun(runId: "run-1", conversationId: nil, workspacePath: ws)
        store.saveMessages(msgs, conversationId: nil, runId: "run-1", workspacePath: ws)
        store.promoteRun(runId: "run-1", toConversationId: "conv-1", workspacePath: ws)
        store.saveDraft("follow up note", forKey: "conv-1")

        // Reload from disk to simulate closing and reopening the app/window
        let reloaded = SessionCacheStore(fileURL: tmp)
        XCTAssertEqual(reloaded.lastSessionId(forWorkspace: "/Users/developer/Projects/sample-app"), "conv-1")
        XCTAssertEqual(reloaded.cachedMessages(conversationId: "conv-1", runId: nil), msgs)
        XCTAssertEqual(reloaded.draft(forKey: "conv-1"), "follow up note")
    }

    func testMergeServerMessagesPreservesInFlightUserPrompt() {
        let server = [
            ChatMessage(id: "s-u1", role: "user", content: "First question", createdAt: "t1", model: ""),
            ChatMessage(id: "s-a1", role: "assistant", content: "First reply", createdAt: "t2", model: "m"),
        ]
        let local = server + [
            ChatMessage(id: "local-u2", role: "user", content: "Just sent this", createdAt: "t3", model: ""),
        ]

        let mergedActive = SessionCacheStore.mergeServerMessages(server: server, local: local, isRunActive: true)
        XCTAssertEqual(mergedActive.count, 3)
        XCTAssertEqual(mergedActive.last?.content, "Just sent this")

        let mergedEmptyServer = SessionCacheStore.mergeServerMessages(server: [], local: local, isRunActive: true)
        XCTAssertEqual(mergedEmptyServer.count, 3)
    }

    func testUploadedAttachmentDecodeAndMessageBackwardsCompat() throws {
        let json = """
        {
          "id": "m-1",
          "role": "user",
          "content": "Check this screenshot",
          "created_at": "2026-12-01T11:40:00Z",
          "model": "",
          "attachments": [
            {
              "id": "abc123",
              "filename": "receipt.png",
              "stored_name": "20261201-abc123-receipt.png",
              "path": "/Users/developer/.config/kepler-bridge/uploads/20261201-abc123-receipt.png",
              "mime_type": "image/png",
              "size_bytes": 124800,
              "kind": "image"
            }
          ]
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(ChatMessage.self, from: json)
        XCTAssertEqual(decoded.attachments?.count, 1)
        XCTAssertEqual(decoded.attachments?.first?.filename, "receipt.png")
        XCTAssertEqual(decoded.attachments?.first?.isImage, true)

        let legacyJSON = """
        {
          "id": "m-0",
          "role": "user",
          "content": "Plain text only",
          "created_at": "2026-12-01T11:30:00Z",
          "model": ""
        }
        """.data(using: .utf8)!
        let legacyDecoded = try JSONDecoder().decode(ChatMessage.self, from: legacyJSON)
        XCTAssertNil(legacyDecoded.attachments)
    }

    func testAttachmentPreparerResizesLargeImage() {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let big = UIGraphicsImageRenderer(size: CGSize(width: 3000, height: 1500), format: format).image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 3000, height: 1500))
        }
        let prepared = AttachmentPreparer.prepareImage(big, suggestedName: "Receipt Photo.heic")
        XCTAssertNotNil(prepared)
        XCTAssertEqual(prepared?.filename, "Receipt Photo.jpg")
        XCTAssertEqual(prepared?.mimeType, "image/jpeg")
        XCTAssertNotNil(prepared?.thumbnailData)
        if let data = prepared?.data, let outImg = UIImage(data: data) {
            XCTAssertLessThanOrEqual(max(outImg.size.width * outImg.scale, outImg.size.height * outImg.scale), 2048.5)
        } else {
            XCTFail("Expected decodable JPEG output")
        }
    }

    func testAttachmentImageCacheStoresAndRetrievesImage() {
        let key = "test-cache-\(UUID().uuidString).png"
        XCTAssertNil(AttachmentImageCache.shared.image(forKey: key))
        let img = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        AttachmentImageCache.shared.store(img, forKey: key, byteCost: 6400)
        let fetched = AttachmentImageCache.shared.image(forKey: key)
        XCTAssertNotNil(fetched)
        XCTAssertEqual(fetched?.size, img.size)
    }
}
