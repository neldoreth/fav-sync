import Foundation
import Network

/// Mensaje de la extensión.
public struct ClientMessage: Codable {
    public var type: String
    public var code: String?
    public var tree: Forest?
    public var created: [String: String]?
    /// Número de la última tanda de órdenes aplicada.
    public var ack: Int?
}

public struct HubMessage: Codable {
    public var type: String
    public var ops: [Op]?
    public var seq: Int?
    public var profile: String?
    public var group: String?
    public var error: String?
}

public final class Client {
    let connection: NWConnection
    public internal(set) var profileId: String?
    var seq = 0
    init(_ connection: NWConnection) { self.connection = connection }

    func send(_ message: HubMessage) {
        guard let data = try? JSONEncoder().encode(message) else { return }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "msg", metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .idempotent)
    }

    func close() { connection.cancel() }
}

/// Servidor WebSocket que solo escucha en 127.0.0.1 y solo admite extensiones.
public final class Bridge {
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: Client] = [:]
    let queue: DispatchQueue
    var onMessage: ((Client, ClientMessage) -> Void)?
    var onClose: ((Client) -> Void)?
    var onFailure: ((String) -> Void)?

    init(queue: DispatchQueue) { self.queue = queue }

    var connected: [Client] { Array(clients.values) }

    func start(port: UInt16) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        parameters.allowLocalEndpointReuse = true
        let webSocket = NWProtocolWebSocket.Options()
        webSocket.autoReplyPing = true
        webSocket.maximumMessageSize = 32 * 1024 * 1024
        webSocket.setClientRequestHandler(queue) { _, headers in
            let origin = headers.first { $0.name.lowercased() == "origin" }?.value ?? ""
            let allowed = origin.hasPrefix("chrome-extension://") || origin.hasPrefix("moz-extension://")
                || origin.hasPrefix("extension://")
            return NWProtocolWebSocket.Response(status: allowed ? .accept : .reject, subprotocol: nil)
        }
        parameters.defaultProtocolStack.applicationProtocols.insert(webSocket, at: 0)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state {
                self?.onFailure?("No se puede escuchar en el puerto \(port): \(error.localizedDescription)")
            }
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        clients.values.forEach { $0.close() }
        clients = [:]
    }

    private func accept(_ connection: NWConnection) {
        let client = Client(connection)
        clients[ObjectIdentifier(client)] = client
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.drop(client)
            default: break
            }
        }
        connection.start(queue: queue)
        receive(client)
    }

    private func drop(_ client: Client) {
        guard clients.removeValue(forKey: ObjectIdentifier(client)) != nil else { return }
        client.close()
        onClose?(client)
    }

    private func receive(_ client: Client) {
        client.connection.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            if error != nil || metadata?.opcode == .close || (data == nil && metadata == nil) {
                return self.drop(client)
            }
            if let data, metadata?.opcode == .text, let message = try? JSONDecoder().decode(ClientMessage.self, from: data) {
                self.onMessage?(client, message)
            }
            self.receive(client)
        }
    }
}
