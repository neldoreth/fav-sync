import Foundation

/// Lo que se recuerda de cada réplica (perfil de navegador o servidor).
public struct ReplicaState: Codable, Equatable {
    /// id en la réplica -> id común
    public var map: [String: String] = [:]
    /// Lo que la réplica tenía la última vez.
    public var base: Tree?
    /// Lo que se le pidió que tuviera.
    public var sent: Tree?
    public init() {}
}

/// Orden para la extensión. Referencias: "R:raíz", "L:idLocal", "N:idComún".
public struct Op: Codable, Equatable {
    public var op: String
    public var ref: String
    public var parent: String?
    public var after: String?
    public var title: String?
    public var url: String?
}

public struct MergeResult {
    public var canonical: Tree
    public var state: ReplicaState
    /// La réplica traducida a ids comunes.
    public var current: Tree
    /// Marcadores y carpetas que la réplica ha borrado desde la última vez.
    public var deleted: Int
    public var ops: [Op]
}

public enum Engine {
    /// ¿Es un borrado tan grande que hay que preguntar antes de propagarlo?
    public static func isMassDeletion(_ deleted: Int, of total: Int) -> Bool {
        deleted > 10 && deleted * 100 > total * 25
    }

    /// Fusión a tres bandas entre el árbol común, lo que la réplica tenía y lo que tiene ahora.
    /// - identity: la réplica usa directamente los ids comunes (servidor).
    public static func merge(canonical: Tree, state: ReplicaState, snapshot: Forest,
                             created: [String: String] = [:], identity: Bool = false) -> MergeResult {
        var map = state.map
        for (common, local) in created { map[local] = common }
        let base = state.base ?? Tree()
        let sent = state.sent ?? base

        // 1. Traducir la foto de la réplica a ids comunes.
        var current = Tree()
        var newMap: [String: String] = [:]
        var localOf: [String: String] = [:]
        var fresh: Set<String> = []
        var claimed = Set<String>()
        func collect(_ items: [Item]) {
            for item in items {
                if let common = map[item.id] { claimed.insert(common) }
                if identity, canonical.nodes[item.id] != nil { claimed.insert(item.id) }
                collect(item.children ?? [])
            }
        }
        rootKeys.forEach { collect(snapshot[$0] ?? []) }

        func translate(_ items: [Item], under parent: String) {
            var previous: String?
            for item in items {
                var common = map[item.id] ?? (identity && (canonical.nodes[item.id] != nil || base.nodes[item.id] != nil) ? item.id : nil)
                if common == nil {
                    // Mismo sitio y misma dirección (o carpeta con el mismo nombre): es el mismo.
                    common = canonical.kids(parent).first { id in
                        guard !claimed.contains(id), let node = canonical.nodes[id] else { return false }
                        return node.url == item.url && (item.url != nil || node.title == item.title)
                    }
                    if common == nil {
                        common = identity ? item.id : UUID().uuidString
                        fresh.insert(common!)
                    }
                    claimed.insert(common!)
                }
                let id = common!
                if current.nodes[id] != nil { continue }
                newMap[item.id] = id
                localOf[id] = item.id
                current.insert(id, Node(parent: parent, title: item.title, url: item.url), after: previous)
                previous = id
                translate(item.children ?? [], under: id)
            }
        }
        rootKeys.forEach { translate(snapshot[$0] ?? [], under: $0) }

        var result = canonical

        // Solo cuenta como cambio del usuario lo que no coincide ni con lo anterior ni con lo pedido.
        func changed<T: Equatable>(_ id: String, _ field: (Node) -> T) -> Bool {
            guard let now = current.nodes[id], let old = base.nodes[id] else { return false }
            let value = field(now)
            if value == field(old) { return false }
            if let asked = sent.nodes[id], value == field(asked) { return false }
            return true
        }
        func previousSibling(of id: String) -> String? {
            let list = current.kids(current.nodes[id]!.parent)
            var i = list.firstIndex(of: id)! - 1
            while i >= 0 {
                if result.nodes[list[i]]?.parent == current.nodes[id]!.parent { return list[i] }
                i -= 1
            }
            return nil
        }

        // 2a. Altas (en preorden, para que el padre exista antes que los hijos).
        for id in current.preorder where fresh.contains(id) && result.nodes[id] == nil {
            var node = current.nodes[id]!
            if !result.isFolder(node.parent) { node.parent = "other" }
            result.insert(id, node, after: previousSibling(of: id))
        }
        // 2b. Cambios de nombre, dirección y carpeta.
        for id in current.preorder where result.nodes[id] != nil {
            if changed(id, { $0.title }) { result.nodes[id]!.title = current.nodes[id]!.title }
            if changed(id, { $0.url }) { result.nodes[id]!.url = current.nodes[id]!.url }
            if changed(id, { $0.parent }) {
                result.move(id, to: current.nodes[id]!.parent, after: previousSibling(of: id))
            }
        }
        // 2c. Reordenaciones dentro de una carpeta.
        for parent in rootKeys + current.preorder where current.isFolder(parent) {
            let here = current.kids(parent)
            func order(_ tree: Tree, _ set: Set<String>) -> [String] { tree.kids(parent).filter(set.contains) }
            let common = Set(here).intersection(base.kids(parent)).intersection(result.kids(parent))
            let mine = order(current, common)
            if mine == order(base, common) { continue }
            let asked = common.intersection(sent.kids(parent))
            if order(current, asked) == order(sent, asked) { continue }
            var next = mine.makeIterator()
            result.children[parent] = result.kids(parent).map { common.contains($0) ? next.next()! : $0 }
        }
        // 2d. Bajas, de abajo arriba. Una carpeta con contenido nuevo de otro sitio se conserva.
        let gone = base.preorder.filter { current.nodes[$0] == nil }
        for id in gone.reversed() { result.removeLeaf(id) }

        var newState = ReplicaState()
        newState.map = newMap
        newState.base = current
        newState.sent = result
        return MergeResult(canonical: result, state: newState, current: current, deleted: gone.count,
                           ops: operations(from: current, to: result, localOf: localOf))
    }

    /// Órdenes que convierten `current` en `target`.
    static func operations(from current: Tree, to target: Tree, localOf: [String: String]) -> [Op] {
        func ref(_ id: String) -> String {
            if rootKeys.contains(id) { return "R:\(id)" }
            if let local = localOf[id] { return "L:\(local)" }
            return "N:\(id)"
        }
        var work = current
        var ops: [Op] = []
        for parent in rootKeys + target.preorder where target.isFolder(parent) {
            var previous: String?
            for id in target.kids(parent) {
                let wanted = target.nodes[id]!
                if work.nodes[id] == nil {
                    ops.append(Op(op: "create", ref: ref(id), parent: ref(parent), after: previous.map(ref),
                                  title: wanted.title, url: wanted.url))
                    work.insert(id, wanted, after: previous)
                } else {
                    // Los que se van a borrar no cuentan para decidir si está en su sitio.
                    let siblings = work.kids(parent).filter { target.nodes[$0] != nil }
                    let index = siblings.firstIndex(of: id)
                    let inPlace = index != nil && (index == 0 ? previous == nil : siblings[index! - 1] == previous)
                    if !inPlace {
                        ops.append(Op(op: "move", ref: ref(id), parent: ref(parent), after: previous.map(ref)))
                        work.move(id, to: parent, after: previous)
                    }
                }
                previous = id
            }
        }
        for id in target.preorder {
            guard let old = current.nodes[id] else { continue }
            let new = target.nodes[id]!
            if old.title != new.title || old.url != new.url {
                ops.append(Op(op: "update", ref: ref(id), title: new.title, url: new.url))
            }
        }
        for id in current.preorder.reversed() where target.nodes[id] == nil {
            ops.append(Op(op: "remove", ref: ref(id)))
        }
        return ops
    }
}
