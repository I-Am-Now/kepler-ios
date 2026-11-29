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
          "host": "My-Mac",
          "home_dir": "/Users/example",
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
        data: {"seq":1,"run_id":"r-1","conversation_id":"","activity":"Starting on Mac Studio..."}

        : keepalive

        event: init
        data: {"seq":2,"conversation_id":"conv-42","model":"Gemini 4 Neon (High)","cwd":"/Users/example"}

        event: activity
        data: {"seq":3,"conversation_id":"conv-42","activity":"Reading ChatView.swift","step":{"index":1,"kind":"tool","label":"Reading ChatView.swift","state":"ACTIVE","duration_seconds":null}}

        event: delta
        data: {"seq":4,"conversation_id":"conv-42","text":"Hello "}

        event: delta
        data: {"seq":5,"conversation_id":"conv-42","text":"Developer!"}

        event: result
        data: {"seq":6,"conversation_id":"conv-42","response":"Hello Developer!","duration_seconds":0.8}

        event: done
        data: {"seq":7,"conversation_id":"conv-42","status":"completed"}

        """

        var parser = SSEFrameParser()
        var events = parser.feed(stream.utf8)
        events.append(contentsOf: parser.finish())

        XCTAssertEqual(events.count, 7)
        XCTAssertEqual(events[0], .run(seq: 1, runId: "r-1", conversationId: "", activity: "Starting on Mac Studio..."))
        XCTAssertEqual(events[1], .initialized(seq: 2, conversationId: "conv-42", model: "Gemini 4 Neon (High)", cwd: "/Users/example"))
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
        XCTAssertEqual(events[4], .delta(seq: 5, text: "Developer!", conversationId: "conv-42"))
        XCTAssertEqual(events[5], .result(seq: 6, conversationId: "conv-42", response: "Hello Developer!", durationSeconds: 0.8))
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
}
