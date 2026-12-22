import XCTest
import Network
import Testing
import WebKit
@testable import GameBox

final class RuntimeIntegrationTests: XCTestCase {
    @MainActor
    func testWebKitCompilesNativeRules() async throws {
        let policy = GameSecurityPolicy(gameID: UUID())
        let identifier = "GameBox-tests-" + UUID().uuidString
        let rules = try await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: policy.contentRulesJSON)
        XCTAssertNotNil(rules, "An invalid native policy must not launch a game.")
        try await WKContentRuleListStore.default().removeContentRuleList(forIdentifier: identifier)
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
        let nearby = try await view.evaluateJavaScript("""
            const nearby = window.pocketGameLabNearby;
            nearby.send("ignore this while disconnected");
            nearby.version === 1 && Object.isFrozen(nearby) &&
                Object.keys(nearby).sort().join(",") === "send,version";
            """)
        XCTAssertEqual(nearby as? Bool, true)
        XCTAssertEqual(session.nearby.state, .idle)
    }

    @MainActor
    func testNearbyRejectsDirectAddressesAndDisconnectedSend() async {
        let nearby = NearbyGame()
        XCTAssertNil(NearbyGame.Host(endpoint: .hostPort(host: "192.168.1.10", port: 8080)))
        nearby.approve()
        XCTAssertEqual(nearby.state, .idle)
        XCTAssertFalse(nearby.send("gameplay"))
        nearby.stop()
        XCTAssertEqual(nearby.state, .idle)
    }

    @MainActor
    func testNearbyHostKeepsOriginalCodeAndDeadlineAcrossBackgrounding() async {
        let nearby = NearbyGame()
        defer { nearby.stop() }
        nearby.host()
        let originalState = nearby.state
        let originalDeadline = nearby.hostingExpiresAt
        guard case .hosting = originalState else {
            return XCTFail("Expected a pending host session")
        }
        XCTAssertNotNil(originalDeadline)
        nearby.enterBackground()
        XCTAssertEqual(nearby.state, originalState)
        nearby.becomeActive()
        XCTAssertEqual(nearby.state, originalState)
        XCTAssertEqual(nearby.hostingExpiresAt, originalDeadline)

        nearby.enterBackground()
        nearby.stop()
        nearby.becomeActive()
        XCTAssertEqual(nearby.state, .idle)
        XCTAssertNil(nearby.hostingExpiresAt)
    }

}

@MainActor
struct NearbyApprovalTests {
    @Test
    func gameplayRequiresBothPlayersToApprove() async throws {
        let id = UUID().uuidString.lowercased()
        let serverParameters = try #require(NearbyGame.parameters(serviceID: id))
        let clientParameters = try #require(NearbyGame.parameters(serviceID: id))
        // Exercise verification and gameplay framing independently of Bonjour.
        serverParameters.requiredInterfaceType = .loopback
        clientParameters.requiredInterfaceType = .loopback

        let host = NearbyGame()
        let guest = NearbyGame()
        var received: String?
        host.onMessage = { received = $0 }
        let listener = try NWListener(using: serverParameters)
        listener.newConnectionHandler = { candidate in
            MainActor.assumeIsolated { host.connect(candidate, role: "host") }
        }
        listener.start(queue: .main)
        defer {
            listener.cancel()
            host.stop()
            guest.stop()
        }

        try await waitUntil { (listener.port?.rawValue ?? 0) != 0 }
        let port = try #require(listener.port)
        guest.connect(NWConnection(host: "127.0.0.1", port: port, using: clientParameters), role: "join")
        try await waitUntil {
            guard case .verifying = host.state, case .verifying = guest.state else { return false }
            return true
        }
        #expect(host.state == guest.state)
        #expect(!host.send("too early"))
        #expect(!guest.send("too early"))

        guest.approve()
        #expect(guest.state == .awaitingApproval)
        #expect(!guest.send("still too early"))
        host.approve()

        try await waitUntil { host.state == .connected && guest.state == .connected }
        #expect(guest.send("ready"))
        try await waitUntil { received != nil }
        #expect(received == "ready")
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(condition())
    }
}
