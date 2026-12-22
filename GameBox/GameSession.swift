import Foundation
import SwiftUI
import UIKit
import WebKit
import Network
import CryptoKit
import Security

@MainActor
final class GameSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    @Published private(set) var webView: WKWebView?
    @Published private(set) var status = "Preparing security controls…"
    @Published private(set) var failure: String?
    @Published private(set) var logs: [String] = []
    @Published private(set) var blockedNavigations = 0
    @Published private(set) var ready = false

    let nearby = NearbyGame()
    private var lastNearbySend = -Double.infinity
    private var deliveringNearbyMessage = false

    let policy: GameSecurityPolicy
    let project: GameProject
    let root: URL
    private let proxy = DenyProxy()
    private var closed = false
    private var starting = false
    private var preflightURL: URL?
    private var entryURL: URL?
    private var handler: LocalSchemeHandler?
    private var preflightPassed = false

    init(project: GameProject, root: URL) {
        self.project = project
        self.root = root
        self.policy = GameSecurityPolicy(gameID: project.id)
        super.init()
        nearby.onConnectionChanged = { [weak self] role in
            self?.deliverNearbyEvent("pglnearbyconnection", detail: role.map { $0 as Any } ?? NSNull())
        }
        nearby.onMessage = { [weak self] message in
            self?.deliverNearbyEvent("pglnearbymessage", detail: message)
        }
    }

    func start() async {
        guard !starting, !closed else { return }
        starting = true
        do {
            // Verify expected app-bound configuration instead of silently
            // running an unrestricted build after an Info.plist change.
            guard let domains = Bundle.main.object(forInfoDictionaryKey: "WKAppBoundDomains") as? [String],
                  Set(domains) == Set(["gamebox:", "gamebox.invalid"]) else {
                throw GameBoxError.securitySetup("Missing expected App-Bound Domains configuration.")
            }
            let entry = try policy.url(for: project.entry)
            _ = try policy.resolve(entry, in: root)
            let json = policy.contentRulesJSON
            guard !json.isEmpty,
                  let rules = try await WKContentRuleListStore.default().compileContentRuleList(
                    forIdentifier: "GameBox-v1-" + project.id.uuidString,
                    encodedContentRuleList: json) else {
                throw GameBoxError.securitySetup("Content rule compilation returned no rule list.")
            }
            guard !closed, !Task.isCancelled else { return }
            status = "Starting loopback deny proxy…"
            proxy.start(onReady: { [weak self] config in
                self?.constructWebView(rules: rules, proxyConfig: config, entry: entry)
            }, onFailure: { [weak self] error in
                self?.failClosed(error.localizedDescription)
            })
        } catch {
            failClosed(error.localizedDescription)
        }
    }

    private func constructWebView(rules: WKContentRuleList, proxyConfig: ProxyConfiguration, entry: URL) {
        guard !closed, failure == nil else { return }
        let configuration = WKWebViewConfiguration()
        configuration.limitsNavigationsToAppBoundDomains = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.dataDetectorTypes = []
        let store = WKWebsiteDataStore(forIdentifier: project.id)
        store.proxyConfigurations = [proxyConfig]
        guard store.proxyConfigurations.count == 1,
              store.proxyConfigurations.first?.allowFailover == false else {
            failClosed("WebKit did not retain the mandatory proxy configuration.")
            return
        }
        configuration.websiteDataStore = store

        let content = WKUserContentController()
        content.add(rules)
        // Read-only native log sink; no capability to browse, read files, or
        // invoke native APIs through user-supplied messages.
        content.add(WeakLogHandler(session: self), name: "gameboxLog")
        content.addUserScript(WKUserScript(source: Self.hardeningScript,
                                           injectionTime: .atDocumentStart,
                                           forMainFrameOnly: false,
                                           in: .page))
        content.add(NearbyMessageHandler(session: self), name: "gameboxNearby")
        content.addUserScript(WKUserScript(source: Self.nearbyScript,
                                           injectionTime: .atDocumentStart,
                                           forMainFrameOnly: true))
        configuration.userContentController = content
        guard let preflight = try? policy.url(for: ["__gamebox_startup_\(UUID().uuidString).html"]) else {
            failClosed("Could not create the trusted startup URL."); return
        }
        let localHandler = LocalSchemeHandler(policy: policy, root: root, preflightURL: preflight)
        handler = localHandler
        self.preflightURL = preflight
        entryURL = entry
        configuration.setURLSchemeHandler(localHandler, forURLScheme: GameSecurityPolicy.scheme)
        let view = LockedWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsLinkPreview = false
        view.allowsBackForwardNavigationGestures = false
        view.isInspectable = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        webView = view
        status = "Checking trusted local startup…"
        // No imported page is loaded until the trusted preflight succeeds.
        view.load(URLRequest(url: preflight, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15))
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, !self.closed, !self.preflightPassed else { return }
            self.failClosed("Trusted startup did not complete within 15 seconds.")
        }
    }

    func reload() {
        guard !closed, failure == nil, preflightPassed, ready, let webView else { return }
        nearby.stop()
        ready = false
        webView.reload()
    }

    func stop() {
        closed = true
        nearby.stop()
        ready = false
        handler?.revoke()
        webView?.stopLoading()
        webView = nil
        proxy.stop()
    }

    private func failClosed(_ reason: String) {
        guard !closed else { return }
        failure = reason
        status = "Game closed for security"
        appendLog("SECURITY: " + reason)
        stop()
    }

    func appendLog(_ line: String) {
        logs.append(String(line.prefix(900)))
        if logs.count > 100 { logs.removeFirst(logs.count - 100) }
    }

    private func denyNavigation() {
        blockedNavigations += 1
        appendLog("Blocked external, subframe, download or new-window navigation.")
    }

    fileprivate func sendNearby(_ message: WKScriptMessage) {
        guard ready, preflightPassed, !closed, message.webView === webView,
              message.frameInfo.isMainFrame,
              policy.permitsNavigation(message.frameInfo.request.url, mainFrame: true),
              let payload = message.body as? String else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastNearbySend >= 1.0 / 90 else { return }
        lastNearbySend = now
        _ = nearby.send(payload)
    }

    private func deliverNearbyEvent(_ event: String, detail: Any) {
        guard ready, !closed, let webView else { return }
        let gameplay = event == "pglnearbymessage"
        guard !gameplay || !deliveringNearbyMessage else { return }
        if gameplay { deliveringNearbyMessage = true }
        webView.callAsyncJavaScript(
            "window.dispatchEvent(new CustomEvent(event, {detail}));",
            arguments: ["event": event, "detail": detail], in: nil, in: .page
        ) { [weak self] _ in
            if gameplay { self?.deliveringNearbyMessage = false }
        }
    }

    private static let nearbyScript = """
    Object.defineProperty(window, 'pocketGameLabNearby', {value: Object.freeze({
      version: 1,
      send(payload) {
        if (typeof payload !== 'string' || payload.length > 4096) return;
        window.webkit.messageHandlers.gameboxNearby.postMessage(payload);
      }
    })});
    """

    // MARK: Navigation boundary

    private func permits(_ url: URL?, mainFrame: Bool) -> Bool {
        guard policy.permitsNavigation(url, mainFrame: mainFrame), let url else { return false }
        return preflightPassed ? url != preflightURL : url == preflightURL
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard !closed, !navigationAction.shouldPerformDownload,
              permits(navigationAction.request.url,
                                       mainFrame: navigationAction.targetFrame?.isMainFrame == true),
              (navigationAction.request.httpMethod ?? "GET") == "GET" else {
            denyNavigation()
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard !closed, navigationResponse.canShowMIMEType,
              navigationResponse.response.mimeType?.lowercased() == "text/html",
              permits(navigationResponse.response.url, mainFrame: navigationResponse.isForMainFrame) else {
            denyNavigation()
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        nearby.stop()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !closed else { return }
        // Evaluate a trusted startup document before unlocking imported resources.
        // Subsequent document checks are supplemental, not proof of isolation.
        if !preflightPassed {
            let test = "window.__gameBoxHardening === true && window.__gameBoxPreflightRan === true && typeof RTCPeerConnection === 'undefined' && typeof Worker === 'undefined' && typeof window.open === 'undefined'"
            webView.evaluateJavaScript(test) { [weak self, weak webView] result, error in
                Task { @MainActor in
                    guard let self, let webView, !self.closed, !self.preflightPassed else { return }
                    guard error == nil, result as? Bool == true,
                          let entry = self.entryURL, let handler = self.handler else {
                        self.failClosed("Trusted startup check failed; imported game was not opened."); return
                    }
                    self.preflightPassed = true
                    handler.activateGameResources()
                    self.status = "Loading local game…"
                    self.appendLog("Trusted startup passed; local game resource resolver unlocked.")
                    webView.load(URLRequest(url: entry, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15))
                }
            }
        } else {
            webView.evaluateJavaScript("window.__gameBoxHardening === true") { [weak self] result, error in
                Task { @MainActor in
                    guard let self, !self.closed else { return }
                    if let error { self.failClosed("Document-start check failed: " + error.localizedDescription); return }
                    guard result as? Bool == true else {
                        self.failClosed("Document-start hardening did not report success."); return
                    }
                    self.status = "Local runtime active · validation required"
                    self.ready = true
                }
            }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard !closed, (error as NSError).code != NSURLErrorCancelled else { return }
        if !ready { failClosed("Local page did not load: " + error.localizedDescription) }
        else { appendLog("Navigation failed: " + error.localizedDescription) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard !closed, (error as NSError).code != NSURLErrorCancelled else { return }
        failClosed("WebKit load failed: " + error.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        failClosed("Web content process terminated. Reopen the game from the library.")
    }

    // MARK: No embedded browsing surfaces or device permissions

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        denyNavigation()
        return nil
    }

    func webView(_ webView: WKWebView, contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
                 completionHandler: @escaping (UIContextMenuConfiguration?) -> Void) {
        completionHandler(nil)
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    func webView(_ webView: WKWebView, requestDeviceOrientationAndMotionPermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    // MARK: Supplemental page-world hardening (not the security boundary)

    // CSP disallows child frames and workers. Removing real-time communication
    // APIs at document start narrows exposure to protocols not fully covered
    // by ordinary HTTP proxying. Never treat this JS patch as OS-level isolation.
    private static let hardeningScript = #"""
    (() => {
      const sink = window.webkit?.messageHandlers?.gameboxLog;
      const send = (level, args) => {
        try {
          const text = args.map(v => {
            if (typeof v === 'string') return v.slice(0, 500);
            try { return String(v).slice(0, 500); } catch (_) { return '[unprintable]'; }
          }).join(' ').slice(0, 800);
          sink?.postMessage({level, text});
        } catch (_) {}
      };
      let ok = true;
      const deny = (obj, key) => {
        if (!obj) return;
        try {
          if (key in obj) {
            Object.defineProperty(obj, key, {value: undefined, configurable: false, writable: false});
            if (obj[key] !== undefined) ok = false;
          }
        } catch (_) { ok = false; }
      };
      ['RTCPeerConnection','webkitRTCPeerConnection','mozRTCPeerConnection',
       'RTCIceGatherer','WebTransport','Worker','SharedWorker'].forEach(key => deny(window,key));
      ['geolocation','mediaDevices','getUserMedia','webkitGetUserMedia',
       'usb','serial','bluetooth','serviceWorker','presentation'].forEach(key => deny(navigator,key));
      deny(window,'open');
      for (const name of ['log','info','warn','error','debug']) {
        try {
          const original = console[name].bind(console);
          console[name] = (...args) => { send(name,args); original(...args); };
        } catch (_) {}
      }
      window.addEventListener('error', e => send('error',[e.message || 'Resource error']));
      window.addEventListener('unhandledrejection', e => send('error',['Unhandled rejection',e.reason]));
      window.addEventListener('securitypolicyviolation', e =>
        send('CSP',[e.violatedDirective,e.blockedURI || '(empty)']));
      try {
        Object.defineProperty(window,'__gameBoxHardening',{value:ok,configurable:false,writable:false});
      } catch (_) { ok = false; }
      send('runtime',[ok?'Document-start restrictions installed':'Document-start restriction failed']);
    })();
    """#
}

@MainActor
private final class WeakLogHandler: NSObject, WKScriptMessageHandler {
    weak var session: GameSession?
    private var intervalStart = Date.distantPast
    private var count = 0

    init(session: GameSession) { self.session = session }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let session, message.name == "gameboxLog", message.frameInfo.isMainFrame,
              session.policy.permitsNavigation(message.frameInfo.request.url, mainFrame: true),
              let body = message.body as? [String: Any],
              let text = body["text"] as? String,
              let level = body["level"] as? String,
              ["log", "info", "warn", "error", "debug", "CSP", "runtime"].contains(level)
        else { return }
        let now = Date()
        if now.timeIntervalSince(intervalStart) > 1 { intervalStart = now; count = 0 }
        guard count < 25 else { return }
        count += 1
        session.appendLog("[\(level)] \(String(text.prefix(800)))")
    }
}

/// Prevent system lookup/search/share actions from being exposed by the
/// WebView's text-selection menu. The native console provides its own copy.
private final class LockedWebView: WKWebView {
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        let allowed = ["copy:", "select:", "selectAll:", "cut:", "paste:"]
        return allowed.contains(NSStringFromSelector(action)) && super.canPerformAction(action, withSender: sender)
    }
}

@MainActor
private final class NearbyMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var session: GameSession?

    init(session: GameSession) { self.session = session }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        session?.sendNearby(message)
    }
}

/// Pairing and transport are controlled by the native player. The page only
/// supplies bounded UTF-8 messages after a peer authenticates.
@MainActor
final class NearbyGame: ObservableObject {
    static let serviceType = "_pgl-play._tcp"
    nonisolated static let maximumBytes = 4096

    enum State: Equatable {
        case idle, hosting(String), joining, connected, failed
    }

    @Published private(set) var state: State = .idle
    var onMessage: ((String) -> Void)?
    var onConnectionChanged: ((String?) -> Void)?

    private var listener: NWListener?
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var generation = UUID()
    private var sending = false

    func host() {
        stop()
        let pairing = UUID().uuidString.lowercased()
        guard let parameters = Self.parameters(code: pairing),
              let listener = try? NWListener(using: parameters) else {
            state = .failed
            return
        }
        self.listener = listener
        let generation = generation
        listener.service = NWListener.Service(name: Self.serviceName(pairing), type: Self.serviceType)
        listener.newConnectionHandler = { [weak self] candidate in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation, self.connection == nil else {
                    candidate.cancel()
                    return
                }
                self.connect(candidate, role: "host")
            }
        }
        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                if case .failed = state { self.stop(failed: true) }
            }
        }
        state = .hosting(pairing)
        listener.start(queue: .main)
        scheduleTimeout(generation: generation, seconds: 120)
    }

    func join(code: String) {
        stop()
        guard let uuid = UUID(uuidString: code.trimmingCharacters(in: .whitespacesAndNewlines)),
              let parameters = Self.parameters(code: uuid.uuidString.lowercased()) else {
            state = .failed
            return
        }
        let name = Self.serviceName(uuid.uuidString.lowercased())
        let discovery = NWParameters()
        discovery.requiredInterfaceType = .wifi
        let browser = NWBrowser(for: .bonjour(type: Self.serviceType, domain: "local."), using: discovery)
        self.browser = browser
        let generation = generation
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation, self.connection == nil,
                      let result = results.first(where: { result in
                          guard case let .service(service, _, _, _) = result.endpoint else { return false }
                          return service == name
                      }) else { return }
                self.connect(NWConnection(to: result.endpoint, using: parameters), role: "join")
            }
        }
        browser.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                if case .failed = state { self.stop(failed: true) }
            }
        }
        state = .joining
        browser.start(queue: .main)
        scheduleTimeout(generation: generation, seconds: 30)
    }

    func stop(failed: Bool = false) {
        let wasConnected = state == .connected
        generation = UUID()
        browser?.cancel()
        browser = nil
        listener?.cancel()
        listener = nil
        connection?.cancel()
        connection = nil
        sending = false
        state = failed ? .failed : .idle
        if wasConnected { onConnectionChanged?(nil) }
    }

    func send(_ message: String) -> Bool {
        guard state == .connected, !sending, let connection,
              message.utf8.count <= Self.maximumBytes else { return false }
        sending = true
        let generation = generation
        connection.send(content: Self.frame(message), completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                self.sending = false
                if error != nil { self.stop(failed: true) }
            }
        })
        return true
    }

    private func connect(_ candidate: NWConnection, role: String) {
        connection = candidate
        let generation = generation
        candidate.stateUpdateHandler = { [weak self, weak candidate] state in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                switch state {
                case .ready:
                    guard let metadata = candidate?.metadata(definition: NWProtocolTLS.definition)
                            as? NWProtocolTLS.Metadata,
                          sec_protocol_metadata_get_negotiated_tls_ciphersuite(metadata.securityProtocolMetadata)
                            .rawValue == TLS_PSK_WITH_AES_128_GCM_SHA256 else {
                        self.stop(failed: true)
                        return
                    }
                    self.listener?.cancel()
                    self.listener = nil
                    self.browser?.cancel()
                    self.browser = nil
                    self.state = .connected
                    self.onConnectionChanged?(role)
                    self.receive()
                case .failed, .cancelled:
                    self.stop(failed: true)
                default:
                    break
                }
            }
        }
        candidate.start(queue: .main)
        scheduleTimeout(generation: generation, seconds: 15)
    }

    private func receive() {
        let generation = generation
        guard let connection else { return }
        Self.read(from: connection) { [weak self] message in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation, self.state == .connected else { return }
                guard let message else {
                    self.stop(failed: true)
                    return
                }
                self.onMessage?(message)
                // Bound delivery into the web process even when the peer floods us.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in
                    guard let self, self.generation == generation else { return }
                    self.receive()
                }
            }
        }
    }

    nonisolated static func frame(_ message: String) -> Data {
        let payload = Data(message.utf8)
        var length = UInt16(payload.count).bigEndian
        var frame = withUnsafeBytes(of: &length) { Data($0) }
        frame.append(payload)
        return frame
    }

    nonisolated static func read(from connection: NWConnection,
                                 completion: @escaping @Sendable (String?) -> Void) {
        connection.receive(minimumIncompleteLength: 2, maximumLength: 2) { header, _, _, error in
            guard error == nil, let header, header.count == 2 else {
                completion(nil)
                return
            }
            let length = header.reduce(0) { ($0 << 8) | Int($1) }
            guard length <= maximumBytes else {
                completion(nil)
                return
            }
            guard length != 0 else {
                completion("")
                return
            }
            connection.receive(minimumIncompleteLength: length, maximumLength: length) { data, _, _, error in
                guard error == nil, let data, data.count == length else {
                    completion(nil)
                    return
                }
                completion(String(data: data, encoding: .utf8))
            }
        }
    }

    private func scheduleTimeout(generation: UUID, seconds: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.generation == generation, self.state != .connected else { return }
            self.stop(failed: true)
        }
    }

    private static func serviceName(_ code: String) -> String {
        // Publish a derived lookup name. The pairing secret stays off Bonjour.
        SHA256.hash(data: Data(code.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    static func parameters(code: String) -> NWParameters? {
        guard let cipher = tls_ciphersuite_t(rawValue: TLS_PSK_WITH_AES_128_GCM_SHA256) else { return nil }
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_append_tls_ciphersuite(options, cipher)
        let key = SHA256.hash(data: Data(("Pocket Game Lab nearby v1:" + code).utf8))
        let identity = Data("pgl-nearby-v1".utf8)
        let keyData = Data(key).withUnsafeBytes { DispatchData(bytes: $0) }
        let identityData = identity.withUnsafeBytes { DispatchData(bytes: $0) }
        // TLS PSK authenticates possession of the code on both devices.
        sec_protocol_options_add_pre_shared_key(options, keyData as __DispatchData, identityData as __DispatchData)
        sec_protocol_options_set_peer_authentication_required(options, false)
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        sec_protocol_options_set_tls_tickets_enabled(options, false)
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        parameters.requiredInterfaceType = .wifi
        return parameters
    }
}
