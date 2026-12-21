import Foundation
import Network

/// Defense in depth for WebKit loads that honor WKWebsiteDataStore proxy
/// configuration. This listener is bound ONLY to loopback and never opens
/// outbound connections. It closes every incoming connection.
@MainActor
final class DenyProxy {
    private var listener: NWListener?
    private var generation = UUID()
    private var ready = false
    private var onReady: ((ProxyConfiguration) -> Void)?
    private var onFailure: ((Error) -> Void)?

    func start(onReady: @escaping (ProxyConfiguration) -> Void, onFailure: @escaping (Error) -> Void) {
        stop()
        self.onReady = onReady
        self.onFailure = onFailure
        let token = generation
        do {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            parameters.requiredInterfaceType = .loopback
            parameters.allowLocalEndpointReuse = false
            let server = try NWListener(using: parameters, on: .any)
            listener = server
            server.newConnectionHandler = { connection in connection.cancel() }
            server.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in self?.handle(state, token: token) }
            }
            server.start(queue: .main)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let self, self.generation == token, !self.ready else { return }
                self.fail(GameBoxError.securitySetup("Loopback deny proxy did not become ready."))
            }
        } catch { fail(error) }
    }

    private func handle(_ state: NWListener.State, token: UUID) {
        guard generation == token else { return }
        switch state {
        case .ready:
            guard !ready, let port = listener?.port, port.rawValue != 0 else { return }
            var config = ProxyConfiguration(
                httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: port),
                tlsOptions: nil
            )
            config.allowFailover = false
            ready = true
            let callback = onReady
            onReady = nil
            callback?(config)
        case .failed(let error): fail(error)
        case .waiting(let error): fail(error)
        case .cancelled: fail(GameBoxError.securitySetup("Deny proxy stopped unexpectedly."))
        default: break
        }
    }

    private func fail(_ error: Error) {
        let callback = onFailure
        stop()
        callback?(error)
    }

    func stop() {
        generation = UUID()
        ready = false
        onReady = nil
        onFailure = nil
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
    }
}
