import XCTest
import WebKit
@testable import GameBox

final class RuntimeIntegrationTests: XCTestCase {
    @MainActor
    func testWebKitCompilesNativeRules() async throws {
        let policy = GameSecurityPolicy(gameID: UUID())
        let identifier = "GameBox-tests-" + UUID().uuidString
        let rules = try await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: policy.contentRulesJSON)
        XCTAssertNotNil(rules, "An invalid native policy must not launch a game.")
        WKContentRuleListStore.default().removeContentRuleList(forIdentifier: identifier) { _ in }
    }

    /// Local-only smoke test. Does not claim to prove network isolation.
    @MainActor
    func testProtectedLocalPageLaunches() async throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try Data("<!doctype html><title>Local smoke test</title><script>window.localSmoke=42;</script>".utf8)
            .write(to: root.appendingPathComponent("index.html"))
        let project = GameProject(id: UUID(), title: "Smoke", entry: ["index.html"], imported: Date())
        let session = GameSession(project: project, root: root)
        defer { session.stop() }
        await session.start()
        let deadline = Date().addingTimeInterval(15)
        while !session.ready && session.failure == nil && Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertNil(session.failure, session.failure ?? "")
        XCTAssertTrue(session.ready, "Local runtime never became ready")
        let view = try XCTUnwrap(session.webView)
        let result = try await view.evaluateJavaScript("window.localSmoke")
        XCTAssertEqual(result as? Int, 42)
        let rtc = try await view.evaluateJavaScript("typeof RTCPeerConnection")
        XCTAssertEqual(rtc as? String, "undefined")
    }
}
