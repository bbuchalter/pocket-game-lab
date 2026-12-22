import Foundation
import WebKit
import UniformTypeIdentifiers

/// This handler has no network client, no bridge to a network client, and no
/// access to any other project. Its only successful response is copied bytes.
@MainActor
final class LocalSchemeHandler: NSObject, WKURLSchemeHandler {
    let policy: GameSecurityPolicy
    let root: URL
    let preflightURL: URL
    private var gameResourcesActive = false
    private var revoked = false

    init(policy: GameSecurityPolicy, root: URL, preflightURL: URL) {
        self.policy = policy
        self.root = root
        self.preflightURL = preflightURL
    }

    func activateGameResources() { if !revoked { gameResourcesActive = true } }
    func revoke() { revoked = true; gameResourcesActive = false }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        do {
            guard !revoked else { throw GameBoxError.denied("Local session closed.") }
            let request = urlSchemeTask.request
            guard let url = request.url, ["GET", "HEAD"].contains(request.httpMethod ?? "GET") else {
                throw GameBoxError.denied("Only local GET and HEAD requests are allowed.")
            }
            let ext: String
            var body: Data
            if !gameResourcesActive {
                guard url == preflightURL else { throw GameBoxError.denied("Game resources locked until startup completes.") }
                ext = "html"
                body = Data("<!doctype html><title>Pocket Game Lab startup</title><script>window.__gameBoxPreflightRan=true;</script><p>Checking local runtime…</p>".utf8)
            } else {
                guard url != preflightURL else { throw GameBoxError.denied("Startup resource is closed.") }
                let file = try policy.resolve(url, in: root)
                ext = file.pathExtension.lowercased()
                body = try Data(contentsOf: file, options: .mappedIfSafe)
            }
            let mime = Self.mimeType(ext)
            guard body.count <= GameSecurityPolicy.maxFileBytes else {
                throw GameBoxError.denied("Resource exceeds size limit.")
            }
            let isHTML = ["html", "htm"].contains(ext)
            if isHTML { body = try policy.protectedHTML(body) }

            var status = 200
            var headers: [String: String] = [
                "Content-Type": isHTML ? "text/html; charset=utf-8" : mime,
                "Content-Security-Policy": policy.contentSecurityPolicy,
                "X-Content-Type-Options": "nosniff",
                "X-DNS-Prefetch-Control": "off",
                "Referrer-Policy": "no-referrer",
                "Permissions-Policy": "camera=(), microphone=(), geolocation=(), payment=(), usb=()",
                "Cache-Control": "no-store"
            ]
            if !isHTML {
                headers["Accept-Ranges"] = "bytes"
                if let range = request.value(forHTTPHeaderField: "Range") {
                    if let slice = ByteRange.parse(range, length: body.count) {
                        let size = body.count
                        headers["Content-Range"] = "bytes \(slice.lowerBound)-\(slice.upperBound - 1)/\(size)"
                        body = body.subdata(in: slice)
                        status = 206
                    } else {
                        headers["Content-Range"] = "bytes */\(body.count)"
                        body = Data()
                        status = 416
                    }
                }
            }
            headers["Content-Length"] = String(body.count)
            guard let response = HTTPURLResponse(url: url, statusCode: status,
                                                 httpVersion: "HTTP/1.1", headerFields: headers) else {
                throw GameBoxError.denied("Could not create local response.")
            }
            // Synchronous, serialized callbacks on the main actor: no delayed
            // task completion after WebKit's stop() cancellation.
            urlSchemeTask.didReceive(response)
            if request.httpMethod != "HEAD", !body.isEmpty { urlSchemeTask.didReceive(body) }
            urlSchemeTask.didFinish()
        } catch {
            urlSchemeTask.didFailWithError(error)
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        // No outstanding asynchronous work or outgoing network operation.
    }

    static func mimeType(_ ext: String) -> String {
        switch ext {
        case "html", "htm": return "text/html"
        case "js", "mjs": return "text/javascript"
        case "css": return "text/css"
        case "json", "map": return "application/json"
        case "wasm": return "application/wasm"
        case "svg": return "image/svg+xml"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "mp3": return "audio/mpeg"
        case "ogg": return "audio/ogg"
        case "wav": return "audio/wav"
        case "m4a": return "audio/mp4"
        case "mp4": return "video/mp4"
        case "webm": return "video/webm"
        default: return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        }
    }
}
