import Foundation
import SQLite3

public struct DetectedProfile: Identifiable, Equatable {
    public var id: String { path }
    public var browser: BrowserKind
    public var name: String
    public var path: String
    /// `nil` si ahora no se puede leer el perfil.
    public var count: Int?
    /// Cuenta con la que se ha iniciado sesión en el perfil, para reconocerlo.
    public var account: String?

    public init(browser: BrowserKind, name: String, path: String, count: Int?, account: String? = nil) {
        self.account = account
        self.browser = browser
        self.name = name
        self.path = path
        self.count = count
    }
}

/// Lectura (nunca escritura) de los perfiles instalados.
public enum Browsers {
    /// Navegadores instalados cuyos datos no se han podido leer, con el motivo.
    public static func problems() -> [String] {
        [("Chrome", "Google/Chrome/Local State"), ("Edge", "Microsoft Edge/Local State"),
         ("Firefox", "Firefox/profiles.ini")].compactMap { name, file in
            do {
                _ = try Data(contentsOf: support.appendingPathComponent(file))
                return nil
            } catch CocoaError.fileReadNoSuchFile {
                return nil // no está instalado
            } catch {
                let cause = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError
                return "\(name): \(cause?.localizedDescription ?? error.localizedDescription) (código \(cause?.code ?? (error as NSError).code))"
            }
        }
    }

    static var support: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
    }

    public static func detect() -> [DetectedProfile] {
        chromium(.chrome, "Google/Chrome") + chromium(.edge, "Microsoft Edge") + firefox()
    }

    static func chromium(_ kind: BrowserKind, _ folder: String) -> [DetectedProfile] {
        let base = support.appendingPathComponent(folder)
        guard let data = try? Data(contentsOf: base.appendingPathComponent("Local State")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cache = (json["profile"] as? [String: Any])?["info_cache"] as? [String: [String: Any]]
        else { return [] }
        return cache.map { dir, info in
            let path = base.appendingPathComponent(dir).path
            let forest = (try? read(kind, path: path)) ?? [:]
            return DetectedProfile(browser: kind, name: info["name"] as? String ?? dir, path: path,
                                   count: Tree(forest).bookmarkCount,
                                   account: (info["user_name"] as? String).flatMap { $0.isEmpty ? nil : $0 })
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func firefox() -> [DetectedProfile] {
        let base = support.appendingPathComponent("Firefox")
        guard let ini = try? String(contentsOf: base.appendingPathComponent("profiles.ini"), encoding: .utf8) else { return [] }
        return parseProfiles(ini).map { name, relative, isRelative in
            let path = isRelative ? base.appendingPathComponent(relative).path : relative
            let forest = (try? read(.firefox, path: path)) ?? [:]
            return DetectedProfile(browser: .firefox, name: name, path: path, count: Tree(forest).bookmarkCount)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func parseProfiles(_ ini: String) -> [(String, String, Bool)] {
        var out: [(String, String, Bool)] = []
        var section: [String: String] = [:]
        var isProfile = false
        func flush() {
            if isProfile, let name = section["Name"], let path = section["Path"] {
                out.append((name, path, section["IsRelative"] != "0"))
            }
            section = [:]
        }
        for line in ini.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("[") {
                flush()
                isProfile = line.hasPrefix("[Profile")
            } else if let eq = line.firstIndex(of: "=") {
                section[String(line[..<eq])] = String(line[line.index(after: eq)...])
            }
        }
        flush()
        return out
    }

    public static func read(_ kind: BrowserKind, path: String) throws -> Forest {
        let dir = URL(fileURLWithPath: path)
        return kind == .firefox ? try readFirefox(dir) : try readChromium(dir)
    }

    public static let menuFolderName = "Menú de marcadores"

    static func readChromium(_ dir: URL) throws -> Forest {
        var forest: Forest = [:]
        for name in ["Bookmarks", "AccountBookmarks"] {
            let file = dir.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
            guard let roots = json?["roots"] as? [String: Any] else { continue }
            func item(_ d: [String: Any]) -> Item {
                let folder = d["type"] as? String == "folder"
                return Item(id: d["guid"] as? String ?? UUID().uuidString, title: d["name"] as? String ?? "",
                            url: folder ? nil : d["url"] as? String ?? "",
                            children: (d["children"] as? [[String: Any]] ?? []).map(item))
            }
            for (key, root) in [("toolbar", "bookmark_bar"), ("other", "other")] {
                let children = (roots[root] as? [String: Any])?["children"] as? [[String: Any]] ?? []
                for child in children.map(item) {
                    if key == "other", child.url == nil, child.title == menuFolderName {
                        forest["menu", default: []] += child.children ?? []
                    } else {
                        forest[key, default: []].append(child)
                    }
                }
            }
        }
        return forest
    }

    static func readFirefox(_ dir: URL) throws -> Forest {
        // Un perfil recién creado y nunca abierto aún no tiene marcadores.
        guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("places.sqlite").path) else { return [:] }
        // Firefox mantiene la base bloqueada: se trabaja sobre una copia.
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("favsync-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let db = temp.appendingPathComponent("places.sqlite")
        try FileManager.default.copyItem(at: dir.appendingPathComponent("places.sqlite"), to: db)
        let wal = dir.appendingPathComponent("places.sqlite-wal")
        if FileManager.default.fileExists(atPath: wal.path) {
            try FileManager.default.copyItem(at: wal, to: temp.appendingPathComponent("places.sqlite-wal"))
        }

        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open(db.path, &handle) == SQLITE_OK else { throw CocoaError(.fileReadCorruptFile) }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let sql = """
        SELECT b.id, b.parent, b.type, b.title, b.guid, p.url FROM moz_bookmarks b
        LEFT JOIN moz_places p ON p.id = b.fk ORDER BY b.parent, b.position
        """
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw CocoaError(.fileReadCorruptFile) }

        struct Row { var id: Int64; var type: Int32; var title: String; var guid: String; var url: String? }
        var byParent: [Int64: [Row]] = [:]
        var ids: [String: Int64] = [:]
        func text(_ column: Int32) -> String? {
            sqlite3_column_text(statement, column).map { String(cString: $0) }
        }
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            let row = Row(id: sqlite3_column_int64(statement, 0), type: sqlite3_column_int(statement, 2),
                          title: text(3) ?? "", guid: text(4) ?? "", url: text(5))
            ids[row.guid] = row.id
            byParent[sqlite3_column_int64(statement, 1), default: []].append(row)
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else { throw CocoaError(.fileReadCorruptFile) }

        func items(_ parent: Int64) -> [Item] {
            (byParent[parent] ?? []).compactMap { row in
                switch row.type {
                case 1:
                    guard let url = row.url, !url.hasPrefix("place:") else { return nil }
                    return Item(id: row.guid, title: row.title, url: url)
                case 2: return Item(id: row.guid, title: row.title, children: items(row.id))
                default: return nil // separadores
                }
            }
        }
        var forest: Forest = [:]
        for (key, guid) in [("toolbar", "toolbar_____"), ("other", "unfiled_____"), ("menu", "menu________")] {
            if let id = ids[guid] { forest[key] = items(id) }
        }
        return forest
    }
}
