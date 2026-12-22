import XCTest
import Network
import Security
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
    func testNearbyRejectsInvalidCodeAndDisconnectedSend() async {
        let nearby = NearbyGame()
        nearby.join(code: "192.168.1.10:8080")
        XCTAssertEqual(nearby.state, .failed)
        XCTAssertFalse(nearby.send("gameplay"))
        nearby.stop()
        XCTAssertEqual(nearby.state, .idle)
    }

    @MainActor
    func testNearbyTLSConnectionOnLoopback() async throws {
        let code = UUID().uuidString
        let serverParameters = try XCTUnwrap(NearbyGame.parameters(code: code))
        let clientParameters = try XCTUnwrap(NearbyGame.parameters(code: code))
        // Exercise TLS and framing independently of Wi-Fi and Bonjour discovery.
        serverParameters.requiredInterfaceType = .loopback
        clientParameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: serverParameters)
        let listening = expectation(description: "Test listener ready")
        listener.stateUpdateHandler = { state in
            if case .ready = state { listening.fulfill() }
        }
        let received = expectation(description: "Authenticated gameplay message received")
        listener.newConnectionHandler = { server in
            server.start(queue: .main)
            NearbyGame.read(from: server) { message in
                XCTAssertEqual(message, "ready")
                server.cancel()
                received.fulfill()
            }
        }
        listener.start(queue: .main)
        defer { listener.cancel() }
        await fulfillment(of: [listening], timeout: 5)
        let port = try XCTUnwrap(listener.port)
        let client = NWConnection(host: "127.0.0.1", port: port, using: clientParameters)
        defer { client.cancel() }
        client.stateUpdateHandler = { [weak client] state in
            guard case .ready = state, let client else { return }
            let tls = client.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata
            XCTAssertEqual(tls.map {
                sec_protocol_metadata_get_negotiated_tls_ciphersuite($0.securityProtocolMetadata).rawValue
            }, TLS_PSK_WITH_AES_128_GCM_SHA256)
            client.send(content: NearbyGame.frame("ready"),
                        completion: .contentProcessed { XCTAssertNil($0) })
        }
        client.start(queue: .main)
        await fulfillment(of: [received], timeout: 5)
    }
}
