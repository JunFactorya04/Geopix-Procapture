import Foundation
import Network

/// A plain `ws://` text-frame link built on Network.framework. All callbacks arrive on the main queue.
final class WebSocketLink {
    enum Event {
        case open
        case text(String)
        case closed(reason: String?)
    }

    private let url: URL
    private var connection: NWConnection?
    private let onEvent: (Event) -> Void
    private var closedReported = false

    init(url: URL, onEvent: @escaping (Event) -> Void) {
        self.url = url
        self.onEvent = onEvent
    }

    func open() {
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = 64 * 1024
        let params = NWParameters.tcp
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        #if !targetEnvironment(simulator)
        // The box's network has no internet; make sure iOS never tries this over cellular.
        params.requiredInterfaceType = .wifi
        #endif
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.connectionTimeout = 6
            tcp.noDelay = true
        }

        let conn = NWConnection(to: .url(url), using: params)
        connection = conn
        closedReported = false
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.onEvent(.open)
                self.receive()
            case .waiting(let error):
                // No route (not on the box WiFi) or Local Network permission not granted yet.
                self.reportClosed(error.localizedDescription)
            case .failed(let error):
                self.reportClosed(error.localizedDescription)
            case .cancelled:
                self.reportClosed(nil)
            default:
                break
            }
        }
        conn.start(queue: .main)
    }

    func close() {
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
    }

    func send(_ text: String) {
        guard let connection, let data = text.data(using: .utf8) else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [meta])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }

    private func receive() {
        connection?.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            if let error {
                self.reportClosed(error.localizedDescription)
                return
            }
            if let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata {
                switch meta.opcode {
                case .text:
                    if let data, let text = String(data: data, encoding: .utf8) { self.onEvent(.text(text)) }
                case .close:
                    self.reportClosed("Closed by box")
                    return
                default:
                    break // binary frames are ignored, pings are auto-answered
                }
            }
            self.receive()
        }
    }

    private func reportClosed(_ reason: String?) {
        guard !closedReported else { return }
        closedReported = true
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        onEvent(.closed(reason: reason))
    }
}
