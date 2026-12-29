import Foundation

public struct BackupSource: Codable, Identifiable {
    public var id: String { name }
    public var name: String
    public var bookmarks: Forest
    public init(name: String, bookmarks: Forest) { self.name = name; self.bookmarks = bookmarks }
}

public struct BackupFile: Codable {
    public var format = "favsync-backup"
    public var version = 1
    public var date = Date()
    public var sources: [BackupSource]
    public init(sources: [BackupSource]) { self.sources = sources }
}

public enum Backup {
    /// Escribe el JSON (para restaurar con FavSync) y un HTML por origen (para importar en cualquier navegador).
    @discardableResult
    public static func write(_ sources: [BackupSource], to folder: URL, label: String) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss-SSS"
        let stem = "\(formatter.string(from: Date()))_\(label)"
        let directory = folder.appendingPathComponent(stem)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let json = directory.appendingPathComponent("marcadores.json")
        try encoder.encode(BackupFile(sources: sources)).write(to: json, options: .atomic)
        for source in sources {
            let name = source.name.map { "/:".contains($0) ? "-" : $0 }
            try html(source.bookmarks).write(to: directory.appendingPathComponent("\(String(name)).html"),
                                             atomically: true, encoding: .utf8)
        }
        return json
    }

    public static func read(_ file: URL) throws -> BackupFile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(BackupFile.self, from: Data(contentsOf: file))
        guard backup.format == "favsync-backup" else { throw CocoaError(.fileReadCorruptFile) }
        return backup
    }

    public static func html(_ forest: Forest) -> String {
        func escape(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        func list(_ items: [Item]) -> String {
            items.map { item in
                if let url = item.url { return "<DT><A HREF=\"\(escape(url))\">\(escape(item.title))</A>\n" }
                return "<DT><H3>\(escape(item.title))</H3>\n<DL><p>\n\(list(item.children ?? []))</DL><p>\n"
            }.joined()
        }
        var body = "<DT><H3 PERSONAL_TOOLBAR_FOLDER=\"true\">Barra de marcadores</H3>\n<DL><p>\n\(list(forest["toolbar"] ?? []))</DL><p>\n"
        body += list(forest["other"] ?? [])
        if let menu = forest["menu"], !menu.isEmpty {
            body += "<DT><H3>\(Browsers.menuFolderName)</H3>\n<DL><p>\n\(list(menu))</DL><p>\n"
        }
        return "<!DOCTYPE NETSCAPE-Bookmark-file-1>\n<META HTTP-EQUIV=\"Content-Type\" CONTENT=\"text/html; charset=UTF-8\">\n<TITLE>Bookmarks</TITLE>\n<H1>Bookmarks</H1>\n<DL><p>\n\(body)</DL><p>\n"
    }

    /// Añade lo que falte de `extra` sin duplicar (mismo sitio y misma dirección o nombre de carpeta).
    public static func combine(_ base: Tree, _ extra: Forest) -> Tree {
        var tree = base
        func add(_ items: [Item], to parent: String) {
            for item in items {
                var id = tree.kids(parent).first { child in
                    let node = tree.nodes[child]!
                    return node.url == item.url && (item.url != nil || node.title == item.title)
                }
                if id == nil {
                    id = UUID().uuidString
                    tree.insert(id!, Node(parent: parent, title: item.title, url: item.url), after: tree.kids(parent).last)
                }
                add(item.children ?? [], to: id!)
            }
        }
        for root in rootKeys { add(extra[root] ?? [], to: root) }
        return tree
    }
}
