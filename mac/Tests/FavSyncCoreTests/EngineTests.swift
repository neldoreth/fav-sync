import XCTest
@testable import FavSyncCore

/// Navegador simulado: aplica las órdenes como lo hace la extensión.
final class FakeBrowser {
    var tree = Tree()
    var state = ReplicaState()
    var created: [String: String] = [:]
    let prefix: String
    var counter = 0

    init(_ prefix: String) { self.prefix = prefix }

    func newId() -> String { counter += 1; return "\(prefix)\(counter)" }

    @discardableResult
    func add(_ title: String, _ url: String? = nil, in parent: String = "toolbar") -> String {
        let id = newId()
        tree.insert(id, Node(parent: parent, title: title, url: url), after: tree.kids(parent).last)
        return id
    }

    func remove(_ id: String) {
        for child in tree.kids(id) { remove(child) }
        tree.removeLeaf(id)
    }

    func apply(_ ops: [Op]) {
        var made: [String: String] = [:]
        func resolve(_ ref: String) -> String {
            let value = String(ref.dropFirst(2))
            return ref.hasPrefix("N:") ? made[value]! : value
        }
        for op in ops {
            switch op.op {
            case "create":
                let id = newId()
                made[String(op.ref.dropFirst(2))] = id
                let parent = resolve(op.parent!)
                tree.insert(id, Node(parent: parent, title: op.title!, url: op.url), after: op.after.map(resolve))
            case "move": tree.move(resolve(op.ref), to: resolve(op.parent!), after: op.after.map(resolve))
            case "update":
                tree.nodes[resolve(op.ref)]!.title = op.title!
                tree.nodes[resolve(op.ref)]!.url = op.url
            default: tree.removeLeaf(resolve(op.ref))
            }
        }
        created = made
    }

    @discardableResult
    func sync(_ canonical: inout Tree) -> MergeResult {
        var last: MergeResult!
        for _ in 0..<4 {
            let r = Engine.merge(canonical: canonical, state: state, snapshot: tree.forest, created: created)
            canonical = r.canonical
            state = r.state
            created = [:]
            last = r
            if r.ops.isEmpty { return r }
            apply(r.ops)
        }
        XCTFail("no converge")
        return last
    }

    /// Representación sin ids para comparar.
    var shape: [String] { Self.shape(tree) }

    static func shape(_ tree: Tree) -> [String] {
        var out: [String] = []
        func walk(_ id: String, _ path: String) {
            for child in tree.kids(id) {
                let node = tree.nodes[child]!
                out.append("\(path)/\(node.title) \(node.url ?? "")")
                walk(child, "\(path)/\(node.title)")
            }
        }
        for root in rootKeys { walk(root, root) }
        return out
    }
}

final class EngineTests: XCTestCase {
    var canonical = Tree()
    let a = FakeBrowser("a")
    let b = FakeBrowser("b")

    func syncAll() {
        a.sync(&canonical); b.sync(&canonical); a.sync(&canonical); b.sync(&canonical)
    }

    func assertSame(_ expected: [String], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.shape, expected, "a", file: file, line: line)
        XCTAssertEqual(b.shape, expected, "b", file: file, line: line)
        XCTAssertEqual(FakeBrowser.shape(canonical), expected, "común", file: file, line: line)
    }

    func testFirstSyncIsUnionWithoutDuplicates() {
        a.add("Uno", "https://1"); a.add("Solo A", "https://a")
        let folder = b.add("Trabajo"); b.add("Dentro", "https://d", in: folder); b.add("Uno", "https://1")
        syncAll()
        XCTAssertEqual(Set(a.shape), Set(b.shape))
        XCTAssertEqual(a.shape.count, 4)
        XCTAssertEqual(a.shape, b.shape)
    }

    func testAddEditDeletePropagate() {
        let one = a.add("Uno", "https://1")
        syncAll()
        let two = b.add("Dos", "https://2")
        syncAll()
        assertSame(["toolbar/Uno https://1", "toolbar/Dos https://2"])
        a.tree.nodes[one]!.title = "Primero"
        syncAll()
        assertSame(["toolbar/Primero https://1", "toolbar/Dos https://2"])
        b.remove(two)
        syncAll()
        assertSame(["toolbar/Uno https://1".replacingOccurrences(of: "Uno", with: "Primero")])
    }

    func testMoveAndReorder() {
        let one = a.add("1", "https://1"); a.add("2", "https://2"); let three = a.add("3", "https://3")
        let folder = a.add("F")
        syncAll()
        a.tree.move(three, to: "toolbar", after: nil)
        syncAll()
        assertSame(["toolbar/3 https://3", "toolbar/1 https://1", "toolbar/2 https://2", "toolbar/F "])
        a.tree.move(one, to: folder, after: nil)
        syncAll()
        assertSame(["toolbar/3 https://3", "toolbar/2 https://2", "toolbar/F ", "toolbar/F/1 https://1"])
    }

    func testAdditionInFolderDeletedElsewhereSurvives() {
        let folder = a.add("F"); a.add("viejo", "https://v", in: folder)
        syncAll()
        let bFolder = b.tree.kids("toolbar")[0]
        b.add("nuevo", "https://n", in: bFolder)
        a.remove(folder)
        b.sync(&canonical); a.sync(&canonical); b.sync(&canonical)
        assertSame(["toolbar/F ", "toolbar/F/nuevo https://n"])
    }

    func testStaleReplicaDoesNotResurrectOrRevert() {
        let one = a.add("Uno", "https://1"); let two = a.add("Dos", "https://2")
        syncAll()
        a.remove(two); a.tree.nodes[one]!.title = "Nuevo"
        a.sync(&canonical)
        b.sync(&canonical) // b todavía tenía lo antiguo
        syncAll()
        assertSame(["toolbar/Nuevo https://1"])
    }

    func testOpsNotAppliedAreNotTakenAsUserChanges() {
        let one = a.add("Uno", "https://1")
        syncAll()
        a.tree.nodes[one]!.title = "Nuevo"
        a.sync(&canonical)
        // b recibe las órdenes pero no llega a aplicarlas
        let r = Engine.merge(canonical: canonical, state: b.state, snapshot: b.tree.forest)
        XCTAssertFalse(r.ops.isEmpty)
        b.state = r.state
        b.sync(&canonical)
        assertSame(["toolbar/Nuevo https://1"])
    }

    func testDeletionCountAndThreshold() {
        for i in 0..<20 { a.add("\(i)", "https://\(i)") }
        syncAll()
        for id in b.tree.kids("toolbar") { b.remove(id) }
        let r = Engine.merge(canonical: canonical, state: b.state, snapshot: b.tree.forest)
        XCTAssertEqual(r.deleted, 20)
        XCTAssertTrue(Engine.isMassDeletion(r.deleted, of: 20))
        XCTAssertFalse(Engine.isMassDeletion(2, of: 3))
    }

    func testServerReplicaKeepsCommonIds() {
        a.add("Uno", "https://1")
        a.sync(&canonical)
        var server = ReplicaState()
        var r = Engine.merge(canonical: canonical, state: server, snapshot: [:], identity: true)
        server.base = r.canonical; server.sent = r.canonical
        server.map = Dictionary(uniqueKeysWithValues: r.canonical.nodes.keys.map { ($0, $0) })
        var forest = r.canonical.forest
        forest["other", default: []].append(Item(id: "web-1", title: "Web", url: "https://w"))
        r = Engine.merge(canonical: canonical, state: server, snapshot: forest, identity: true)
        XCTAssertEqual(r.canonical.nodes["web-1"]?.title, "Web")
        XCTAssertTrue(r.ops.isEmpty)
    }

    /// Cambios aleatorios en dos navegadores: siempre deben acabar iguales.
    func testRandomChangesConverge() {
        for seed in 1...300 {
            var rng = Seeded(state: UInt64(seed))
            var canonical = Tree()
            let a = FakeBrowser("a"), b = FakeBrowser("b")
            for round in 0..<6 {
                for browser in [a, b] {
                    for _ in 0..<Int.random(in: 0...4, using: &rng) { mutate(browser, round, &rng) }
                }
                a.sync(&canonical); b.sync(&canonical); a.sync(&canonical); b.sync(&canonical)
                XCTAssertEqual(a.shape, b.shape, "semilla \(seed) ronda \(round)")
                XCTAssertEqual(a.shape, FakeBrowser.shape(canonical), "semilla \(seed) ronda \(round)")
            }
        }
    }

    func mutate(_ browser: FakeBrowser, _ round: Int, _ rng: inout Seeded) {
        let ids = browser.tree.preorder
        let folders = ["toolbar", "other"] + ids.filter { browser.tree.isFolder($0) }
        let parent = folders.randomElement(using: &rng)!
        let target = ids.randomElement(using: &rng)
        switch Int.random(in: 0...5, using: &rng) {
        case 0: browser.add("u\(browser.counter)-\(round)", "https://\(browser.newId())", in: parent)
        case 1: browser.add("f\(browser.newId())", in: parent)
        case 2: if let target { browser.remove(target) }
        case 3: if let target { browser.tree.nodes[target]!.title += "*" }
        default:
            if let target {
                let siblings = browser.tree.kids(parent).filter { $0 != target }
                browser.tree.move(target, to: parent, after: siblings.randomElement(using: &rng))
            }
        }
    }
}

struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
