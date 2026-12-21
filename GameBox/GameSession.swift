import Foundation
import SwiftUI
import UIKit
import WebKit
import Network

@MainActor
final class GameSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    @Published private(set) var webView: WKWebView?
    @Published private(set) var status = "Preparing security controls…"
    @Published private(set) var failure: String?
    @Published private(set) var logs: [String] = []
    @Published private(set) var blockedNavigations = 0
    @Published private(set) var ready = false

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
        ready = false
        webView.reload()
    }

    func stop() {
        closed = true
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
