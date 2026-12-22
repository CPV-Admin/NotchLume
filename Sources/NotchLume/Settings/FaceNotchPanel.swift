import AppKit
import NotchLumeFace
import SwiftUI

/// Abas do FaceNotch: as mesmas seis da janela grande, agora dentro do notch.
enum FaceTab: String, CaseIterable, Identifiable, SettingsTabItem {
    case face, apps, presence, sudo, lock, general
    var id: String { rawValue }
    /// Título curto para caber na barra; o nome completo vai no rótulo de acessibilidade.
    var title: String {
        switch self {
        case .face: return "Rosto"
        case .apps: return "Apps"
        case .presence: return "Presença"
        case .sudo: return "sudo"
        case .lock: return "Ecrã"
        case .general: return "Geral"
        }
    }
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

/// FaceNotch dentro do notch: cabeçalho com «Voltar», abas e conteúdo com scroll.
struct FaceNotchPanel: View {
    @Binding var tab: FaceTab
    let accent: Color
    var onBack: () -> Void
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "faceid")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(accent)
                Text("FaceNotch")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: onBack) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.system(size: 9.5, weight: .bold))
                        Text("Voltar").font(.system(size: 12, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(Color.white.opacity(0.85))
                    .padding(.horizontal, 11)
                    .frame(height: 26)
                    .background(Capsule().fill(Color.white.opacity(0.1)))
                    .contentShape(Capsule())
                }
                .buttonStyle(PressableStyle())
                .keyboardShortcut(.cancelAction)
                .help("Voltar ao menu (Esc)")
            }
            SettingsTabBar(selection: $tab)
                .frame(maxWidth: .infinity)
            ScrollView(.vertical) {
                Group {
                    if !settings.moduleFace {
                        VStack(spacing: 12) {
                            SGroup("Rosto desligado") {
                                SToggle("Ligar o Rosto", symbol: "faceid",
                                        subtitle: "A câmara só liga quando é preciso.", isOn: $settings.moduleFace)
                            }
                            SNote("Liga o Rosto para registar o teu rosto e desbloquear apps, o sudo e o ecrã.")
                        }
                    } else {
                    switch tab {
                    case .face: FaceEnrollPane()
                    case .apps: FaceAppsPane()
                    case .presence: FacePresencePane()
                    case .sudo: FaceSudoPane()
                    case .lock: FaceLockPane()
                    case .general: FaceGeneralPane()
                    }
                    }
                }
                .id(tab)
                .transition(.opacity)
                .padding(.trailing, 8)
                .padding(.bottom, 4)
            }
            .scrollIndicators(.automatic)
            .frame(maxHeight: .infinity)
        }
        .environment(\.settingsAccent, accent)
        .animation(.easeOut(duration: 0.18), value: tab)
        .onAppear { FaceAdmin.shared.refreshStatus() }
    }
}

// MARK: - Rosto

private struct FaceEnrollPane: View {
    @ObservedObject private var admin = FaceAdmin.shared
    @Environment(\.settingsAccent) private var accent

    var body: some View {
        VStack(spacing: 12) {
            SGroup("O teu rosto") {
                HStack(alignment: .center, spacing: 16) {
                    FaceEnrollRing(size: 138)
                    VStack(alignment: .leading, spacing: 8) {
                        switch admin.enrollStage {
                        case .idle:
                            Text(admin.isEnrolled ? "Adicionar aparência" : "Registar o rosto")
                                .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                            TextField("Nome", text: Binding(get: { admin.enrollName }, set: { admin.enrollName = $0 }),
                                      prompt: Text("Ex.: Com óculos"))
                                .textFieldStyle(.roundedBorder).controlSize(.small).frame(maxWidth: 220)
                            Text("Regista uma ou mais aparências (com e sem óculos, barba, chapéu…). Boa luz, só tu em frente à câmara. Demora cerca de 20 s.")
                                .font(.system(size: 10.5)).foregroundStyle(Color.white.opacity(0.5))
                                .fixedSize(horizontal: false, vertical: true)
                            SButton(title: admin.isEnrolled ? "Adicionar" : "Começar", symbol: "faceid", prominent: true) {
                                admin.beginEnrollment()
                            }
                        case .running:
                            Text(admin.enrollInstruction)
                                .font(.system(size: 15, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                                .fixedSize(horizontal: false, vertical: true)
                            ProgressView(value: min(max(admin.enrollProgress, 0), 1)).tint(accent).frame(maxWidth: 220)
                            SButton(title: "Cancelar") { admin.cancelEnrollment() }
                        case .done:
                            Label(admin.enrollMessage, systemImage: "checkmark.seal.fill")
                                .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.green)
                                .fixedSize(horizontal: false, vertical: true)
                            SButton(title: "OK") { admin.dismissEnrollment() }
                        case .failed:
                            Label(admin.enrollMessage, systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 12)).foregroundStyle(Color.orange)
                                .fixedSize(horizontal: false, vertical: true)
                            SButton(title: "Voltar") { admin.dismissEnrollment() }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 8)
                .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1) }
            }
            if admin.isEnrolled {
                SGroup("Aparências") {
                    ForEach(admin.appearances) { a in
                        SRow(title: a.name, symbol: "person.fill.viewfinder",
                             subtitle: "\(a.samples) amostras · \(a.created.formatted(.dateTime.day().month(.abbreviated).year().hour().minute().locale(Locale(identifier: "pt_PT"))))") {
                            Button { admin.removeAppearance(a.id) } label: {
                                Image(systemName: "trash").font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color(red: 1, green: 0.45, blue: 0.45))
                                    .frame(width: 28, height: 26)
                                    .background(Capsule().fill(Color.white.opacity(0.1)))
                            }
                            .buttonStyle(PressableStyle())
                            .help("Remover esta aparência")
                            .accessibilityLabel("Remover \(a.name)")
                        }
                    }
                    SRow(title: "Testar agora", symbol: "checkmark.shield",
                         subtitle: admin.threshold.map { String(format: "Limite de semelhança: %.3f (mais baixo = mais exigente)", $0) }) {
                        SButton(title: "Testar") { admin.testFace() }
                            .disabled(admin.enrollStage == .running)
                    }
                }
            }
        }
        .onDisappear { if admin.enrollStage == .running { admin.cancelEnrollment() } }
    }
}

// MARK: - Apps bloqueadas

private struct FaceAppsPane: View {
    @ObservedObject private var admin = FaceAdmin.shared

    var body: some View {
        VStack(spacing: 12) {
            SGroup("Apps bloqueadas") {
                if admin.lockedApps.isEmpty {
                    SRow(title: "Nenhuma app bloqueada", symbol: "lock.open") { EmptyView() }
                }
                ForEach(admin.lockedApps, id: \.self) { id in
                    HStack(spacing: 10) {
                        Image(nsImage: admin.appIcon(id)).resizable().frame(width: 24, height: 24)
                            .accessibilityHidden(true)
                        Text(admin.appName(id)).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white)
                        Spacer(minLength: 8)
                        Button { admin.removeLockedApp(id) } label: {
                            Image(systemName: "minus.circle.fill").font(.system(size: 15))
                                .foregroundStyle(Color(red: 1, green: 0.45, blue: 0.45))
                        }
                        .buttonStyle(PressableStyle())
                        .help("Deixar de bloquear")
                        .accessibilityLabel("Deixar de bloquear \(admin.appName(id))")
                    }
                    .padding(.vertical, 7).frame(minHeight: 38)
                    .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1) }
                }
                SRow(title: "Adicionar app…", symbol: "plus.app") {
                    SButton(title: "Escolher", symbol: "plus", prominent: true) { admin.addLockedApps() }
                }
            }
            SNote("Ao abrir uma destas apps, o ecrã fica desfocado até o notch confirmar o teu rosto. Voltam a ficar bloqueadas quando o Mac bloqueia ou adormece.")
        }
    }
}

// MARK: - Presença

private struct FacePresencePane: View {
    @ObservedObject private var admin = FaceAdmin.shared

    var body: some View {
        VStack(spacing: 12) {
            SGroup("Presença") {
                SToggle("Bloquear o Mac quando sais", symbol: "figure.walk.departure",
                        subtitle: "Quando deixas de mexer no Mac, a câmara espreita de vez em quando. Se não te vir, bloqueia.",
                        isOn: Binding(get: { admin.awayLock }, set: { admin.awayLock = $0 }))
                if admin.awayLock {
                    SStepper(title: "Bloquear após", value: Binding(get: { admin.awaySeconds }, set: { admin.awaySeconds = $0 }),
                             range: 15...180, step: 15, unit: "s", symbol: "timer")
                }
                SToggle("Esconder o ecrã se alguém espreitar", symbol: "eye.slash",
                        subtitle: "A cada 8 s, a câmara liga cerca de 1,5 s. Se vir outra pessoa, desfoca o ecrã.",
                        isOn: Binding(get: { admin.peekShield }, set: { admin.peekShield = $0 }))
            }
            SNote("A luz verde da câmara acende por instantes em cada verificação. Nada é gravado nem sai do Mac.")
        }
    }
}

// MARK: - sudo

private struct FaceSudoPane: View {
    @ObservedObject private var admin = FaceAdmin.shared
    @State private var message = ""

    var body: some View {
        VStack(spacing: 12) {
            SGroup("sudo com o rosto") {
                SRow(title: admin.sudoActive ? "Ativo" : "Inativo",
                     symbol: admin.sudoActive ? "checkmark.circle.fill" : "circle",
                     subtitle: "No Terminal, o sudo pergunta no notch em vez de pedir a palavra-passe.") {
                    SButton(title: admin.sudoActive ? "Desativar" : "Ativar", prominent: !admin.sudoActive) {
                        message = admin.toggleSudo()
                    }
                }
                SRow(title: "Experimenta", symbol: "terminal") {
                    Text("sudo -k && sudo true")
                        .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Color.white.opacity(0.85))
                        .textSelection(.enabled)
                }
            }
            SNote("Se o rosto falhar ou cancelares, o sudo pede a palavra-passe como sempre. Não funciona por SSH.")
            if !message.isEmpty { SNote(message) }
        }
        .onAppear { admin.refreshStatus() }
    }
}

// MARK: - Ecrã bloqueado

private struct FaceLockPane: View {
    @ObservedObject private var admin = FaceAdmin.shared
    @State private var password = ""
    @State private var message = ""
    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 12) {
            SGroup("Desbloquear o ecrã") {
                SToggle("Desbloquear o ecrã com o rosto", symbol: "lock.open.display",
                        subtitle: "Com o Mac bloqueado, mexe no rato, olha para a câmara e pisca os olhos. Se te reconhecer, escreve a palavra-passe e entra.",
                        isOn: Binding(get: { admin.screenUnlock }, set: { admin.screenUnlock = $0 }))
            }
            SGroup("1. Permissão de Acessibilidade") {
                SRow(title: admin.accessibilityOK ? "Concedida" : "Em falta",
                     symbol: admin.accessibilityOK ? "checkmark.circle.fill" : "circle",
                     subtitle: admin.accessibilityOK ? nil : "Precisa dela para escrever no ecrã de bloqueio.") {
                    if !admin.accessibilityOK { SButton(title: "Abrir Acessibilidade…") { admin.askAccessibility() } }
                }
            }
            SGroup("2. A tua palavra-passe do Mac") {
                SRow(title: admin.hasPassword ? "Guardada" : "Por guardar",
                     symbol: admin.hasPassword ? "checkmark.circle.fill" : "circle",
                     subtitle: "Fica no teu Porta-chaves, neste Mac. Muda-a aqui se mudares a do Mac.") {
                    if admin.hasPassword { SButton(title: "Apagar", destructive: true) { admin.deletePassword(); message = "" } }
                }
                SRow(title: "Palavra-passe", symbol: "key") {
                    HStack(spacing: 6) {
                        SecureField("", text: $password,
                                    prompt: Text(admin.hasPassword ? "Escreve para mudar" : "Palavra-passe"))
                            .textFieldStyle(.roundedBorder).controlSize(.small).frame(width: 170)
                            .onSubmit(save)
                        SButton(title: "Guardar", prominent: true, action: save)
                            .disabled(password.isEmpty)
                    }
                }
                if !message.isEmpty { SNote(message) }
            }
            SNote("Atenção: é mais cómodo, mas menos seguro do que o Touch ID. Quem for muito parecido contigo pode conseguir entrar.",
                  warning: true)
        }
        .onReceive(poll) { _ in admin.refreshStatus() }
    }

    private func save() {
        message = admin.savePassword(password)
        password = ""
    }
}

// MARK: - Geral

private struct FaceGeneralPane: View {
    @ObservedObject private var admin = FaceAdmin.shared
    @State private var confirming = false

    var body: some View {
        VStack(spacing: 12) {
            SGroup("Geral") {
                SToggle("Flash de cores contra vídeos e fotos (experimental)", symbol: "sparkles",
                        subtitle: "O ecrã pisca cores durante a verificação e confirma que se refletem no teu rosto.",
                        isOn: Binding(get: { admin.flashCheck }, set: { admin.flashCheck = $0 }))
            }
            SGroup("Remover os dados do rosto") {
                SRow(title: "Apagar tudo", symbol: "trash",
                     subtitle: "Apaga o teu rosto, a palavra-passe guardada para o ecrã bloqueado e o sudo com o rosto. O NotchLume continua instalado.") {
                    if confirming {
                        HStack(spacing: 6) {
                            SButton(title: "Cancelar") { confirming = false }
                            SButton(title: "Remover", destructive: true) { admin.removeAllData(); confirming = false }
                        }
                    } else {
                        SButton(title: "Remover dados…", destructive: true) { confirming = true }
                    }
                }
            }
        }
    }
}
