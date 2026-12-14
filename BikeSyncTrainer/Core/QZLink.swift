import Foundation
import Network

/// WebSocket connection to QZ's local server. It receives pushes and can only send `QZFeed.reads`.
/// There is no API for QZ commands, setting changes or credentials.
@MainActor
final class QZLink {
    enum State: Equatable { case idle, connecting, ready, failed }
    enum Event { case state(State), message(Data) }

    private let endpoint: NWEndpoint
    private var resolver: NWConnection?
    private var connection: NWConnection?
    private var handler: (@MainActor (Event) -> Void)?

    init(endpoint: NWEndpoint, handler: @escaping @MainActor (Event) -> Void) {
        self.endpoint = endpoint
        self.handler = handler
    }

    func start() {
        guard handler != nil, resolver == nil, connection == nil else { return }
        handler?(.state(.connecting))
        if case .url = endpoint { open(endpoint) } else { resolve() }
    }

    /// Stops delivery immediately. No events follow.
    func stop() {
        handler = nil
        resolver?.stateUpdateHandler = nil
        resolver?.cancel()
        resolver = nil
        connection?.cancel()
        connection = nil
    }

    /// Sends QZ's two read-only queries: the loaded rows and the Fake Device (Bike) setting.
    func requestReads() {
        let context = NWConnection.ContentContext(identifier: "qz-read",
                                                  metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        for request in QZFeed.reads {
            connection?.send(content: request, contentContext: context, isComplete: true, completion: .idempotent)
        }
    }

    /// NWProtocolWebSocket doesn't complete a handshake over a Bonjour service endpoint. A plain TCP
    /// connection resolves the service, then the WebSocket connects by URL to that address and port.
    /// Only a private IPv4 address is accepted (`QZEndpoint.isPrivate`). The TCP connection sends nothing.
    private func resolve() {
        let parameters = NWParameters.tcp
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        let resolver = NWConnection(to: endpoint, using: parameters)
        self.resolver = resolver
        resolver.stateUpdateHandler = { [weak self] state in
            let ready: Bool? = switch state {
            case .ready: true
            case .waiting, .failed: false
            default: nil
            }
            guard let ready else { return }
            MainActor.assumeIsolated { self?.resolved(ready) }
        }
        resolver.start(queue: .main)
    }

    private func resolved(_ ready: Bool) {
        guard let resolver else { return }
        let remote = resolver.currentPath?.remoteEndpoint
        resolver.stateUpdateHandler = nil
        resolver.cancel()
        self.resolver = nil
        guard ready, case let .hostPort(host, port)? = remote, case let .ipv4(address) = host,
              let target = QZEndpoint.address(host: address.rawValue.map { String($0) }.joined(separator: "."),
                                              port: Int(port.rawValue)).endpoint else {
            fail()
            return
        }
        open(target)
    }

    private func open(_ target: NWEndpoint) {
        let socket = NWProtocolWebSocket.Options()
        socket.autoReplyPing = true
        socket.maximumMessageSize = 2_000_000
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(socket, at: 0)
        let connection = NWConnection(to: target, using: parameters)
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            let failed: Bool? = switch state {
            case .ready: false
            case .waiting, .failed: true
            default: nil
            }
            guard let failed else { return }
            MainActor.assumeIsolated {
                if failed { self?.fail() } else { self?.handler?(.state(.ready)) }
            }
        }
        connection.start(queue: .main)
        receive()
    }

    private func fail() {
        let notify = handler
        stop()
        notify?(.state(.failed))
    }

    private func receive() {
        connection?.receiveMessage { [weak self] data, context, _, error in
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                as? NWProtocolWebSocket.Metadata
            let opcode = metadata?.opcode
            let closed = error != nil || opcode == nil || opcode == .close
            let payload = opcode == .text || opcode == .binary ? data : nil
            MainActor.assumeIsolated { self?.received(payload, closed: closed) }
        }
    }

    private func received(_ data: Data?, closed: Bool) {
        guard handler != nil else { return }
        if closed {
            fail()
            return
        }
        if let data, !data.isEmpty { handler?(.message(data)) }
        receive()
    }
}
