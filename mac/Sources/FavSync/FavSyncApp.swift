import AppKit
import FavSyncCore
import ServiceManagement
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()
    let storage = Storage()
    private(set) var hub: Hub?
    @Published var config = AppConfig()
    @Published var page = Page.status
    @Published var status = HubStatus()
    @Published var detected: [DetectedProfile] = []
    @Published var startupError: String?
    @Published var message: String?
    @Published var scanProblems: [String] = []
    @Published var scanning = false

    var extensionsFolder: URL { storage.url("Extensiones") }

    func start() {
        do {
            let hub = try Hub(storage: storage)
            hub.onStatus = { [weak self] status in
                Task { @MainActor in
                    self?.status = status
                }
            }
            config = hub.currentConfig
            try hub.start()
            self.hub = hub
            try exportExtensions()
            scan()
        } catch {
            startupError = error.localizedDescription
        }
    }

    func update(_ change: @escaping (inout AppConfig) -> Void) {
        guard let hub else { return }
        hub.update(change)
        config = hub.currentConfig
    }

    func scan() {
        scanning = true
        Task.detached {
            let found = Browsers.detect()
            let problems = Browsers.problems()
            await MainActor.run {
                self.detected = found
                self.scanProblems = problems
                self.scanning = false
                let report = "perfiles encontrados: \(found.count)\n" + problems.joined(separator: "\n")
                try? report.write(to: self.storage.url("diagnostico.txt"), atomically: true, encoding: .utf8)
            }
        }
    }

    /// Copia la extensión incluida en la app a una carpeta que los navegadores puedan cargar.
    func exportExtensions() throws {
        guard let source = Bundle.main.resourceURL?.appendingPathComponent("extension"),
              FileManager.default.fileExists(atPath: source.path) else { return }
        for flavor in ["chromium", "firefox"] {
            let target = extensionsFolder.appendingPathComponent(flavor)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            for file in try FileManager.default.contentsOfDirectory(atPath: source.path) {
                if file.hasPrefix("manifest.") && file != "manifest.\(flavor).json" { continue }
                let name = file.hasPrefix("manifest.") ? "manifest.json" : file
                try Data(contentsOf: source.appendingPathComponent(file))
                    .write(to: target.appendingPathComponent(name), options: .atomic)
            }
        }
    }

    var loginItem: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                message = "No se pudo cambiar el inicio automático: \(error.localizedDescription)"
            }
            objectWillChange.send()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    static private(set) var shared: AppDelegate?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        AppModel.shared.start()
        if !AppModel.shared.config.setupDone || AppModel.shared.startupError != nil { showWindow() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return false
    }

    func showWindow() {
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: RootView(model: .shared)))
            window.title = "FavSync"
            window.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            // La barra unificada da las esquinas amplias y la barra lateral de cristal.
            window.toolbar = NSToolbar()
            window.toolbarStyle = .unified
            window.setContentSize(NSSize(width: 940, height: 700))
            window.contentMinSize = NSSize(width: 760, height: 560)
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

@main
struct FavSyncApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            Text(summary)
            if !model.status.pending.isEmpty {
                Button("⚠️ Hay borrados pendientes de confirmar…") { delegate.showWindow() }
            }
            Divider()
            Button("Abrir FavSync…") { delegate.showWindow() }
            Button("Sincronizar ahora") { model.hub?.syncNow() }
            Button(model.config.paused ? "Reanudar" : "Pausar") { model.update { $0.paused.toggle() } }
            Divider()
            Button("Salir") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: icon)
        }
    }

    private var icon: String {
        if !model.status.pending.isEmpty || model.status.error != nil { return "exclamationmark.triangle" }
        return model.config.paused ? "pause.circle" : "bookmark.circle"
    }

    private var summary: String {
        if model.config.paused { return "En pausa" }
        return "\(model.status.connected.count) perfiles conectados"
    }
}
