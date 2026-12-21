import Foundation

/// Pure policy: never trust a page-provided path, origin, redirect or URL scheme.
struct GameSecurityPolicy {
    static let scheme = "gamebox"
    static let maxFileBytes = 64 * 1024 * 1024
    static let maxProjectBytes = 256 * 1024 * 1024
    static let maxEntries = 4096
    static let maxDepth = 24

    let gameID: UUID
    var host: String { gameID.uuidString.lowercased() + ".gamebox.invalid" }
    var origin: String { "\(Self.scheme)://\(host)" }

    func url(for components: [String]) throws -> URL {
        guard !components.isEmpty, components.allSatisfy(Self.validComponent) else {
            throw GameBoxError.denied("Invalid project path.")
        }
        var c = URLComponents()
        c.scheme = Self.scheme
        c.host = host
        c.path = "/" + components.joined(separator: "/")
        guard let url = c.url else { throw GameBoxError.denied("Invalid project URL.") }
        return url
    }

    func components(for url: URL) throws -> [String] {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.scheme?.lowercased() == Self.scheme,
              c.host?.lowercased() == host,
              c.user == nil, c.password == nil, c.port == nil,
              c.percentEncodedPath.hasPrefix("/") else {
            throw GameBoxError.denied("Only this game's local origin is allowed.")
        }
        let path = c.percentEncodedPath
        guard path.utf8.count <= 8192 else { throw GameBoxError.denied("Path too long.") }
        if path == "/" { return ["index.html"] }
        let encoded = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard encoded.count <= Self.maxDepth else { throw GameBoxError.denied("Path too deep.") }
        let decoded = try encoded.map { segment -> String in
            guard let value = String(segment).removingPercentEncoding,
                  Self.validComponent(value) else { throw GameBoxError.denied("Invalid path component.") }
            return value
        }
        return decoded
    }

    static func validComponent(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." &&
        !value.contains("/") && !value.contains("\\") &&
        !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    func permitsNavigation(_ url: URL?, mainFrame: Bool) -> Bool {
        guard mainFrame, let url, let parts = try? components(for: url),
              let last = parts.last else { return false }
        return ["html", "htm"].contains((last as NSString).pathExtension.lowercased())
    }

    /// WebKit allowlist: block first; exempt only this project's exact native
    /// custom origin, plus in-memory resources for canvas/media.
    /// The navigation delegate still prohibits top-level blob/data navigation.
    var contentRulesJSON: String {
        // Host consists entirely of fixed ASCII plus UUID text.
        let escapedHost = host.replacingOccurrences(of: ".", with: "\\.")
        let rules: [[String: Any]] = [
            ["trigger": ["url-filter": ".*"], "action": ["type": "block"]],
            ["trigger": ["url-filter": "^gamebox://\(escapedHost)/"], "action": ["type": "ignore-previous-rules"]],
            ["trigger": ["url-filter": "^data:"], "action": ["type": "ignore-previous-rules"]],
            ["trigger": ["url-filter": "^blob:"], "action": ["type": "ignore-previous-rules"]]
        ]
        // All values are constructed above; this encoder cannot receive game data.
        guard let data = try? JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return "" }
        return json
    }

    /// Header is supplied by native code for every response, plus an early
    /// HTML meta policy. No HTTP(S), socket, or filesystem scheme is allowed.
    /// Custom scheme requests still go through the per-game native resolver.
    var contentSecurityPolicy: String {
        [
            "default-src 'none'",
            "script-src 'self' \(origin) 'unsafe-inline' 'wasm-unsafe-eval'",
            "style-src 'self' \(origin) 'unsafe-inline'",
            "img-src 'self' \(origin) data: blob:",
            "media-src 'self' \(origin) data: blob:",
            "font-src 'self' \(origin) data:",
            "connect-src 'self' \(origin)",
            "frame-src 'none'", "child-src 'none'", "worker-src 'none'",
            "object-src 'none'", "base-uri 'none'", "form-action 'none'",
            "manifest-src 'none'", "frame-ancestors 'none'"
        ].joined(separator: "; ")
    }

    /// Use a fresh, trusted standards-mode head before all imported markup.
    /// The HTTP header above is the principal CSP boundary. HTML is UTF-8 only.
    func protectedHTML(_ data: Data) throws -> Data {
        guard var source = String(data: data, encoding: .utf8) else {
            throw GameBoxError.denied("HTML must be UTF-8.")
        }
        if source.hasPrefix("\u{FEFF}") { source.removeFirst() }
        // Remove the common original doctype; the document below supplies one.
        if let range = source.range(of: #"^\s*<!doctype\s+html\s*>"#, options: [.regularExpression, .caseInsensitive]) {
            source.removeSubrange(range)
        }
        let metaPolicy = contentSecurityPolicy.replacingOccurrences(of: "; frame-ancestors 'none'", with: "")
        let meta = "<!doctype html><meta charset=\"utf-8\"><meta http-equiv=\"Content-Security-Policy\" content=\"\(metaPolicy)\"><meta http-equiv=\"x-dns-prefetch-control\" content=\"off\"><meta name=\"referrer\" content=\"no-referrer\">"
        return Data((meta + source).utf8)
    }

    /// Resolve each component under the copied game root. Never follow symlinks,
    /// regardless of what URL normalization or the original importer did.
    func resolve(_ url: URL, in root: URL, fm: FileManager = .default) throws -> URL {
        let parts = try components(for: url)
        guard (try fm.attributesOfItem(atPath: root.path))[.type] as? FileAttributeType == .typeDirectory else {
            throw GameBoxError.denied("Project root must be a real directory.")
        }
        let base = root.standardizedFileURL.resolvingSymlinksInPath()
        var candidate = base
        for part in parts {
            candidate.appendPathComponent(part)
            let attributes = try fm.attributesOfItem(atPath: candidate.path)
            guard attributes[.type] as? FileAttributeType != .typeSymbolicLink else {
                throw GameBoxError.denied("Symbolic links are not allowed.")
            }
        }
        let canonical = candidate.standardizedFileURL.resolvingSymlinksInPath()
        guard canonical.path.hasPrefix(base.path + "/"),
              let attributes = try? fm.attributesOfItem(atPath: canonical.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber,
              size.int64Value >= 0, size.int64Value <= Int64(Self.maxFileBytes) else {
            throw GameBoxError.denied("Resource outside the project or too large.")
        }
        return canonical
    }
}

enum GameBoxError: LocalizedError {
    case denied(String)
    case missingEntry
    case invalidFolder
    case securitySetup(String)
    var errorDescription: String? {
        switch self {
        case .denied(let text): return text
        case .missingEntry: return "A project folder must contain index.html or index.htm at its top level."
        case .invalidFolder: return "Choose an HTML file or a folder containing an HTML project."
        case .securitySetup(let text): return "Game not opened: security setup failed. \(text)"
        }
    }
}

/// Parses only a single bounded byte range. Multi-range requests are rejected.
enum ByteRange {
    static func parse(_ header: String, length: Int) -> Range<Int>? {
        guard length > 0, header.hasPrefix("bytes="), !header.contains(",") else { return nil }
        let pair = header.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard pair.count == 2 else { return nil }
        if pair[0].isEmpty {
            guard let suffix = Int(pair[1]), suffix > 0 else { return nil }
            return max(0, length - min(suffix, length))..<length
        }
        guard let start = Int(pair[0]), start >= 0, start < length else { return nil }
        if pair[1].isEmpty { return start..<length }
        guard let end = Int(pair[1]), end >= start else { return nil }
        return start..<(min(end, length - 1) + 1)
    }
}
