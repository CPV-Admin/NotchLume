import AppKit
import NotchLumeFace
import ServiceManagement
import SwiftUI

/// Definições: cabeçalho, separadores e conteúdo com scroll. Vive dentro do notch aberto
/// (com «Voltar») e, como reserva, numa janela normal (sem «Voltar»).
struct SettingsPanel: View {
    @Binding var tab: SettingsTab
    let accent: Color
    /// Só no notch: volta ao menu de energia.
    var onBack: (() -> Void)?

    @EnvironmentObject private var settings: SettingsStore
    @State private var previousIndex = 0

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(accent)
                Text("Definições do NotchLume")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let onBack {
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
                    .help("Voltar ao menu de energia (Esc)")
                }
            }
            SettingsTabBar(selection: $tab)
                .frame(maxWidth: .infinity)

            ScrollView(.vertical) {
                pane
                    .id(tab)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .offset(x: tab.index >= previousIndex ? 18 : -18)),
                        removal: .opacity))
                    .padding(.trailing, 8)
                    .padding(.bottom, 4)
            }
            .scrollIndicators(.automatic)
            .frame(maxHeight: .infinity)
        }
        .environment(\.settingsAccent, accent)
        .environment(\.colorScheme, .dark)
        .tint(accent)
        .onChange(of: tab) { old, _ in previousIndex = old.index }
    }

    @ViewBuilder private var pane: some View {
        switch tab {
        case .general: GeneralPane()
        case .appearance: AppearancePane()
        case .modules: ModulesPane()
        case .face: FaceTabPane()
        case .about: AboutPane()
        }
    }
}

private extension SettingsTab {
    var index: Int { SettingsTab.allCases.firstIndex(of: self) ?? 0 }
}

// MARK: - Geral

private struct GeneralPane: View {
    @EnvironmentObject private var settings: SettingsStore
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SGroup("Abrir o notch") {
                SToggle("Abrir ao passar o rato", symbol: "cursorarrow.motionlines", isOn: $settings.hoverToOpen)
                    .disabled(!settings.clickToOpen && settings.hoverToOpen)
                SSlider(title: "Atraso ao passar o rato", symbol: "hourglass", value: $settings.hoverDelay, range: 0...1, format: seconds)
                    .disabled(!settings.hoverToOpen)
                SToggle("Abrir com um clique", symbol: "cursorarrow.click", isOn: $settings.clickToOpen)
                    .disabled(!settings.hoverToOpen && settings.clickToOpen)
                SToggle("Abrir ao arrastar ficheiros para o notch", symbol: "tray.and.arrow.down", isOn: $settings.openOnFileDrag)
                SSlider(title: "Fechar depois de sair", symbol: "timer", value: $settings.collapseDelay, range: 0.05...2, format: seconds)
                SToggle("Vibração no trackpad ao abrir", symbol: "hand.tap", isOn: $settings.haptics)
            }
            SGroup("Arranque") {
                SToggle("Abrir o NotchLume ao iniciar sessão", symbol: "power.circle", isOn: Binding(
                    get: { launchAtLogin },
                    set: { setLaunchAtLogin($0) }
                ))
                if let loginError { SNote(loginError, warning: true) }
            }
        }
    }

    private func seconds(_ v: Double) -> String {
        v.formatted(.number.precision(.fractionLength(2))) + " s"
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "Não foi possível alterar: \(error.localizedDescription). Instala o NotchLume na pasta Aplicações e tenta outra vez."
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

// MARK: - Aparência

private struct AppearancePane: View {
    @EnvironmentObject private var settings: SettingsStore
    private let swatches = ["#8C7BFF", "#5CE1E6", "#7CF29A", "#FFB86B", "#FF6B9A", "#F5F5F7"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SGroup("Cores") {
                SRow(title: "Cor de destaque", symbol: "paintpalette") {
                    HStack(spacing: 8) {
                        ForEach(swatches, id: \.self) { hex in
                            Button { settings.accentHex = hex } label: {
                                Circle()
                                    .fill(Color(hex: hex) ?? .white)
                                    .frame(width: 18, height: 18)
                                    .overlay(Circle().strokeBorder(Color.white.opacity(settings.accentHex == hex ? 0.95 : 0.15), lineWidth: 2))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Cor \(hex)")
                            .accessibilityAddTraits(settings.accentHex == hex ? .isSelected : [])
                        }
                        // Roda de cores: um círculo por cima do seletor do sistema (que abre o painel de cores).
                        ZStack {
                            Circle()
                                .fill(AngularGradient(colors: [.red, .orange, .yellow, .green, .cyan, .blue, .purple, .red], center: .center))
                            Circle().strokeBorder(Color.white.opacity(0.2), lineWidth: 2)
                            ColorPicker("Outra cor", selection: Binding(
                                get: { settings.accentColor },
                                set: { settings.accentColor = $0 }
                            ), supportsOpacity: false)
                            .labelsHidden()
                            .opacity(0.02)
                            .scaleEffect(1.4)
                        }
                        .frame(width: 18, height: 18)
                        .clipShape(Circle())
                        .help("Escolher outra cor de destaque")
                    }
                }
                SToggle("Usar a cor da capa do álbum quando há música", symbol: "photo", isOn: $settings.useArtworkColor)
                SSlider(title: "Intensidade do brilho", symbol: "sparkle", value: $settings.glowIntensity, range: 0...1) {
                    "\(Int($0 * 100)) %"
                }
            }
            SGroup("Tamanho do notch aberto") {
                SSlider(title: "Largura", symbol: "arrow.left.and.right", value: $settings.expandedWidth, range: 480...820) { "\(Int($0)) pt" }
                SSlider(title: "Altura", symbol: "arrow.up.and.down", value: $settings.expandedHeight, range: 170...300) { "\(Int($0)) pt" }
            }
            SGroup("Notch fechado") {
                SToggle("Mostrar a música e o temporizador à volta do notch", symbol: "music.note", isOn: $settings.showLiveActivity)
                SToggle("Mostrar sempre a bateria quando uma app está em ecrã inteiro", symbol: "battery.100percent", isOn: $settings.fullscreenBattery)
                SToggle("Controlos da música ao lado do notch em ecrã inteiro", symbol: "playpause", isOn: $settings.fullscreenControls)
                SToggle("O notch cresce e brilha quando o rato se aproxima", symbol: "sparkles", isOn: $settings.notchProximity)
                SToggle("Barras da música ao ritmo real do som", symbol: "waveform", isOn: $settings.realVisualizer)
                SNote("Usa a captura de som do macOS só para medir o ritmo (nada é gravado). Enquanto toca música, o macOS mostra um ponto roxo na barra de menus.")
            }
            HStack { SButton(title: "Repor aparência", symbol: "arrow.counterclockwise") { settings.resetAppearance() }; Spacer() }
        }
    }
}

// MARK: - Módulos

private struct ModulesPane: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var nowPlaying: NowPlayingService
    @State private var showParcelGuide = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SGroup("Módulos") {
                SToggle("Música a tocar", symbol: "music.note", isOn: $settings.moduleMusic)
                SToggle("Saída de som", symbol: "hifispeaker.2", isOn: $settings.moduleAudioOutput)
                SToggle("Prateleira de ficheiros", symbol: "tray.full", isOn: $settings.moduleShelf)
                SToggle("Temporizador de foco", symbol: "timer", isOn: $settings.moduleFocus)
                SToggle("Notas rápidas", symbol: "note.text", isOn: $settings.moduleNotes)
                SToggle("Hoje: calendário, bateria, volume e brilho", symbol: "sun.max", isOn: $settings.moduleToday)
                SToggle("Volume: volume de cada app", symbol: "slider.vertical.3", isOn: $settings.moduleMixer)
                SToggle("Letra da música (LRCLIB)", symbol: "quote.bubble", isOn: $settings.moduleLyrics)
                SToggle("Brilho do notch ao ritmo da música", symbol: "waveform.path", isOn: $settings.moduleBeatGlow)
                SToggle("Olá ao desbloquear o Mac", symbol: "hand.wave", isOn: $settings.moduleGreeting)
                SToggle("Tempo passado em cada app (no Sistema)", symbol: "chart.bar", isOn: $settings.moduleAppUsage)
                SToggle("Espelho com a câmara", symbol: "web.camera", isOn: $settings.moduleMirror)
                SToggle("Fones por perto (Emparelhar/Ligar, bateria)", symbol: "earbuds", isOn: $settings.moduleBuds)
                SToggle("Partilha de ficheiros com o telemóvel (mesma rede)", symbol: "arrow.up.arrow.down.circle", isOn: $settings.moduleShare)
                SToggle("Rosto: desbloquear apps, sudo e ecrã com o rosto", symbol: "faceid",
                        subtitle: "A câmara só liga quando é preciso.", isOn: $settings.moduleFace)
                if settings.moduleFace {
                    SRow(title: "Rosto") {
                        HStack(spacing: 6) {
                            SButton(title: "Definições completas…") { FaceModule.shared.showSettings() }
                            SButton(title: "Testar") { FaceModule.shared.testFace() }
                            SButton(title: "Bloquear já") { FaceModule.shared.lockNow() }
                        }
                    }
                    SNote("Se a FaceNotch antiga ainda estiver aberta, sai dela antes de ativar: as duas disputam a câmara e o sudo.")
                }
                SToggle("Encomendas a caminho", symbol: "shippingbox", isOn: $settings.moduleParcels)
                if settings.moduleParcels {
                    ParcelKeyEditor(guide: $showParcelGuide)
                        .padding(.vertical, 8)
                        .frame(minHeight: showParcelGuide ? 180 : nil)
                        .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1) }
                }
                SToggle("Sistema: CPU, RAM, GPU, NPU e discos", symbol: "gauge.with.dots.needle.67percent", isOn: $settings.moduleSystem)
                SToggle("Transferências: progresso no notch", symbol: "arrow.down.circle", isOn: $settings.moduleDownloads)
                SToggle("Pôr os ficheiros transferidos na Prateleira", symbol: "tray.and.arrow.down", isOn: $settings.downloadsToShelf)
                    .disabled(!settings.moduleDownloads)
                SToggle("Meteorologia no Hoje (Open-Meteo)", symbol: "cloud.sun", isOn: $settings.moduleWeather)
                    .disabled(!settings.moduleToday)
                if settings.moduleWeather && settings.moduleToday {
                    SRow(title: "Cidade", symbol: "building.2") {
                        TextField("Cidade", text: $settings.weatherCity, prompt: Text("Vazio = localização automática"))
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .frame(width: 210)
                    }
                    SNote("Com uma cidade escrita, só o nome dela é enviado ao Open-Meteo. Vazio, usa a localização do macOS arredondada a ~1 km (precisa dos Serviços de Localização ligados).")
                }
            }
            SGroup("Avisos rápidos no notch fechado") {
                SToggle("Volume e silêncio", symbol: "speaker.wave.2", isOn: $settings.hudVolume)
                SToggle("Brilho do ecrã", symbol: "sun.max", isOn: $settings.hudBrightness)
                SToggle("Brilho do teclado", symbol: "light.max", isOn: $settings.hudKeyboard)
                SToggle("Carregador ligado e bateria fraca", symbol: "battery.100percent.bolt", isOn: $settings.hudBattery)
                SToggle("Auscultadores e AirPods ligados", symbol: "airpods", isOn: $settings.hudDevices)
                MediaKeysRows()
            }
            SGroup("Música") {
                SRow(title: "Fonte", symbol: "antenna.radiowaves.left.and.right") {
                    Picker("Fonte", selection: $settings.mediaSource) {
                        ForEach(MediaSourcePreference.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .fixedSize()
                }
                SRow(title: "Em uso", symbol: "dot.radiowaves.left.and.right") {
                    Text(nowPlaying.activeSourceName)
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.7))
                }
                if let message = nowPlaying.statusMessage { SNote(message, warning: true) }
                SNote("“Todas as apps” lê qualquer leitor (browsers, Podcasts, Spotify…) através do /usr/bin/perl. O modo AppleScript só vê a Música e o Spotify e pede autorização de Automação na primeira vez.")
            }
            SGroup("Foco") {
                SStepper(title: "Foco", value: $settings.focusMinutes, range: 5...120, step: 5, unit: "min", symbol: "timer")
                SStepper(title: "Pausa", value: $settings.breakMinutes, range: 1...60, step: 1, unit: "min", symbol: "cup.and.saucer")
                SToggle("Tocar um som no fim de cada fase", symbol: "bell", isOn: $settings.focusSound)
            }
        }
    }
}

/// Esconder os avisos de volume/brilho do macOS (precisa de Acessibilidade).
private struct MediaKeysRows: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var mediaKeys: MediaKeyInterceptor

    var body: some View {
        SToggle("Esconder os avisos de volume e brilho do macOS", symbol: "eye.slash", isOn: $settings.replaceSystemHUD)
        if settings.replaceSystemHUD {
            if mediaKeys.isActive {
                SNote("Ativo: as teclas de volume, silêncio e brilho mostram só o aviso no notch. ⌥⇧ + tecla faz passos finos.")
            } else {
                SRow(title: "Falta autorizar o NotchLume em Privacidade e Segurança › Acessibilidade.") {
                    SButton(title: "Abrir") { mediaKeys.openAccessibilitySettings() }
                }
            }
        }
    }
}

// MARK: - Sobre

private struct AboutPane: View {
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.settingsAccent) private var accent

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.black)
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.white.opacity(0.12)))
                    .frame(width: 72, height: 72)
                    .shadow(color: accent.opacity(0.6), radius: 14)
                NotchShape(ear: 5, bottomRadius: 8)
                    .fill(accent)
                    .frame(width: 40, height: 12)
                    .offset(y: -17)
            }
            .accessibilityHidden(true)
            Text("NotchLume").font(.system(size: 22, weight: .bold, design: .rounded)).foregroundStyle(.white)
            Text("Versão \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")")
                .font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.55))
            Text("Música, saída de som, hoje, prateleira, foco, cronómetro e notas, à beira do notch.\nPassa o rato pelo notch (ou clica) para abrir. Clique direito para Definições e Sair.")
                .multilineTextAlignment(.center)
                .font(.system(size: 11.5))
                .foregroundStyle(Color.white.opacity(0.55))
                .fixedSize(horizontal: false, vertical: true)
            SButton(title: "Sair do NotchLume", symbol: "xmark.circle") { NSApp.terminate(nil) }
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }
}


// MARK: - Rosto

/// Definições do Rosto dentro do notch; o registo, as apps bloqueadas e a palavra-passe ficam na janela grande.
private struct FaceTabPane: View {
    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject private var face = FaceQuickSettings.shared
    @Environment(\.settingsAccent) private var accent

    var body: some View {
        VStack(spacing: 12) {
            SGroup("Rosto") {
                SToggle("Rosto ligado", symbol: "faceid",
                        subtitle: "A câmara só liga quando é preciso.", isOn: $settings.moduleFace)
                if settings.moduleFace {
                    SRow(title: "Definições completas do Rosto", symbol: "arrow.up.forward.app",
                         subtitle: "Registar o rosto, apps bloqueadas, sudo e palavra-passe do ecrã.") {
                        SButton(title: "Abrir em grande", symbol: "arrow.up.left.and.arrow.down.right", prominent: true) {
                            FaceModule.shared.showSettings()
                        }
                    }
                    SRow(title: face.appearanceCount > 0 ? "Rosto registado" : "Rosto por registar",
                         symbol: face.appearanceCount > 0 ? "checkmark.circle.fill" : "exclamationmark.circle",
                         subtitle: summary) {
                        HStack(spacing: 6) {
                            SButton(title: "Testar") { FaceModule.shared.testFace() }
                            SButton(title: "Bloquear já") { FaceModule.shared.lockNow() }
                        }
                    }
                }
            }
            if settings.moduleFace {
                SGroup("Segurança") {
                    SToggle("Desbloquear o ecrã com o rosto", symbol: "lock.open.display",
                            subtitle: "Precisa da palavra-passe guardada e da Acessibilidade.", isOn: $face.screenUnlock)
                    SToggle("Bloquear o Mac quando sais", symbol: "figure.walk.departure", isOn: $face.awayLock)
                    if face.awayLock {
                        SStepper(title: "Bloquear após", value: $face.awaySeconds, range: 15...180, step: 15,
                                 unit: "s", symbol: "timer")
                    }
                    SToggle("Esconder o ecrã se alguém espreitar", symbol: "eye.slash", isOn: $face.peekShield)
                    SToggle("Flash de cores contra fotos (experimental)", symbol: "sparkles", isOn: $face.flashCheck)
                }
            } else {
                SNote("Liga o Rosto para desbloquear apps, o sudo e o ecrã com o teu rosto.")
            }
        }
        .onAppear { face.refreshSudo() }
    }

    private var summary: String {
        let apps = face.lockedAppsCount
        return "\(face.appearanceCount) \(face.appearanceCount == 1 ? "aparência" : "aparências")"
            + " · \(apps) \(apps == 1 ? "app bloqueada" : "apps bloqueadas")"
            + " · sudo \(face.sudoActive ? "ativo" : "inativo")"
    }
}
