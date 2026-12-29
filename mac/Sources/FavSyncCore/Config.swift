import Foundation

public enum BrowserKind: String, Codable, CaseIterable {
    case chrome, edge, firefox
    public var displayName: String {
        switch self {
        case .chrome: "Chrome"
        case .edge: "Edge"
        case .firefox: "Firefox"
        }
    }
}

public struct ProfileConfig: Codable, Identifiable, Equatable {
    public var id: String
    public var browser: BrowserKind
    public var path: String
    public var name: String
    /// Código que se pega en la extensión de ese perfil.
    public var code: String

    public init(browser: BrowserKind, path: String, name: String) {
        id = UUID().uuidString
        self.browser = browser
        self.path = path
        self.name = name
        code = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }
}

public struct GroupConfig: Codable, Identifiable, Equatable {
    public var id: String
    public var name: String
    public var profiles: [ProfileConfig]
    public init(name: String, profiles: [ProfileConfig] = []) {
        id = UUID().uuidString.lowercased()
        self.name = name
        self.profiles = profiles
    }
}

public struct ServerConfig: Codable, Equatable {
    public var url: String
    public var token: String
    public init(url: String, token: String) { self.url = url; self.token = token }
}

public struct AppConfig: Codable, Equatable {
    public var groups: [GroupConfig] = []
    public var server: ServerConfig?
    public var setupDone = false
    public var paused = false
    public var port: UInt16 = 47613
    public init() {}
}

public struct Storage {
    public let root: URL

    public init(root: URL? = nil) {
        if let root {
            self.root = root
        } else if let env = ProcessInfo.processInfo.environment["FAVSYNC_HOME"] {
            self.root = URL(fileURLWithPath: env)
        } else {
            self.root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("FavSync")
        }
        try? FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
    }

    public func url(_ path: String) -> URL { root.appendingPathComponent(path) }

    public func load<T: Decodable>(_ type: T.Type, _ path: String) throws -> T? {
        let file = url(path)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(T.self, from: Data(contentsOf: file))
    }

    public func save<T: Encodable>(_ value: T, _ path: String) throws {
        let file = url(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(value).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
