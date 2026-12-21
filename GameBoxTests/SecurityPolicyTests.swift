import XCTest
@testable import GameBox

final class SecurityPolicyTests: XCTestCase {
    let id = UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!
    var policy: GameSecurityPolicy { GameSecurityPolicy(gameID: id) }

    func testLocalURLRoundTrip() throws {
        let parts = ["assets", "map 1#2.json"]
        XCTAssertEqual(try policy.components(for: policy.url(for: parts)), parts)
    }

    func testOnlyExactOrigin() {
        for raw in [
            "https://example.com/index.html",
            "http://127.0.0.1/index.html",
            "file:///etc/passwd",
            "gamebox://another.gamebox.invalid/index.html",
            "gamebox://\(policy.host).example.com/index.html",
            "gamebox://user@\(policy.host)/index.html",
            "gamebox://\(policy.host):443/index.html",
            "data:text/html,hello",
            "javascript:alert(1)"
        ] {
            let url = URL(string: raw)!
            XCTAssertThrowsError(try policy.components(for: url), raw)
            XCTAssertFalse(policy.permitsNavigation(url, mainFrame: true), raw)
        }
    }

    func testRejectPathComponents() {
        for component in ["", ".", "..", "a/b", "a\\b", "a\n", "a\0"] {
            XCTAssertThrowsError(try policy.url(for: [component]))
        }
        for path in ["/%2e%2e/private.txt", "/a%2fb", "/a%5cb", "/a/%00", "/a//b"] {
            let url = URL(string: policy.origin + path)!
            // The path is either rejected or already normalized by Foundation.
            if let parts = try? policy.components(for: url) {
                XCTAssertTrue(parts.allSatisfy(GameSecurityPolicy.validComponent))
                XCTAssertFalse(parts.contains(".."))
            }
        }
    }

    func testNavigationOnlyMainFrameHTML() throws {
        let html = try policy.url(for: ["index.html"])
        let image = try policy.url(for: ["image.png"])
        XCTAssertTrue(policy.permitsNavigation(html, mainFrame: true))
        XCTAssertFalse(policy.permitsNavigation(html, mainFrame: false))
        XCTAssertFalse(policy.permitsNavigation(image, mainFrame: true))
        XCTAssertFalse(policy.permitsNavigation(nil, mainFrame: true))
    }

    func testRuleAllowlist() throws {
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(policy.contentRulesJSON.utf8)) as? [[String: Any]])
        XCTAssertEqual((rules[0]["action"] as? [String: String])?["type"], "block")
        XCTAssertEqual((rules[0]["trigger"] as? [String: String])?["url-filter"], ".*")
        let regex = try XCTUnwrap((rules[1]["trigger"] as? [String: String])?["url-filter"])
        XCTAssertNotNil((policy.origin + "/index.html").range(of: regex, options: .regularExpression))
        XCTAssertNil(("https://" + policy.host + "/index.html").range(of: regex, options: .regularExpression))
        XCTAssertNil(("gamebox://" + policy.host + ".external/index.html").range(of: regex, options: .regularExpression))
    }

    func testInjectedPolicyBeforeUserMarkup() throws {
        let html = "<!doctype html><script>window.started=true;</script>"
        let result = try XCTUnwrap(String(data: policy.protectedHTML(Data(html.utf8)), encoding: .utf8))
        XCTAssertTrue(result.hasPrefix("<!doctype html><meta"))
        XCTAssertLessThan(result.range(of: "Content-Security-Policy")!.lowerBound, result.range(of: "<script>")!.lowerBound)
        XCTAssertTrue(policy.contentSecurityPolicy.contains("default-src 'none'"))
        XCTAssertTrue(policy.contentSecurityPolicy.contains("frame-src 'none'"))
        XCTAssertTrue(policy.contentSecurityPolicy.contains("worker-src 'none'"))
        XCTAssertThrowsError(try policy.protectedHTML(Data([0xff, 0xff])))
    }

    func testResolverCannotFollowSymbolicLinks() throws {
        let fm = FileManager.default, parent = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = parent.appendingPathComponent("root")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: parent) }
        let secret = parent.appendingPathComponent("secret.txt")
        try Data("secret".utf8).write(to: secret)
        let inside = root.appendingPathComponent("index.html")
        try Data("<p>test</p>".utf8).write(to: inside)
        XCTAssertEqual(try policy.resolve(policy.url(for: ["index.html"]), in: root).lastPathComponent, "index.html")
        try fm.createSymbolicLink(at: root.appendingPathComponent("alias"), withDestinationURL: secret)
        XCTAssertThrowsError(try policy.resolve(policy.url(for: ["alias"]), in: root))
        XCTAssertThrowsError(try policy.resolve(policy.url(for: ["missing"]), in: root))
    }

    func testByteRanges() {
        XCTAssertEqual(ByteRange.parse("bytes=2-4", length: 10), 2..<5)
        XCTAssertEqual(ByteRange.parse("bytes=8-", length: 10), 8..<10)
        XCTAssertEqual(ByteRange.parse("bytes=-3", length: 10), 7..<10)
        XCTAssertEqual(ByteRange.parse("bytes=1-100", length: 10), 1..<10)
        XCTAssertNil(ByteRange.parse("bytes=10-", length: 10))
        XCTAssertNil(ByteRange.parse("bytes=1-2,5-6", length: 10))
        XCTAssertNil(ByteRange.parse("bytes=4-1", length: 10))
    }
}
