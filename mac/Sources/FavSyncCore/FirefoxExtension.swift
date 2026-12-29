import Foundation

/// La extensión de Firefox firmada se publica en las versiones de GitHub.
public enum FirefoxExtension {
    public static let url = URL(string: "https://github.com/neldoreth/fav-sync/releases/latest/download/favsync-firefox.xpi")!

    public static func download(to folder: URL) async throws -> URL {
        let (data, response) = try await URLSession.shared.data(from: url)
        // Un .xpi es un zip: así no se guarda una página de error con ese nombre.
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.starts(with: Array("PK".utf8)) else {
            throw URLError(.badServerResponse)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("favsync-firefox.xpi")
        try data.write(to: file, options: .atomic)
        return file
    }
}
