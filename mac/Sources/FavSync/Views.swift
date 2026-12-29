import AppKit
import FavSyncCore
import SwiftUI
import UniformTypeIdentifiers

enum Page: String, CaseIterable, Identifiable {
    case status, profiles, extensions, backup, server
    var id: String { rawValue }

    var title: String {
        switch self {
        case .status: "Resumen"
        case .profiles: "Perfiles"
        case .extensions: "Extensiones"
        case .backup: "Copias"
        case .server: "Servidor"
        }
    }

    var symbol: String {
        switch self {
        case .status: "arrow.triangle.2.circlepath"
        case .profiles: "person.2"
        case .extensions: "puzzlepiece.extension"
        case .backup: "clock.arrow.circlepath"
        case .server: "server.rack"
        }
    }

    @MainActor @ViewBuilder
    func content(_ model: AppModel) -> some View {
        switch self {
        case .status: StatusView(model: model)
        case .profiles: ProfilesView(model: model)
        case .extensions: ExtensionsView(model: model)
        case .backup: BackupView(model: model)
        case .server: ServerView(model: model)
        }
    }
}

struct RootView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if let error = model.startupError {
            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 40)).foregroundStyle(.orange)
                Text("FavSync no ha podido arrancar").font(.title2.bold())
                Text(error).textSelection(.enabled).multilineTextAlignment(.center)
            }
            .padding(30)
            .glassEffect(.regular, in: .rect(cornerRadius: 24))
            .padding(30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Backdrop())
        } else if model.config.setupDone {
            MainView(model: model)
        } else {
            Wizard(model: model)
        }
    }
}

struct MainView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        NavigationSplitView {
            List(Page.allCases, selection: Binding(get: { model.page }, set: { model.page = $0 ?? .status })) { item in
                Label(item.title, systemImage: item.symbol)
                    .badge(item == .status ? model.status.pending.count : 0)
                    .padding(.vertical, 3)
                    .tag(item)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 34, height: 34)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("FavSync").font(.subheadline.bold())
                        Text(model.config.paused ? "En pausa" : "\(model.status.connected.count) conectados")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(12)
            }
        } detail: {
            ScrollView {
                GlassEffectContainer(spacing: 8) {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(model.page.title).font(.largeTitle.bold())
                        model.page.content(model)
                    }
                    .frame(maxWidth: 720, alignment: .leading)
                    .padding(24)
                    .frame(maxWidth: .infinity)
                }
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .background(Backdrop())
        }
    }
}

struct Wizard: View {
    @ObservedObject var model: AppModel
    @State private var step = 0
    private let steps: [(title: String, subtitle: String, page: Page?)] = [
        ("Elige navegadores y perfiles", "Crea grupos y decide qué perfiles comparten marcadores.", .profiles),
        ("Copia de seguridad", "Antes de sincronizar, guarda cómo están ahora.", .backup),
        ("Servidor web", "Para verlos y editarlos desde cualquier equipo de tu red.", .server),
        ("Instala la extensión", "Es lo que permite sincronizar con el navegador abierto.", .extensions),
        ("Todo listo", "FavSync se encarga a partir de ahora.", nil),
    ]

    private var blocked: Bool { step == 0 && model.config.groups.allSatisfy { $0.profiles.isEmpty } }

    var body: some View {
        ScrollView {
            GlassEffectContainer(spacing: 8) {
                VStack(spacing: 18) {
                    header
                    if let page = steps[step].page { page.content(model) } else { finish }
                }
                .frame(maxWidth: 720)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
            }
        }
        .id(step) // cada paso empieza arriba
        .scrollEdgeEffectStyle(.soft, for: .all)
        .safeAreaInset(edge: .bottom) { bar }
        .background(Backdrop())
    }

    private var header: some View {
        VStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72)
            Text(steps[step].title).font(.largeTitle.bold()).multilineTextAlignment(.center)
            Text(steps[step].subtitle).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(.bottom, 4)
    }

    private var bar: some View {
        HStack {
            Button("Atrás") { withAnimation { step -= 1 } }
                .buttonStyle(.glass)
                .opacity(step > 0 ? 1 : 0)
                .disabled(step == 0)
            Spacer()
            HStack(spacing: 7) {
                ForEach(steps.indices, id: \.self) { index in
                    Capsule()
                        .fill(index == step ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                        .frame(width: index == step ? 22 : 7, height: 7)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Paso \(step + 1) de \(steps.count)")
            Spacer()
            Button(step == steps.count - 1 ? "Terminar" : "Continuar") {
                if step == steps.count - 1 {
                    model.update { $0.setupDone = true }
                } else {
                    withAnimation { step += 1 }
                }
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(blocked)
        }
        .controlSize(.large)
        .padding(10)
        .glassEffect(.regular, in: .capsule)
        .frame(maxWidth: 720)
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }

    private var finish: some View {
        VStack(alignment: .leading, spacing: 14) {
            CardTitle(title: "En la barra de menús", symbol: "menubar.rectangle")
            Text("Sincroniza en cuanto añades, cambias o borras un marcador.")
            Toggle("Abrir FavSync al iniciar sesión", isOn: Binding(get: { model.loginItem }, set: { model.loginItem = $0 }))
                .toggleStyle(.switch)
            if let message = model.message { Text(message).foregroundStyle(.orange) }
        }
        .card()
        .onAppear { if !model.loginItem { model.loginItem = true } }
    }
}

struct StatusView: View {
    @ObservedObject var model: AppModel

    private var profiles: [ProfileConfig] { model.config.groups.flatMap(\.profiles) }
    private var connected: Int { profiles.filter { model.status.connected.contains($0.id) }.count }

    private var headline: (text: String, symbol: String, color: Color) {
        if model.config.paused { return ("Sincronización en pausa", "pause.circle.fill", .orange) }
        if !model.status.pending.isEmpty { return ("Necesita tu confirmación", "exclamationmark.triangle.fill", .orange) }
        if model.status.error != nil { return ("Hay un problema", "xmark.octagon.fill", .red) }
        if connected == 0 { return ("Esperando a los navegadores", "hourglass.circle.fill", .blue) }
        return ("Todo sincronizado", "checkmark.circle.fill", .green)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(systemName: headline.symbol)
                    .font(.system(size: 36))
                    .foregroundStyle(headline.color)
                    .contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline.text).font(.title2.bold())
                    Text(model.status.error ?? "\(connected) de \(profiles.count) perfiles conectados")
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer()
                Button(model.config.paused ? "Reanudar" : "Pausar") { model.update { $0.paused.toggle() } }
                    .buttonStyle(.glass)
                Button { model.hub?.syncNow() } label: { Label("Sincronizar", systemImage: "arrow.clockwise") }
                    .buttonStyle(.glassProminent)
            }
            .card(tint: headline.color)

            ForEach(model.status.pending) { pending in
                VStack(alignment: .leading, spacing: 10) {
                    CardTitle(title: "Borrado retenido", symbol: "exclamationmark.shield")
                    Text("\(pending.source) ha borrado \(pending.count) elementos. No se ha propagado.")
                    HStack {
                        Button("Restaurarlos") { model.hub?.resolve(pending, apply: false) }
                            .buttonStyle(.glassProminent)
                        Button("Borrar en todos", role: .destructive) { model.hub?.resolve(pending, apply: true) }
                            .buttonStyle(.glass)
                    }
                }
                .card(tint: .orange)
            }

            ForEach(model.config.groups) { group in
                VStack(alignment: .leading, spacing: 12) {
                    CardTitle(title: group.name, symbol: "folder",
                              detail: "\(model.status.counts[group.id] ?? 0) marcadores")
                    ForEach(group.profiles) { profile in
                        HStack(spacing: 12) {
                            BrowserIcon(kind: profile.browser)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(profile.name)
                                if let date = model.status.lastSync[profile.id] {
                                    Text("Sincronizado a las \(date.formatted(date: .omitted, time: .standard))")
                                        .font(.caption).foregroundStyle(.secondary)
                                } else {
                                    Text(profile.browser.displayName).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if model.status.connected.contains(profile.id) {
                                StatusPill(text: "Conectado", color: .green)
                            } else {
                                StatusPill(text: "Sin conectar", color: .gray)
                                Button("Cómo conectarlo") { model.page = .extensions }.buttonStyle(.glass)
                            }
                        }
                    }
                    if group.profiles.isEmpty { Text("Sin perfiles").foregroundStyle(.secondary) }
                }
                .card()
            }

            if !model.status.events.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    CardTitle(title: "Actividad", symbol: "list.bullet")
                    ForEach(Array(model.status.events.prefix(8).enumerated()), id: \.offset) { _, event in
                        Text(event).font(.callout).foregroundStyle(.secondary)
                    }
                }
                .card()
            }

            Toggle("Abrir FavSync al iniciar sesión", isOn: Binding(get: { model.loginItem }, set: { model.loginItem = $0 }))
                .toggleStyle(.switch)
                .padding(.horizontal, 6)
            if let message = model.message { Text(message).foregroundStyle(.orange) }
        }
    }
}

struct ProfilesView: View {
    @ObservedObject var model: AppModel
    @State private var newGroup = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                CardTitle(title: "Grupos", symbol: "folder.badge.plus")
                Text("Los perfiles del mismo grupo comparten marcadores. Los de grupos distintos no se mezclan.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    TextField("Nombre del grupo", text: $newGroup, prompt: Text("Personal, Trabajo…"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(add)
                    Button("Crear grupo", action: add)
                        .buttonStyle(.glassProminent)
                        .disabled(newGroup.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if !model.config.groups.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(model.config.groups) { group in chip(group) }
                        }
                    }
                }
            }
            .card()

            if !model.scanProblems.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    CardTitle(title: "macOS no deja leer los navegadores", symbol: "lock.shield")
                    ForEach(model.scanProblems, id: \.self) { Text($0).font(.callout).textSelection(.enabled) }
                    Text("Activa FavSync en Ajustes → Privacidad y seguridad → Acceso total al disco, y vuelve a abrir la app.")
                    Button("Abrir Acceso total al disco") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                    }
                    .buttonStyle(.glassProminent)
                }
                .card(tint: .orange)
            }

            ForEach(BrowserKind.allCases, id: \.self) { kind in
                let found = rows(kind)
                if !found.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            BrowserIcon(kind: kind)
                            Text(kind.displayName).font(.headline)
                            Spacer()
                            Text("\(found.count) perfiles").font(.subheadline).foregroundStyle(.secondary)
                        }
                        ForEach(found) { profile in
                            Divider()
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(profile.name)
                                    Text([profile.count.map { "\($0) marcadores" } ?? "Ahora no se puede leer", profile.account]
                                        .compactMap { $0 }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Picker("Grupo de \(profile.name)", selection: selection(profile)) {
                                    Text("No sincronizar").tag("")
                                    ForEach(model.config.groups) { Text($0.name).tag($0.id) }
                                }
                                .labelsHidden()
                                .fixedSize()
                            }
                        }
                    }
                    .card()
                }
            }

            HStack {
                if model.scanning { ProgressView("Buscando perfiles…").controlSize(.small) }
                Spacer()
                Button { model.scan() } label: { Label("Volver a buscar", systemImage: "magnifyingglass") }
                    .buttonStyle(.glass)
            }
        }
        .onAppear { model.scan() }
    }

    /// Los detectados más los asignados que no se han podido leer, para poder quitarlos siempre.
    private func rows(_ kind: BrowserKind) -> [DetectedProfile] {
        let detected = model.detected.filter { $0.browser == kind }
        let missing = model.config.groups.flatMap(\.profiles)
            .filter { profile in profile.browser == kind && !detected.contains { $0.path == profile.path } }
            .map { DetectedProfile(browser: kind, name: $0.name, path: $0.path, count: nil) }
        return detected + missing
    }

    private func chip(_ group: GroupConfig) -> some View {
        HStack(spacing: 6) {
            Text(group.name).fontWeight(.medium)
            Text("\(group.profiles.count)").foregroundStyle(.secondary)
            if group.profiles.isEmpty {
                Button { model.update { $0.groups.removeAll { $0.id == group.id } } } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Borrar el grupo \(group.name)")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.tint.opacity(0.14), in: Capsule())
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
    /// Perfil desplegado; `nil` = el primero sin conectar.
    @State private var opened: String?
    @State private var copied: String?
    @State private var downloading = false
    @State private var downloadError: String?

    private var profiles: [(group: GroupConfig, profile: ProfileConfig)] {
        model.config.groups.flatMap { group in group.profiles.map { (group, $0) } }
    }

    private var current: String? {
        opened ?? profiles.first { !model.status.connected.contains($0.profile.id) }?.profile.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                CardTitle(title: "Conecta cada perfil, uno a uno", symbol: "info.circle",
                          detail: "\(profiles.filter { model.status.connected.contains($0.profile.id) }.count) de \(profiles.count) conectados")
                Text("Cada perfil necesita tener la extensión instalada y **su propio código**. Hasta que pegues el código y pulses **Guardar** dentro de la extensión, el perfil no se conecta.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .card(tint: .blue)

            ForEach(profiles, id: \.profile.id) { entry in
                profileCard(entry.group, entry.profile)
            }
            if profiles.isEmpty {
                Text("Primero asigna perfiles a un grupo en «Perfiles».").card()
            }
        }
    }

    private func profileCard(_ group: GroupConfig, _ profile: ProfileConfig) -> some View {
        let connected = model.status.connected.contains(profile.id)
        let open = current == profile.id
        return VStack(alignment: .leading, spacing: 16) {
            Button {
                withAnimation { opened = open ? "" : profile.id }
            } label: {
                HStack(spacing: 12) {
                    BrowserIcon(kind: profile.browser)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(profile.browser.displayName) · perfil «\(profile.name)»").font(.headline)
                        Text("Grupo \(group.name)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    StatusPill(text: connected ? "Conectado" : "Sin conectar", color: connected ? .green : .orange)
                    Image(systemName: "chevron.down")
                        .rotationEffect(.degrees(open ? 180 : 0))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if open {
                Divider()
                if connected {
                    Label("Listo. Este perfil ya se sincroniza.", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
                if profile.browser == .firefox { firefoxSteps(profile) } else { chromiumSteps(profile) }
            }
        }
        .card()
    }

    private func chromiumSteps(_ profile: ProfileConfig) -> some View {
        let address = profile.browser == .edge ? "edge://extensions" : "chrome://extensions"
        let folder = model.extensionsFolder.appendingPathComponent("chromium").path
        return VStack(alignment: .leading, spacing: 16) {
            step(1, "Abre la página de extensiones",
                 "En una ventana de \(profile.browser.displayName) con el perfil «\(profile.name)», pega \(address) en la barra de direcciones.") {
                copyButton("Copiar dirección", address, "address-\(profile.id)")
            }
            step(2, "Carga la extensión",
                 "Activa «Modo de desarrollador» y pulsa «Cargar descomprimida». En la ventana que se abre pulsa ⇧⌘G, pega la ruta, pulsa Intro y acepta. No copies la carpeta a otro sitio: dejaría de actualizarse.") {
                copyButton("Copiar ruta de la carpeta", folder, "folder-\(profile.id)")
            }
            codeStep(profile, icon: "Pulsa el icono de la pieza de puzle, arriba a la derecha, y elige FavSync.")
        }
    }

    private func firefoxSteps(_ profile: ProfileConfig) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            step(1, "Descarga la extensión", "Viene firmada por Mozilla. Con una descarga vale para todos los perfiles.") {
                Button(action: downloadFirefox) { Label("Descargar extensión", systemImage: "arrow.down.circle") }
                    .buttonStyle(.glass)
                    .disabled(downloading)
                if downloading { ProgressView().controlSize(.small) }
            }
            if let downloadError { Text(downloadError).foregroundStyle(.red) }
            step(2, "Instálala en el perfil",
                 "En Firefox, con el perfil «\(profile.name)», abre about:addons, pulsa ⚙ → «Instalar complemento desde archivo» y elige el .xpi descargado.") {
                copyButton("Copiar dirección", "about:addons", "address-\(profile.id)")
            }
            codeStep(profile, icon: "Pulsa el icono de la pieza de puzle y elige FavSync.")
        }
    }

    @ViewBuilder
    private func codeStep(_ profile: ProfileConfig, icon: String) -> some View {
        step(3, "Pega el código y pulsa «Guardar»",
             "\(icon) Pega el código con ⌘V y pulsa el botón «Guardar». El código es solo para este perfil.") {
            copyButton("Copiar código", profile.code, "code-\(profile.id)", prominent: true)
        }
        Text("Sabrás que ha funcionado porque la extensión dirá «Conectado: \(profile.name)» y aquí aparecerá en verde.")
            .font(.callout).foregroundStyle(.secondary)
    }

    private func step(_ number: Int, _ title: String, _ detail: String,
                      @ViewBuilder actions: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.callout.bold())
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(.tint, in: Circle())
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(detail).fixedSize(horizontal: false, vertical: true)
                HStack { actions() }
            }
        }
    }

    @ViewBuilder
    private func copyButton(_ title: String, _ value: String, _ key: String, prominent: Bool = false) -> some View {
        let button = Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            copied = key
        } label: {
            Label(copied == key ? "Copiado" : title, systemImage: copied == key ? "checkmark" : "doc.on.doc")
        }
        if prominent { button.buttonStyle(.glassProminent) } else { button.buttonStyle(.glass) }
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
            VStack(alignment: .leading, spacing: 12) {
                CardTitle(title: "Hacer copia", symbol: "externaldrive.badge.plus")
                Text("Guarda los marcadores de los perfiles elegidos en JSON (para FavSync) y HTML (para cualquier navegador).")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Hacer copia ahora") { save(nil) }.buttonStyle(.glassProminent)
                    Button("En otra carpeta…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.canCreateDirectories = true
                        if panel.runModal() == .OK { save(panel.url) }
                    }.buttonStyle(.glass)
                    Spacer()
                    Button("Ver copias") { NSWorkspace.shared.open(model.storage.url("Copias")) }.buttonStyle(.glass)
                }
            }
            .card()

            VStack(alignment: .leading, spacing: 12) {
                CardTitle(title: "Importar desde una copia", symbol: "square.and.arrow.down")
                Button("Elegir marcadores.json…", action: choose).buttonStyle(.glass)
                if let backup {
                    Picker("Qué importar", selection: $source) {
                        ForEach(backup.sources) { Text($0.name).tag($0.name) }
                    }
                    Picker("En el grupo", selection: $group) {
                        ForEach(model.config.groups) { Text($0.name).tag($0.id) }
                    }
                    Toggle("Sustituir lo que haya (si no, solo se añade lo que falte)", isOn: $replace)
                    Button("Importar") { if replace { confirm = true } else { restore() } }
                        .buttonStyle(.glassProminent)
                        .disabled(source.isEmpty || group.isEmpty)
                }
            }
            .card()

            if let message {
                Text(message).textSelection(.enabled).card(tint: .blue)
            }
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
            if let server = model.config.server {
                HStack {
                    CardTitle(title: server.url, symbol: "server.rack")
                    switch model.status.serverOK {
                    case true: StatusPill(text: "Sincronizando", color: .green)
                    case false: StatusPill(text: "Sin conexión", color: .red)
                    default: StatusPill(text: "Comprobando…", color: .gray)
                    }
                }
                if model.status.serverOK == false, let error = model.status.error {
                    Text(error).foregroundStyle(.red)
                }
                HStack {
                    Button { if let link = URL(string: server.url) { NSWorkspace.shared.open(link) } } label: {
                        Label("Abrir la web", systemImage: "safari")
                    }
                    .buttonStyle(.glassProminent)
                    Button("Desconectar") { model.update { $0.server = nil } }.buttonStyle(.glass)
                }
            } else {
                CardTitle(title: "Conectar con tu servidor", symbol: "server.rack", detail: "Opcional")
                Grid(alignment: .leading, verticalSpacing: 10) {
                    GridRow {
                        Text("Dirección")
                        TextField("Dirección", text: $url, prompt: Text("http://tu-servidor:8710"))
                    }
                    GridRow {
                        Text("Usuario")
                        TextField("Usuario", text: $user, prompt: Text(""))
                    }
                    GridRow {
                        Text("Contraseña")
                        SecureField("Contraseña", text: $password, prompt: Text("Mínimo 8 caracteres"))
                    }
                }
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                Text("La primera vez, este usuario y contraseña se crean en el servidor.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Conectar", action: connect)
                        .buttonStyle(.glassProminent)
                        .disabled(busy || url.isEmpty || user.isEmpty || password.count < 8)
                    if busy { ProgressView().controlSize(.small) }
                }
            }
            if let message { Text(message).foregroundStyle(.red) }
        }
        .card()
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
