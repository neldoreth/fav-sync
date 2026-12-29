import AppKit
import FavSyncCore
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if let error = model.startupError {
            VStack(spacing: 12) {
                Text("FavSync no ha podido arrancar").font(.title2)
                Text(error).textSelection(.enabled)
            }
            .padding(40)
        } else if model.config.setupDone {
            TabView {
                StatusView(model: model).tabItem { Text("Estado") }
                ProfilesView(model: model).tabItem { Text("Perfiles") }
                ExtensionsView(model: model).tabItem { Text("Extensiones") }
                BackupView(model: model).tabItem { Text("Copias") }
                ServerView(model: model).tabItem { Text("Servidor") }
            }
            .padding()
        } else {
            Wizard(model: model)
        }
    }
}

struct Wizard: View {
    @ObservedObject var model: AppModel
    @State private var step = 0
    private let titles = ["Elige navegadores y perfiles", "Copia de seguridad", "Servidor web",
                          "Instala la extensión", "Todo listo"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Paso \(step + 1) de \(titles.count)").foregroundStyle(.secondary)
            Text(titles[step]).font(.largeTitle.bold())
            Group {
                switch step {
                case 0: ProfilesView(model: model)
                case 1: BackupView(model: model)
                case 2: ServerView(model: model)
                case 3: ExtensionsView(model: model)
                default: finish
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            HStack {
                if step > 0 { Button("Atrás") { step -= 1 } }
                Spacer()
                if step < titles.count - 1 {
                    Button("Continuar") { step += 1 }
                        .keyboardShortcut(.defaultAction)
                        .disabled(step == 0 && model.config.groups.allSatisfy { $0.profiles.isEmpty })
                } else {
                    Button("Terminar") { model.update { $0.setupDone = true } }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
    }

    private var finish: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("FavSync queda en la barra de menús y sincroniza en cuanto añades, cambias o borras un marcador.")
            Toggle("Abrir FavSync al iniciar sesión", isOn: Binding(get: { model.loginItem }, set: { model.loginItem = $0 }))
            if let message = model.message { Text(message).foregroundStyle(.orange) }
        }
        .onAppear { if !model.loginItem { model.loginItem = true } }
    }
}

struct ProfilesView: View {
    @ObservedObject var model: AppModel
    @State private var newGroup = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Los perfiles del mismo grupo comparten marcadores. Los de grupos distintos no se mezclan.")
                .foregroundStyle(.secondary)
            HStack {
                TextField("Nombre del grupo (p. ej. Personal, Trabajo)", text: $newGroup).onSubmit(add)
                Button("Crear grupo", action: add).disabled(newGroup.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Volver a buscar") { model.scan() }
            }
            if !model.config.groups.isEmpty {
                HStack {
                    ForEach(model.config.groups) { group in
                        HStack(spacing: 4) {
                            Text("\(group.name) (\(group.profiles.count))")
                            if group.profiles.isEmpty {
                                Button { model.update { $0.groups.removeAll { $0.id == group.id } } } label: {
                                    Image(systemName: "xmark.circle.fill")
                                }.buttonStyle(.borderless)
                            }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.quaternary, in: Capsule())
                    }
                }
            }
            if model.scanning { ProgressView("Buscando perfiles…").controlSize(.small) }
            if !model.scanProblems.isEmpty {
                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("macOS no deja leer los datos de los navegadores:").bold()
                        ForEach(model.scanProblems, id: \.self) { Text($0).textSelection(.enabled) }
                        Text("Activa FavSync en Ajustes → Privacidad y seguridad → Acceso total al disco, y vuelve a abrir la app.")
                        Button("Abrir Acceso total al disco") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            List {
                ForEach(BrowserKind.allCases, id: \.self) { kind in
                    Section(kind.displayName) {
                        ForEach(model.detected.filter { $0.browser == kind }) { profile in
                            HStack {
                                Text(profile.name)
                                Text("\(profile.count) marcadores").foregroundStyle(.secondary)
                                Spacer()
                                Picker("", selection: selection(profile)) {
                                    Text("No sincronizar").tag("")
                                    ForEach(model.config.groups) { Text($0.name).tag($0.id) }
                                }
                                .frame(width: 200)
                            }
                        }
                    }
                }
            }
        }
        .onAppear { model.scan() }
    }

    private func add() {
        let name = newGroup.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        model.update { $0.groups.append(GroupConfig(name: name)) }
        newGroup = ""
    }

    private func selection(_ profile: DetectedProfile) -> Binding<String> {
        Binding {
            model.config.groups.first { $0.profiles.contains { $0.path == profile.path } }?.id ?? ""
        } set: { groupId in
            model.update { config in
                let existing = config.groups.flatMap(\.profiles).first { $0.path == profile.path }
                for i in config.groups.indices { config.groups[i].profiles.removeAll { $0.path == profile.path } }
                guard let i = config.groups.firstIndex(where: { $0.id == groupId }) else { return }
                var entry = ProfileConfig(browser: profile.browser, path: profile.path, name: profile.name)
                // Al cambiar de grupo se conserva el código ya pegado en la extensión.
                if let existing { entry.code = existing.code }
                config.groups[i].profiles.append(entry)
            }
        }
    }
}

struct ExtensionsView: View {
    @ObservedObject var model: AppModel
    @State private var downloading = false
    @State private var downloadError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox("Chrome y Edge (una vez por perfil)") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. En la ventana de ese perfil abre chrome://extensions o edge://extensions.")
                        Text("2. Activa «Modo de desarrollador» y pulsa «Cargar descomprimida».")
                        Text("3. Elige la carpeta «chromium», abre la extensión FavSync y pega el código del perfil.")
                        Button("Mostrar carpeta «chromium»") { reveal("chromium") }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox("Firefox") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. Descarga la extensión, ya firmada por Mozilla.")
                        Text("2. En cada perfil abre about:addons → ⚙ → «Instalar complemento desde archivo».")
                        Text("3. Elige el .xpi, abre la extensión FavSync y pega el código del perfil.")
                        HStack {
                            Button("Descargar extensión de Firefox", action: downloadFirefox).disabled(downloading)
                            if downloading { ProgressView().controlSize(.small) }
                        }
                        if let downloadError { Text(downloadError).foregroundStyle(.red) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(model.config.groups) { group in
                    GroupBox(group.name) {
                        ForEach(group.profiles) { profile in
                            HStack {
                                Circle().fill(model.status.connected.contains(profile.id) ? .green : .gray)
                                    .frame(width: 9, height: 9)
                                Text("\(profile.browser.displayName) · \(profile.name)")
                                Spacer()
                                Text(model.status.connected.contains(profile.id) ? "Conectado" : "Sin conectar")
                                    .foregroundStyle(.secondary)
                                Button("Copiar código") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(profile.code, forType: .string)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func downloadFirefox() {
        downloading = true
        downloadError = nil
        Task {
            do {
                let file = try await FirefoxExtension.download(to: model.extensionsFolder)
                NSWorkspace.shared.activateFileViewerSelecting([file])
            } catch {
                downloadError = "No se pudo descargar: \(error.localizedDescription)"
            }
            downloading = false
        }
    }

    private func reveal(_ flavor: String) {
        NSWorkspace.shared.activateFileViewerSelecting(
            [model.extensionsFolder.appendingPathComponent(flavor).appendingPathComponent("manifest.json")])
    }
}

struct StatusView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let error = model.status.error { Text(error).foregroundStyle(.red) }
            ForEach(model.status.pending) { pending in
                GroupBox {
                    HStack {
                        Text("\(pending.source) ha borrado \(pending.count) elementos. No se ha propagado.")
                        Spacer()
                        Button("Restaurarlos") { model.hub?.resolve(pending, apply: false) }
                        Button("Borrar en todos", role: .destructive) { model.hub?.resolve(pending, apply: true) }
                    }
                }
            }
            List {
                ForEach(model.config.groups) { group in
                    Section("\(group.name) — \(model.status.counts[group.id] ?? 0) marcadores") {
                        ForEach(group.profiles) { profile in
                            HStack {
                                Circle().fill(model.status.connected.contains(profile.id) ? .green : .gray)
                                    .frame(width: 9, height: 9)
                                Text("\(profile.browser.displayName) · \(profile.name)")
                                Spacer()
                                if let date = model.status.lastSync[profile.id] {
                                    Text("Sincronizado \(date.formatted(date: .omitted, time: .standard))")
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("Pendiente de la extensión o del navegador").foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                Section("Actividad") {
                    ForEach(model.status.events, id: \.self) { Text($0) }
                }
            }
            HStack {
                Toggle("Abrir al iniciar sesión", isOn: Binding(get: { model.loginItem }, set: { model.loginItem = $0 }))
                Spacer()
                Button("Sincronizar ahora") { model.hub?.syncNow() }
            }
        }
    }
}

struct BackupView: View {
    @ObservedObject var model: AppModel
    @State private var backup: BackupFile?
    @State private var source = ""
    @State private var group = ""
    @State private var replace = false
    @State private var confirm = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox("Hacer copia") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Guarda los marcadores de los perfiles elegidos, en JSON (para FavSync) y HTML (para cualquier navegador).")
                    HStack {
                        Button("Hacer copia ahora") { save(nil) }
                        Button("Guardar en otra carpeta…") {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = true
                            panel.canChooseFiles = false
                            panel.canCreateDirectories = true
                            if panel.runModal() == .OK { save(panel.url) }
                        }
                        Button("Ver copias") { NSWorkspace.shared.open(model.storage.url("Copias")) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            GroupBox("Importar desde una copia") {
                VStack(alignment: .leading, spacing: 8) {
                    Button("Elegir marcadores.json…", action: choose)
                    if let backup {
                        Picker("Qué importar", selection: $source) {
                            ForEach(backup.sources) { Text($0.name).tag($0.name) }
                        }
                        Picker("En el grupo", selection: $group) {
                            ForEach(model.config.groups) { Text($0.name).tag($0.id) }
                        }
                        Toggle("Sustituir lo que haya (si no, solo se añade lo que falte)", isOn: $replace)
                        Button("Importar") { if replace { confirm = true } else { restore() } }
                            .disabled(source.isEmpty || group.isEmpty)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if let message { Text(message).textSelection(.enabled) }
        }
        .confirmationDialog("Los marcadores del grupo se sustituirán en todos sus navegadores y en la web.",
                            isPresented: $confirm) {
            Button("Sustituir", role: .destructive, action: restore)
        }
    }

    private func save(_ folder: URL?) {
        do {
            let file = try model.hub!.backupNow(to: folder)
            message = "Copia guardada en \(file.path)"
        } catch {
            message = "No se pudo hacer la copia: \(error.localizedDescription)"
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.directoryURL = model.storage.url("Copias")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            backup = try Backup.read(url)
            source = backup?.sources.first?.name ?? ""
            group = model.config.groups.first?.id ?? ""
            message = nil
        } catch {
            backup = nil
            message = "Ese archivo no es una copia de FavSync."
        }
    }

    private func restore() {
        guard let item = backup?.sources.first(where: { $0.name == source }) else { return }
        model.hub?.restore(item, into: group, replace: replace)
        message = "Importado. Los navegadores conectados se actualizan ahora."
    }
}

struct ServerView: View {
    @ObservedObject var model: AppModel
    @State private var url = ""
    @State private var user = ""
    @State private var password = ""
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Opcional. La web guarda una copia de cada grupo y permite editarlos desde cualquier equipo de tu red.")
            if let server = model.config.server {
                Text("Conectado a \(server.url)")
                switch model.status.serverOK {
                case true: Text("Sincronizando").foregroundStyle(.green)
                case false: Text(model.status.error ?? "Sin conexión").foregroundStyle(.red)
                default: Text("Comprobando…").foregroundStyle(.secondary)
                }
                HStack {
                    Button("Abrir la web") { if let link = URL(string: server.url) { NSWorkspace.shared.open(link) } }
                    Button("Desconectar") { model.update { $0.server = nil } }
                }
            } else {
                Form {
                    TextField("Dirección", text: $url, prompt: Text("http://tu-servidor:8710"))
                    TextField("Usuario", text: $user)
                    SecureField("Contraseña (mínimo 8 caracteres)", text: $password)
                }
                .frame(maxWidth: 460)
                Text("La primera vez, este usuario y contraseña se crean en el servidor.").foregroundStyle(.secondary)
                Button("Conectar", action: connect).disabled(busy || user.isEmpty || password.count < 8)
            }
            if let message { Text(message).foregroundStyle(.red) }
        }
    }

    private func connect() {
        busy = true
        message = nil
        Task {
            do {
                let server = try await ServerClient.login(url: url, user: user, password: password)
                model.update { $0.server = server }
                password = ""
                model.hub?.syncNow()
            } catch {
                message = error.localizedDescription
            }
            busy = false
        }
    }
}
