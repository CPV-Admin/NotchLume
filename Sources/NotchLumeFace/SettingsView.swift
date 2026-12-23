import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

enum Section: String, CaseIterable, Identifiable {
    case face = "Rosto", apps = "Apps bloqueadas", presence = "Presença", sudo = "sudo", lock = "Ecrã bloqueado", general = "Geral"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .face: return "faceid"
        case .apps: return "lock.app.dashed"
        case .presence: return "figure.walk.departure"
        case .sudo: return "terminal"
        case .lock: return "lock.display"
        case .general: return "gearshape"
        }
    }
}

struct SettingsView: View {
    @State private var section: Section? = .face

    var body: some View {
        NavigationSplitView {
            List(Section.allCases, selection: $section) { s in
                Label(s.rawValue, systemImage: s.symbol).tag(s)
            }
            .navigationSplitViewColumnWidth(190)
        } detail: {
            ScrollView {
                Group {
                    switch section ?? .face {
                    case .face: FacePane()
                    case .apps: AppsPane()
                    case .presence: PresencePane()
                    case .sudo: SudoPane()
                    case .lock: LockPane()
                    case .general: GeneralPane()
                    }
                }
                .padding(28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 760, minHeight: 540)
    }
}

/// Cabeçalho de cada secção.
struct PaneHeader: View {
    var symbol: String
    var title: String
    var subtitle: String
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 26)).foregroundStyle(.tint)
                .frame(width: 48, height: 48).background(RoundedRectangle(cornerRadius: 12).fill(.tint.opacity(0.15)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title2.bold())
                Text(subtitle).foregroundStyle(.secondary)
            }
        }
        .padding(.bottom, 8)
    }
}

struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.06)))
    }
}

// MARK: - Rosto

struct FacePane: View {
    @StateObject private var model = EnrollmentModel()
    @ObservedObject private var store = ProfileStore.shared
    @ObservedObject private var engine = FaceEngine.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PaneHeader(symbol: "faceid", title: "O teu rosto",
                       subtitle: "Regista uma ou mais aparências: com e sem óculos, barba, chapéu…")

            Card {
                HStack(alignment: .top, spacing: 18) {
                    ZStack {
                        Circle().fill(Color.black).frame(width: 170, height: 170)
                        if model.running, let session = engine.session {
                            CameraPreview(session: session).frame(width: 170, height: 170).clipShape(Circle())
                        } else {
                            Image(systemName: "faceid").font(.system(size: 54)).foregroundStyle(.white.opacity(0.3))
                        }
                        SectorTicks(sectors: model.sectors, centreDone: model.progress >= 1, active: model.running)
                    }
                    .frame(width: 230, height: 230)

                    VStack(alignment: .leading, spacing: 10) {
                        switch model.phase {
                        case .idle:
                            Text(store.isEnrolled ? "Adicionar aparência" : "Registar o rosto").font(.headline)
                            TextField("Nome (ex.: Com óculos)", text: $model.name).textFieldStyle(.roundedBorder).frame(width: 220)
                            Text("Boa luz, só tu em frente à câmara. Demora ~20 s.").font(.caption).foregroundStyle(.secondary)
                            Button(store.isEnrolled ? "Adicionar" : "Começar") { model.begin() }
                                .buttonStyle(.borderedProminent).controlSize(.large)
                        case .capturing, .calibrating, .liveness:
                            Text(model.instruction).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                                .contentTransition(.opacity).animation(.easeInOut, value: model.instruction)
                            Button("Cancelar") { model.cancel() }
                        case .done(let m):
                            Label(m, systemImage: "checkmark.seal.fill").foregroundStyle(.green).font(.headline)
                            Button("OK") { model.phase = .idle }
                        case .failed(let m):
                            Label(m, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            Button("Voltar") { model.phase = .idle }
                        }
                    }
                    Spacer(minLength: 0)
                }
            }

            if let p = store.profile {
                Card {
                    HStack {
                        Text("Aparências").font(.headline)
                        Spacer()
                        Button("Testar agora") {
                            Authenticator.shared.request(title: "Teste") { _ in }
                        }
                        .disabled(model.running)
                    }
                    ForEach(p.appearances) { a in
                        HStack {
                            Image(systemName: "person.fill.viewfinder").foregroundStyle(.tint)
                            VStack(alignment: .leading) {
                                Text(a.name).fontWeight(.medium)
                                Text("\(a.templates.count) amostras · \(a.created.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) { store.remove(a.id) } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless)
                        }
                        .padding(.vertical, 2)
                    }
                    Text(String(format: "Limite de semelhança: %.3f (mais baixo = mais exigente)", p.threshold))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Apps

struct AppsPane: View {
    @ObservedObject private var settings = Settings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PaneHeader(symbol: "lock.app.dashed", title: "Apps bloqueadas",
                       subtitle: "Ao abrir uma destas apps, o ecrã fica desfocado até o notch confirmar o teu rosto.")
            Card {
                if settings.lockedApps.isEmpty {
                    Text("Nenhuma app bloqueada.").foregroundStyle(.secondary)
                }
                ForEach(settings.lockedApps, id: \.self) { id in
                    HStack(spacing: 12) {
                        Image(nsImage: AppInfo.icon(id)).resizable().frame(width: 32, height: 32)
                        Text(AppInfo.name(id)).fontWeight(.medium)
                        Spacer()
                        Button(role: .destructive) { settings.lockedApps.removeAll { $0 == id } } label: { Image(systemName: "minus.circle.fill") }
                            .buttonStyle(.borderless)
                    }
                }
                Button { addApp() } label: { Label("Adicionar app…", systemImage: "plus") }
                    .buttonStyle(.borderedProminent)
            }
            Text("Voltam a ficar bloqueadas quando o Mac bloqueia ou adormece.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier, id != Bundle.main.bundleIdentifier, !settings.lockedApps.contains(id) {
                settings.lockedApps.append(id)
            }
        }
    }
}

enum AppInfo {
    static func url(_ id: String) -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) }
    static func icon(_ id: String) -> NSImage {
        url(id).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil)!
    }
    static func name(_ id: String) -> String {
        url(id).map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? id
    }
}

// MARK: - Presença

struct PresencePane: View {
    @ObservedObject private var settings = Settings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PaneHeader(symbol: "figure.walk.departure", title: "Presença",
                       subtitle: "O notch repara se estás ao Mac — e se mais alguém está a olhar.")
            Card {
                Toggle(isOn: $settings.awayLock) {
                    VStack(alignment: .leading) {
                        Text("Bloquear o Mac quando sais").fontWeight(.medium)
                        Text("Quando deixas de mexer no Mac, a câmara espreita de vez em quando. Se não te vir, bloqueia.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                if settings.awayLock {
                    HStack {
                        Text("Bloquear após")
                        Slider(value: $settings.awaySeconds, in: 15...180, step: 15).frame(width: 220)
                        Text("\(Int(settings.awaySeconds)) s").monospacedDigit()
                    }
                }
            }
            Card {
                Toggle(isOn: $settings.peekShield) {
                    VStack(alignment: .leading) {
                        Text("Esconder o ecrã se alguém espreitar").fontWeight(.medium)
                        Text("A cada 8 s, a câmara liga ~1,5 s. Se vir outra pessoa, desfoca o ecrã.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
            }
            Text("A luz verde da câmara acende por instantes em cada verificação. Nada é gravado nem sai do Mac.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - sudo

struct SudoPane: View {
    @State private var installed = SudoBridge.isInstalled
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PaneHeader(symbol: "terminal", title: "sudo com o rosto",
                       subtitle: "No Terminal, o sudo pergunta no notch em vez de pedir a palavra-passe.")
            Card {
                HStack {
                    Label(installed ? "Ativo" : "Inativo", systemImage: installed ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(installed ? .green : .secondary).font(.headline)
                    Spacer()
                    Button(installed ? "Desativar" : "Ativar") { toggle() }.buttonStyle(.borderedProminent)
                }
                Text("Se o rosto falhar ou cancelares, o sudo pede a palavra-passe como sempre. Não funciona por SSH.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Experimenta:  sudo -k && sudo true").font(.system(.body, design: .monospaced)).textSelection(.enabled)
                if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .onAppear { installed = SudoBridge.isInstalled }
    }

    private func toggle() {
        guard let script = Bundle.main.path(forResource: "facenotch-sudo", ofType: "sh") else { message = "Script em falta."; return }
        do {
            message = try AdminRunner.run(script, [installed ? "disable" : "enable"])
        } catch {
            message = error.localizedDescription
        }
        installed = SudoBridge.isInstalled
    }
}

// MARK: - Ecrã bloqueado

struct LockPane: View {
    @ObservedObject private var settings = Settings.shared
    @State private var password = ""
    @State private var hasPassword = LoginKeychain.hasPassword
    @State private var axOK = LockUnlocker.accessibilityOK
    @State private var message = ""
    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PaneHeader(symbol: "lock.display", title: "Desbloquear o ecrã",
                       subtitle: "Com o Mac bloqueado, mexe no rato, olha para a câmara e pisca os olhos.")
            Card {
                Toggle("Desbloquear o ecrã com o rosto", isOn: $settings.screenUnlock).toggleStyle(.switch).font(.headline)
                Text("Quando mexes no rato ou no teclado com o Mac bloqueado, a FaceNotch procura o teu rosto. Se te reconhecer e piscares os olhos, escreve a tua palavra-passe e entra.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Card {
                Label("1. Permissão de Acessibilidade", systemImage: axOK ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(axOK ? .green : .primary).font(.headline)
                if !axOK {
                    Text("Precisa dela para escrever no ecrã de bloqueio.").font(.caption).foregroundStyle(.secondary)
                    Button("Abrir Acessibilidade…") {
                        LockUnlocker.askAccessibility()
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    }
                }
            }
            Card {
                Label("2. A tua palavra-passe do Mac", systemImage: hasPassword ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(hasPassword ? .green : .primary).font(.headline)
                Text(FaceAdmin.shared.passwordNote)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    SecureField(hasPassword ? "Guardada — escreve para mudar" : "Palavra-passe", text: $password)
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 260).onSubmit(save)
                    Button("Guardar", action: save).disabled(password.isEmpty)
                    if hasPassword { Button("Apagar", role: .destructive) { FaceAdmin.shared.deletePassword(); hasPassword = false } }
                }
                if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
            }
            Text("Atenção: é mais cómodo, mas menos seguro do que o Touch ID. Quem for muito parecido contigo pode conseguir entrar.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .onReceive(poll) { _ in axOK = LockUnlocker.accessibilityOK }
        .onAppear { LoginKeychain.refresh { hasPassword = LoginKeychain.hasPassword } }
    }

    private func save() {
        guard !password.isEmpty else { return }
        if !LoginKeychain.verify(password) { message = "Palavra-passe errada."; return }
        message = LoginKeychain.save(password) ? "Guardada." : "Não foi possível guardar."
        password = ""
        hasPassword = LoginKeychain.hasPassword
        if hasPassword { settings.screenUnlock = true }
    }
}

// MARK: - Geral

struct GeneralPane: View {
    @ObservedObject private var settings = Settings.shared
    @State private var confirmRemove = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PaneHeader(symbol: "gearshape", title: "Geral", subtitle: "Módulo Rosto do NotchLume")
            Card {
                Toggle(isOn: $settings.flashCheck) {
                    VStack(alignment: .leading) {
                        Text("Flash de cores contra vídeos e fotos (experimental)").fontWeight(.medium)
                        Text("O ecrã pisca cores durante a verificação e confirma que se refletem no teu rosto.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.toggleStyle(.switch)
            }
            Card {
                Text("Remover os dados do rosto").font(.headline)
                Text("Apaga o teu rosto, a palavra-passe guardada para o ecrã bloqueado e o sudo com o rosto. O NotchLume continua instalado.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Remover dados do rosto…", role: .destructive) { confirmRemove = true }
            }
        }
        .confirmationDialog("Remover os dados do rosto?", isPresented: $confirmRemove) {
            Button("Remover", role: .destructive) { remove() }
        }
    }

    private func remove() {
        FaceAdmin.shared.deletePassword()
        ProfileStore.shared.reset()
        if let script = Bundle.main.path(forResource: "rosto-remover", ofType: "sh") {
            _ = try? AdminRunner.run(script, [])
        }
    }
}

/// Executa um comando como administrador (o macOS pede a palavra-passe ou o Touch ID).
enum AdminRunner {
    static func run(_ tool: String, _ args: [String]) throws -> String {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let shell = ([tool] + args).map(q).joined(separator: " ")
        let escaped = shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        var error: NSDictionary?
        let result = NSAppleScript(source: "do shell script \"\(escaped)\" with administrator privileges")?.executeAndReturnError(&error)
        if let error {
            throw NSError(domain: "FaceNotch", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: error[NSAppleScript.errorMessage] as? String ?? "Erro"])
        }
        return result?.stringValue ?? ""
    }
}


/// Traços radiais à volta da câmara (estilo Face ID): acendem por setor à medida que cada ângulo é captado.
struct SectorTicks: View {
    var sectors: [Double]
    var centreDone: Bool
    var active: Bool
    private let count = 64

    var body: some View {
        ZStack {
            ForEach(0..<count, id: \.self) { i in
                let phi = Double(i) / Double(count) * 2 * .pi          // 0 = direita do ecrã, sentido anti-horário
                let lit = active && (centreDone || litFor(phi))
                Capsule()
                    .fill(lit ? Color.green : Color.white.opacity(0.22))
                    .frame(width: 3, height: lit ? 16 : 11)
                    .offset(y: -102)
                    .rotationEffect(.radians(.pi / 2 - phi))
                    .animation(.easeOut(duration: 0.25), value: lit)
            }
        }
    }

    /// A pré-visualização é espelhada: a esquerda do utilizador aparece à esquerda do ecrã.
    private func litFor(_ phi: Double) -> Bool {
        let a = atan2(sin(phi), -cos(phi))                 // ângulo no referencial (esquerda do utilizador, cima)
        let norm = a < 0 ? a + 2 * .pi : a
        let sector = Int((norm / (.pi / 4)).rounded()) % 8
        return sectors.indices.contains(sector) && sectors[sector] >= 1
    }
}
