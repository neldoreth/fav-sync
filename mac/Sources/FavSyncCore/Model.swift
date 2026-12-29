import Foundation

/// Carpetas raíz comunes a todos los navegadores.
public let rootKeys = ["toolbar", "other", "menu"]

/// Formato de intercambio (extensión, servidor y copias de seguridad).
public struct Item: Codable, Equatable {
    public var id: String
    public var title: String
    public var url: String?
    public var children: [Item]?

    public init(id: String = UUID().uuidString, title: String, url: String? = nil, children: [Item]? = nil) {
        self.id = id
        self.title = title
        self.url = url
        self.children = url == nil ? (children ?? []) : nil
    }
}

public typealias Forest = [String: [Item]]

public struct Node: Codable, Equatable {
    public var parent: String
    public var title: String
    public var url: String?
}

/// Árbol plano. Las raíces son las claves de `rootKeys` y no aparecen en `nodes`.
public struct Tree: Codable, Equatable {
    public var nodes: [String: Node] = [:]
    public var children: [String: [String]] = [:]

    public init() {}

    public init(_ forest: Forest) {
        for root in rootKeys {
            for item in forest[root] ?? [] { append(item, to: root) }
        }
    }

    private mutating func append(_ item: Item, to parent: String) {
        guard nodes[item.id] == nil, !rootKeys.contains(item.id) else { return }
        nodes[item.id] = Node(parent: parent, title: item.title, url: item.url)
        children[parent, default: []].append(item.id)
        for child in item.children ?? [] { append(child, to: item.id) }
    }

    public var forest: Forest {
        func item(_ id: String) -> Item {
            let node = nodes[id]!
            return Item(id: id, title: node.title, url: node.url,
                        children: node.url == nil ? kids(id).map(item) : nil)
        }
        return Dictionary(uniqueKeysWithValues: rootKeys.map { ($0, kids($0).map(item)) })
    }

    public func kids(_ id: String) -> [String] { children[id] ?? [] }

    public var bookmarkCount: Int { nodes.values.filter { $0.url != nil }.count }

    /// Recorrido en preorden.
    public var preorder: [String] {
        var out: [String] = []
        func walk(_ id: String) {
            for child in kids(id) { out.append(child); walk(child) }
        }
        rootKeys.forEach(walk)
        return out
    }

    public func isFolder(_ id: String) -> Bool {
        rootKeys.contains(id) || (nodes[id] != nil && nodes[id]!.url == nil)
    }

    func isInside(_ id: String, _ ancestor: String) -> Bool {
        var current = id
        while true {
            if current == ancestor { return true }
            guard let parent = nodes[current]?.parent else { return false }
            current = parent
        }
    }

    public mutating func insert(_ id: String, _ node: Node, after previous: String?) {
        nodes[id] = node
        place(id, under: node.parent, after: previous)
    }

    private mutating func place(_ id: String, under parent: String, after previous: String?) {
        var list = kids(parent).filter { $0 != id }
        if let previous, let i = list.firstIndex(of: previous) {
            list.insert(id, at: i + 1)
        } else if previous == nil {
            list.insert(id, at: 0)
        } else {
            list.append(id)
        }
        children[parent] = list
    }

    public mutating func move(_ id: String, to parent: String, after previous: String?) {
        guard let node = nodes[id], isFolder(parent), !isInside(parent, id) else { return }
        children[node.parent]?.removeAll { $0 == id }
        nodes[id]!.parent = parent
        place(id, under: parent, after: previous)
    }

    /// Borra un nodo sin hijos.
    mutating func removeLeaf(_ id: String) {
        guard let node = nodes[id], kids(id).isEmpty else { return }
        children[node.parent]?.removeAll { $0 == id }
        children[id] = nil
        nodes[id] = nil
    }
}
