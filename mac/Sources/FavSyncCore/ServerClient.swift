import Foundation

public struct ServerGroup: Codable {
    public var name: String
    public var rev: Int
    public var tree: Forest
}

public enum ServerError: LocalizedError {
    case unauthorized, conflict, status(Int), badURL

    public var errorDescription: String? {
        switch self {
        case .unauthorized: "Usuario o contraseña incorrectos, o la sesión ya no vale."
        case .conflict: "El servidor tenía cambios más nuevos."
        case .status(let code): "El servidor respondió con el error \(code)."
        case .badURL: "La dirección del servidor no es válida."
        }
    }
}

public struct ServerClient {
    let config: ServerConfig
    public init(_ config: ServerConfig) { self.config = config }

    static func request(_ base: String, _ path: String, method: String = "GET", body: Data? = nil,
                        headers: [String: String] = [:]) async throws -> Data {
        var trimmed = base.trimmingCharacters(in: .whitespaces)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let url = URL(string: trimmed + path), url.host != nil else { throw ServerError.badURL }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as! HTTPURLResponse).statusCode
        switch status {
        case 200..<300: return data
        case 401: throw ServerError.unauthorized
        case 409: throw ServerError.conflict
        default: throw ServerError.status(status)
        }
    }

    /// Entra con usuario y contraseña (creándolos si el servidor está sin estrenar) y devuelve la llave.
    public static func login(url: String, user: String, password: String) async throws -> ServerConfig {
        struct Status: Decodable { let configured: Bool }
        struct Token: Decodable { let token: String }
        let status = try JSONDecoder().decode(Status.self, from: try await request(url, "/api/status"))
        let body = try JSONEncoder().encode(["user": user, "password": password])
        let data = try await request(url, status.configured ? "/api/login" : "/api/setup", method: "POST", body: body)
        return ServerConfig(url: url, token: try JSONDecoder().decode(Token.self, from: data).token)
    }

    private var auth: [String: String] { ["Authorization": "Bearer \(config.token)"] }

    public func revisions() async throws -> [String: Int] {
        let data = try await Self.request(config.url, "/api/revisions", headers: auth)
        return try JSONDecoder().decode([String: Int].self, from: data)
    }

    public func get(_ group: String) async throws -> ServerGroup {
        let data = try await Self.request(config.url, "/api/groups/\(group)", headers: auth)
        return try JSONDecoder().decode(ServerGroup.self, from: data)
    }

    /// Solo escribe si el servidor sigue en la revisión `rev` (0 = grupo nuevo).
    public func put(_ group: String, _ value: ServerGroup) async throws -> Int {
        struct Reply: Decodable { let rev: Int }
        let data = try await Self.request(config.url, "/api/groups/\(group)", method: "PUT",
                                          body: try JSONEncoder().encode(value), headers: auth)
        return try JSONDecoder().decode(Reply.self, from: data).rev
    }
}
