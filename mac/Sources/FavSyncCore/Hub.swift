import Foundation

struct GroupState: Codable {
    var tree = Tree()
    var replicas: [String: ReplicaState] = [:]
    var serverRev = 0
}

/// Borrado grande retenido a la espera de que el usuario decida.
public struct PendingDeletion: Identifiable, Equatable {
    public var id: String
    public var groupId: String
    public var source: String
    public var count: Int
}

public struct HubStatus {
    public var connected: Set<String> = []
    public var counts: [String: Int] = [:]
    public var lastSync: [String: Date] = [:]
    public var pending: [PendingDeletion] = []
    public var serverOK: Bool?
    public var error: String?
    public var events: [String] = []
    public init() {}
}

/// Coordina grupos, extensiones y servidor. Todo su estado vive en `queue`.
public final class Hub: @unchecked Sendable {
    public let storage: Storage
    private let queue = DispatchQueue(label: "favsync.hub")
    private let bridge: Bridge
    private var config: AppConfig
    private var groups: [String: GroupState] = [:]
    private var status = HubStatus()
    /// Borrados grandes que el usuario ya ha aprobado.
    private var approved = Set<String>()
    private var timer: DispatchSourceTimer?
    private var serverBusy = false
    private var lastDaily = ""
    private static let serverReplica = "server"

    public var onStatus: ((HubStatus) -> Void)?

    public init(storage: Storage) throws {
        self.storage = storage
        config = try storage.load(AppConfig.self, "config.json") ?? AppConfig()
        bridge = Bridge(queue: queue)
        for group in config.groups {
            // Un estado ilegible no se sustituye por uno vacío: se avisa y se detiene.
            groups[group.id] = try storage.load(GroupState.self, "state/\(group.id).json") ?? GroupState()
        }
        bridge.onMessage = { [weak self] in self?.handle($0, $1) }
        bridge.onClose = { [weak self] _ in self?.publish() }
        bridge.onFailure = { [weak self] message in self?.status.error = message; self?.publish() }
    }

    public var currentConfig: AppConfig { queue.sync { config } }

    public func start() throws {
        try queue.sync {
            try bridge.start(port: config.port)
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 1, repeating: 5)
            timer.setEventHandler { [weak self] in self?.tick() }
            timer.resume()
            self.timer = timer
            publish()
        }
    }

    public func stop() { queue.sync { timer?.cancel(); bridge.stop() } }

    // MARK: - Configuración

    public func update(_ change: @escaping (inout AppConfig) -> Void) {
        queue.async { [self] in
            var next = config
            change(&next)
            // Un perfil que cambia de grupo (o desaparece) pierde su memoria: vuelve a empezar sumando.
            for group in config.groups {
                let kept = Set(next.groups.first { $0.id == group.id }?.profiles.map(\.id) ?? [])
                for profile in group.profiles where !kept.contains(profile.id) {
                    groups[group.id]?.replicas[profile.id] = nil
                    status.pending.removeAll { $0.id == profile.id }
                }
                if next.server != config.server {
                    groups[group.id]?.replicas[Self.serverReplica] = nil
                    groups[group.id]?.serverRev = 0
                }
                saveState(group.id)
            }
            for group in next.groups where groups[group.id] == nil { groups[group.id] = GroupState() }
            config = next
            attempt { try storage.save(config, "config.json") }
            let known = Set(config.groups.flatMap(\.profiles).map(\.id))
            for client in bridge.connected where client.profileId != nil && !known.contains(client.profileId!) {
                client.close()
            }
            refreshAll()
            publish()
        }
    }

    public func syncNow() {
        queue.async { [self] in refreshAll(); syncServer(force: true) }
    }

    // MARK: - Extensiones

    private func locate(_ profileId: String) -> (GroupConfig, ProfileConfig)? {
        for group in config.groups {
            if let profile = group.profiles.first(where: { $0.id == profileId }) { return (group, profile) }
        }
        return nil
    }

    private func handle(_ client: Client, _ message: ClientMessage) {
        switch message.type {
        case "hello":
            guard let group = config.groups.first(where: { $0.profiles.contains { $0.code == message.code } }),
                  let profile = group.profiles.first(where: { $0.code == message.code }) else {
                client.send(HubMessage(type: "error", error: "Código no reconocido"))
                return
            }
            client.profileId = profile.id
            client.send(HubMessage(type: "welcome", profile: profile.name, group: group.name))
            if !config.paused { client.send(HubMessage(type: "refresh")) }
            publish()
        case "snapshot":
            guard !config.paused, let id = client.profileId, let (group, profile) = locate(id),
                  let tree = message.tree else { return }
            // Una foto tomada antes de aplicar las últimas órdenes está atrasada: ya llegará la siguiente.
            guard (message.ack ?? 0) >= client.seq else { return }
            receive(tree, created: message.created ?? [:], from: client, group: group, profile: profile)
        case "ping":
            client.send(HubMessage(type: "pong"))
        default:
            break
        }
    }

    private func receive(_ snapshot: Forest, created: [String: String], from client: Client,
                         group: GroupConfig, profile: ProfileConfig) {
        guard var state = groups[group.id] else { return }
        let replica = state.replicas[profile.id] ?? ReplicaState()
        let result = Engine.merge(canonical: state.tree, state: replica, snapshot: snapshot, created: created)
        let source = "\(profile.browser.displayName) · \(profile.name)"
        if Engine.isMassDeletion(result.deleted, of: replica.base?.nodes.count ?? 0), !approved.contains(profile.id) {
            status.pending.removeAll { $0.id == profile.id }
            status.pending.append(PendingDeletion(id: profile.id, groupId: group.id, source: source, count: result.deleted))
            publish()
            return
        }
        approved.remove(profile.id)
        status.pending.removeAll { $0.id == profile.id }

        let changed = result.canonical != state.tree
        if changed { protect(state.tree, result.canonical, group) }
        state.tree = result.canonical
        state.replicas[profile.id] = result.state
        groups[group.id] = state
        saveState(group.id)
        status.lastSync[profile.id] = Date()
        if !result.ops.isEmpty {
            client.seq += 1
            client.send(HubMessage(type: "ops", ops: result.ops, seq: client.seq))
        }
        if changed {
            log("Cambios de \(source) en «\(group.name)»")
            refresh(group.id, except: client)
            syncServer(force: true)
        }
        publish()
    }

    private func refresh(_ groupId: String, except: Client? = nil) {
        guard !config.paused, let group = config.groups.first(where: { $0.id == groupId }) else { return }
        let ids = Set(group.profiles.map(\.id))
        for client in bridge.connected where client !== except && ids.contains(client.profileId ?? "") {
            client.send(HubMessage(type: "refresh"))
        }
    }

    private func refreshAll() { config.groups.forEach { refresh($0.id) } }

    public func resolve(_ pending: PendingDeletion, apply: Bool) {
        queue.async { [self] in
            status.pending.removeAll { $0.id == pending.id }
            if apply {
                approved.insert(pending.id)
            } else {
                // Olvidar la réplica hace que la siguiente fusión le devuelva todo.
                let replica = pending.id.hasPrefix(Self.serverReplica) ? Self.serverReplica : pending.id
                groups[pending.groupId]?.replicas[replica] = nil
                saveState(pending.groupId)
            }
            if pending.id.hasPrefix(Self.serverReplica) {
                syncServer(force: true)
            } else {
                refresh(pending.groupId)
            }
            publish()
        }
    }

    // MARK: - Servidor

    private func tick() {
        dailyBackup()
        syncServer(force: false)
    }

    private func syncServer(force: Bool) {
        guard !config.paused, !serverBusy, let server = config.server else { return }
        serverBusy = true
        let client = ServerClient(server)
        let groups = config.groups
        Task {
            var failure: String?
            do {
                let revisions = try await client.revisions()
                for group in groups {
                    try await sync(group, client: client, serverRev: revisions[group.id], force: force)
                }
            } catch ServerError.conflict {
                // Cambió entre medias: se reintenta en la siguiente vuelta.
            } catch {
                failure = error.localizedDescription
            }
            queue.async { [self] in
                serverBusy = false
                status.serverOK = failure == nil
                status.error = failure.map { "Servidor: \($0)" }
                publish()
            }
        }
    }

    private func sync(_ group: GroupConfig, client: ServerClient, serverRev: Int?, force: Bool) async throws {
        let replicaId = Self.serverReplica
        let before: GroupState? = queue.sync { groups[group.id] }
        guard let before else { return }
        let replica = before.replicas[replicaId]
        let dirty = replica?.base != before.tree
        if serverRev == before.serverRev, !dirty, replica != nil { return }

        let remote = serverRev == nil ? ServerGroup(name: group.name, rev: 0, tree: [:]) : try await client.get(group.id)
        // Sin grupo en el servidor no hay nada que comparar: no es un borrado.
        let known = serverRev == nil ? ReplicaState() : replica ?? ReplicaState()

        let outcome: (Tree, Int)? = queue.sync {
            guard let current = groups[group.id] else { return nil }
            let result = Engine.merge(canonical: current.tree, state: known, snapshot: remote.tree, identity: true)
            let pendingId = "\(replicaId):\(group.id)"
            if Engine.isMassDeletion(result.deleted, of: known.base?.nodes.count ?? 0), !approved.contains(pendingId) {
                status.pending.removeAll { $0.id == pendingId }
                status.pending.append(PendingDeletion(id: pendingId, groupId: group.id,
                                                      source: "Web · \(group.name)", count: result.deleted))
                return nil
            }
            approved.remove(pendingId)
            if result.canonical != current.tree {
                protect(current.tree, result.canonical, group)
                groups[group.id]!.tree = result.canonical
                log("Cambios desde la web en «\(group.name)»")
                saveState(group.id)
                refresh(group.id)
            }
            return (result.canonical, remote.rev)
        }
        guard let (tree, rev) = outcome else { return }

        var newRev = rev
        if serverRev == nil || Tree(remote.tree).forest != tree.forest || remote.name != group.name {
            newRev = try await client.put(group.id, ServerGroup(name: group.name, rev: rev, tree: tree.forest))
        }
        queue.sync {
            var state = ReplicaState()
            state.base = tree
            state.sent = tree
            state.map = Dictionary(uniqueKeysWithValues: tree.nodes.keys.map { ($0, $0) })
            groups[group.id]?.replicas[replicaId] = state
            groups[group.id]?.serverRev = newRev
            saveState(group.id)
        }
    }

    // MARK: - Copias e importación

    private var backups: URL { storage.url("Copias") }

    /// Antes de aplicar algo que borra, se guarda cómo estaba.
    private func protect(_ old: Tree, _ new: Tree, _ group: GroupConfig) {
        guard old.nodes.keys.contains(where: { new.nodes[$0] == nil }) else { return }
        attempt {
            try Backup.write([BackupSource(name: group.name, bookmarks: old.forest)],
                             to: backups.appendingPathComponent("Automaticas"), label: "antes-de-borrar")
        }
        prune()
    }

    private func dailyBackup() {
        let day = String(ISO8601DateFormatter().string(from: Date()).prefix(10))
        guard day != lastDaily, !config.groups.isEmpty else { return }
        let sources = config.groups.compactMap { group -> BackupSource? in
            guard let tree = groups[group.id]?.tree, !tree.nodes.isEmpty else { return nil }
            return BackupSource(name: group.name, bookmarks: tree.forest)
        }
        guard !sources.isEmpty else { return }
        lastDaily = day
        attempt { try Backup.write(sources, to: backups.appendingPathComponent("Automaticas"), label: "diaria") }
        prune()
    }

    private func prune() {
        let folder = backups.appendingPathComponent("Automaticas")
        let all = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        for name in all.dropLast(100) { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
    }

    /// Copia de lo que hay ahora en los perfiles (leído de disco) y en cada grupo.
    public func backupNow(to folder: URL? = nil) throws -> URL {
        let (config, trees) = queue.sync { (self.config, groups.mapValues(\.tree)) }
        var sources: [BackupSource] = []
        for group in config.groups {
            if let tree = trees[group.id], !tree.nodes.isEmpty {
                sources.append(BackupSource(name: "Grupo \(group.name)", bookmarks: tree.forest))
            }
            for profile in group.profiles {
                sources.append(BackupSource(name: "\(profile.browser.displayName) - \(profile.name)",
                                            bookmarks: try Browsers.read(profile.browser, path: profile.path)))
            }
        }
        return try Backup.write(sources, to: folder ?? backups, label: "manual")
    }

    public func restore(_ source: BackupSource, into groupId: String, replace: Bool) {
        queue.async { [self] in
            guard let group = config.groups.first(where: { $0.id == groupId }), let state = groups[groupId] else { return }
            let tree = Backup.combine(replace ? Tree() : state.tree, source.bookmarks)
            protect(state.tree, tree, group)
            groups[groupId]!.tree = tree
            saveState(groupId)
            log("Importado «\(source.name)» en «\(group.name)»")
            refresh(groupId)
            syncServer(force: true)
            publish()
        }
    }

    // MARK: - Utilidades

    private func saveState(_ groupId: String) {
        guard let state = groups[groupId] else { return }
        attempt { try storage.save(state, "state/\(groupId).json") }
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { status.error = error.localizedDescription }
    }

    private func log(_ text: String) {
        let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        status.events = Array(([time + "  " + text] + status.events).prefix(50))
    }

    private func publish() {
        status.connected = Set(bridge.connected.compactMap(\.profileId))
        status.counts = groups.mapValues(\.tree.bookmarkCount)
        onStatus?(status)
    }
}
