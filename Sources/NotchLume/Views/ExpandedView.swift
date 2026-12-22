import AppKit
import NotchLumeFace
import SwiftUI

struct ExpandedView: View {
    let onOpenSettings: () -> Void

    @EnvironmentObject private var vm: NotchViewModel
    @EnvironmentObject private var recorder: ScreenRecorder
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var audio: AudioOutputManager
    @EnvironmentObject private var nowPlaying: NowPlayingService
    @Namespace private var tabNamespace

    var body: some View {
        let size = vm.expandedSize
        VStack(spacing: 0) {
            header
                .frame(height: vm.headerHeight)
            ZStack {
                if vm.showSettings {
                    Group {
                        if vm.settingsPage == .face {
                            FaceNotchPanel(tab: $vm.faceTab, accent: vm.glowColor, onBack: { vm.hideSettingsPanel() })
                        } else {
                            SettingsPanel(tab: $vm.settingsTab, accent: vm.glowColor, onBack: { vm.hideSettingsPanel() })
                                .environment(\.openFacePanel, { vm.showFacePanel() })
                        }
                    }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .top)),
                            removal: .opacity))
                } else {
                    content
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .blur(radius: vm.showOutputPicker || vm.showSourcePicker || vm.showPowerMenu || vm.showCaptureMenu ? 6 : 0)
                        .opacity(vm.showOutputPicker || vm.showSourcePicker || vm.showPowerMenu || vm.showCaptureMenu ? 0.35 : 1)
                        .transition(.opacity)
                }
                if vm.showOutputPicker {
                    OutputPickerView(compact: false)
                        .transition(.asymmetric(
                            insertion: .scale(scale: 0.92, anchor: .topTrailing).combined(with: .opacity),
                            removal: .opacity
                        ))
                }
                if vm.showCaptureMenu {
                    CaptureMenuView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .transition(.asymmetric(
                            insertion: .scale(scale: 0.92, anchor: .topTrailing).combined(with: .opacity),
                            removal: .opacity
                        ))
                }
                if vm.showPowerMenu {
                    PowerMenuView(onOpenSettings: onOpenSettings)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .transition(.asymmetric(
                            insertion: .scale(scale: 0.92, anchor: .topTrailing).combined(with: .opacity),
                            removal: .opacity
                        ))
                }
                if vm.showSourcePicker && vm.tab == .nowPlaying {
                    SourcePickerView()
                        .transition(.asymmetric(
                            insertion: .scale(scale: 0.92, anchor: .bottomLeading).combined(with: .opacity),
                            removal: .opacity
                        ))
                }
                if vm.isDropTargeted && settings.moduleShelf {
                    dropHint.transition(.opacity)
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
        .padding(.horizontal, vm.expandedEar + 18)
        .frame(width: size.width, height: size.height, alignment: .top)
    }

    // MARK: Cabeçalho

    private var header: some View {
        HStack(spacing: 0) {
            HStack(spacing: 2) {
                // O Sistema fica do lado direito, para os separadores não se esconderem atrás do notch.
                ForEach(vm.availableTabs.filter { $0 != .system && $0 != .parcels }) { tab in
                    tabButton(tab)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if vm.geometry.hasNotch {
                Color.clear.frame(width: vm.geometry.notchWidth + 8)
            } else {
                Text(vm.tab.title)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .padding(.horizontal, 12)
            }

            HStack(spacing: 2) {
                // Encomendas e Sistema do lado direito, para os separadores não se esconderem atrás do notch.
                if vm.availableTabs.contains(.parcels) { tabButton(.parcels) }
                if vm.availableTabs.contains(.system) { tabButton(.system) }
                if settings.moduleAudioOutput && settings.moduleMusic {
                    HeaderButton(symbol: audio.defaultDevice?.symbolName ?? "speaker.wave.2",
                                tint: vm.showOutputPicker ? vm.glowColor : .white, help: "Saída de som") {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                            vm.showSourcePicker = false
                            vm.showPowerMenu = false
                            vm.showOutputPicker.toggle()
                        }
                    }
                }
                if recorder.isRecording {
                    // A gravar: botão vermelho com o tempo, para parar.
                    Button { recorder.stop() } label: {
                        HStack(spacing: 5) {
                            RecordingDot(size: 7)
                            TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
                                Text(CollapsedView.elapsed(since: recorder.startedAt, now: ctx.date))
                                    .font(.system(size: 10.5, weight: .bold, design: .rounded).monospacedDigit())
                            }
                            Image(systemName: "stop.fill").font(.system(size: 8, weight: .bold))
                        }
                        .foregroundStyle(Color(red: 1, green: 0.4, blue: 0.38))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Capsule().fill(Color.red.opacity(0.18)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(PressableStyle())
                    .help("Parar a gravação")
                } else {
                HeaderButton(symbol: "record.circle", tint: vm.showCaptureMenu ? vm.glowColor : .white,
                            help: "Captura e gravação de ecrã") {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        vm.showOutputPicker = false
                        vm.showSourcePicker = false
                        vm.showPowerMenu = false
                        vm.showMirror = false
                        vm.showCaptureMenu.toggle()
                    }
                }
                }
                HeaderButton(symbol: "gearshape.fill", tint: vm.showPowerMenu ? vm.glowColor : .white,
                            help: "Definições, energia, Não Incomodar e manter acordado") {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        vm.showOutputPicker = false
                        vm.showSourcePicker = false
                        vm.showCaptureMenu = false
                        vm.showMirror = false
                        vm.showPowerMenu.toggle()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.top, vm.geometry.hasNotch ? 0 : 4)
    }

    private func tabButton(_ tab: NotchTab) -> some View {
        let selected = vm.tab == tab
        return Button {
            vm.select(tab)
        } label: {
            Image(systemName: tab.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(selected ? vm.glowColor : Color.white.opacity(0.55))
                .frame(width: 30, height: 22)
                .background {
                    if selected {
                        Capsule()
                            .fill(Color.white.opacity(0.11))
                            .matchedGeometryEffect(id: "tab", in: tabNamespace)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .help(tab.title)
    }

    // MARK: Conteúdo

    @ViewBuilder
    private var content: some View {
        if vm.availableTabs.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "square.grid.2x2").font(.system(size: 22))
                Text("Ativa módulos nas Definições").font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(Color.white.opacity(0.5))
        } else {
            switch vm.tab {
            case .nowPlaying:
                if settings.moduleMusic {
                    NowPlayingView()
                } else {
                    OutputPickerView(compact: true)
                }
            case .today:
                TodayView()
            case .mixer:
                MixerView()
            case .system:
                SystemView()
            case .shelf:
                ShelfView()
            case .focus:
                FocusView()
            case .parcels:
                ParcelsView()
            case .notes:
                NotesView()
            }
        }
    }

    private var dropHint: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(vm.glowColor, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black.opacity(0.75)))
            .overlay(
                VStack(spacing: 6) {
                    Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 24, weight: .semibold))
                    Text("Larga para guardar na prateleira").font(.system(size: 12, weight: .semibold, design: .rounded))
                }
                .foregroundStyle(vm.glowColor)
            )
            .allowsHitTesting(false)
    }
}


/// Popup de captura: captura de zona, gravar zona ou gravar o ecrã inteiro.
private struct CaptureMenuView: View {
    @EnvironmentObject private var vm: NotchViewModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var recorder: ScreenRecorder

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if vm.showMirror {
                MirrorLight { withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { vm.showMirror = false } }
                    .transition(.scale(scale: 0.95).combined(with: .opacity))
            } else {
                HStack(spacing: 4) {
                    option("Captura de zona", symbol: "camera.viewfinder") { recorder.screenshotRegion() }
                    option("Gravar zona", symbol: "rectangle.dashed.badge.record") { recorder.recordRegion() }
                    option("Gravar ecrã", symbol: "record.circle") { recorder.recordScreen() }
                    if settings.moduleMirror {
                        CaptureOption(title: "Espelho", symbol: "web.camera", tint: vm.glowColor) {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { vm.showMirror = true }
                        }
                    }
                }
                Text("Para parar, clica no ponto vermelho ou no tempo.")
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.45))
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(width: 270)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(white: 0.1))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.white.opacity(0.1)))
                .shadow(color: .black.opacity(0.5), radius: 12, y: 4)
        )
        .padding(.top, 2)
    }

    private func option(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        CaptureOption(title: title, symbol: symbol, tint: vm.glowColor) {
            // Fecha o notch primeiro, para não aparecer na captura nem na zona escolhida.
            vm.forceCollapse()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: action)
        }
    }
}

private struct CaptureOption: View {
    let title: String
    let symbol: String
    let tint: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(tint)
                    .frame(width: 42, height: 42)
                    .background(Circle().fill(tint.opacity(hovering ? 0.28 : 0.14)))
                Text(title)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(hovering ? 1 : 0.75))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
    }
}

/// Popup de energia: suspender, bloquear, reiniciar, desligar + Não Incomodar e manter acordado.
private struct PowerMenuView: View {
    @EnvironmentObject private var vm: NotchViewModel
    @EnvironmentObject private var dnd: DoNotDisturb
    @EnvironmentObject private var keepAwake: KeepAwake

    let onOpenSettings: () -> Void
    private let moon = Color(red: 0.62, green: 0.55, blue: 1)
    private let coffee = Color(red: 0.95, green: 0.68, blue: 0.4)

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 4) {
                // Definições abrem aqui mesmo, dentro do notch (a janela fica como reserva).
                PowerOption(title: "Definições", symbol: "gearshape.fill", tint: Color(red: 0.75, green: 0.78, blue: 0.86)) {
                    vm.showSettingsPanel()
                }
                option("FaceNotch", symbol: "faceid", tint: Color(red: 0.45, green: 0.85, blue: 1)) { vm.showFacePanel() }
                option("Suspender", symbol: "moon.zzz.fill", tint: Color(red: 0.55, green: 0.65, blue: 1)) { PowerActions.sleep() }
                option("Bloquear", symbol: "lock.fill", tint: Color(red: 0.6, green: 0.9, blue: 0.75)) { ScreenLock.lockNow() }
                option("Reiniciar", symbol: "arrow.clockwise", tint: Color(red: 1, green: 0.8, blue: 0.3)) { PowerActions.restart() }
                option("Desligar", symbol: "power", tint: Color(red: 1, green: 0.4, blue: 0.4)) { PowerActions.shutDown() }
            }
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            HStack(spacing: 8) {
                // Não Incomodar
                Button { dnd.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: dnd.isOn ? "moon.fill" : "moon")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(dnd.isOn ? .black : moon)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(dnd.isOn ? moon : moon.opacity(0.15)))
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Não Incomodar").font(.system(size: 10, weight: .semibold, design: .rounded))
                            Text(dnd.shortcutInstalled ? (dnd.isOn ? "Ligado" : "Desligado") : "Adicionar atalho")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.5))
                        }
                        .foregroundStyle(.white)
                    }
                    .padding(.trailing, 6)
                    .opacity(dnd.busy ? 0.5 : 1)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                .help(dnd.shortcutInstalled ? "Ligar ou desligar o Não Incomodar" : "Abre o Atalho \"\(DoNotDisturb.shortcutName)\" para o adicionares (só uma vez)")

                Spacer(minLength: 4)

                // Manter acordado
                Image(systemName: keepAwake.isActive ? "cup.and.saucer.fill" : "cup.and.saucer")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(keepAwake.isActive ? .black : coffee)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(keepAwake.isActive ? coffee : coffee.opacity(0.15)))
                    .help(keepAwake.remainingText.map { "Acordado: \($0)" } ?? "Manter o Mac acordado")
                chip("1 h", .hours(1))
                chip("2 h", .hours(2))
                chip("∞", .forever)
            }
        }
        .frame(width: 340)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(white: 0.1))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.white.opacity(0.1)))
                .shadow(color: .black.opacity(0.5), radius: 12, y: 4)
        )
        .padding(.top, 2)
    }

    @State private var chosen: KeepAwake.Duration?

    private func chip(_ title: String, _ d: KeepAwake.Duration) -> some View {
        let selected = keepAwake.isActive && chosen == d
        return Button {
            if selected { keepAwake.deactivate(); chosen = nil } else { keepAwake.activate(d); chosen = d }
        } label: {
            Text(title)
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(selected ? .black : .white.opacity(0.8))
                .frame(width: 30, height: 22)
                .background(Capsule().fill(selected ? coffee : Color.white.opacity(0.08)))
        }
        .buttonStyle(PressableStyle())
    }

    private func option(_ title: String, symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
        PowerOption(title: title, symbol: symbol, tint: tint) {
            withAnimation { vm.showPowerMenu = false }
            vm.forceCollapse()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: action)
        }
    }
}

private struct PowerOption: View {
    let title: String
    let symbol: String
    let tint: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(tint)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(tint.opacity(hovering ? 0.28 : 0.14)))
                Text(title)
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(hovering ? 1 : 0.75))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
    }
}

/// Pede ao macOS (loginwindow) para suspender, reiniciar ou desligar, como o menu .
enum PowerActions {
    static func sleep() { send("slep") }
    static func restart() { send("rest") }
    static func shutDown() { send("shut") }

    private static func send(_ code: String) {
        let source = "tell application \"loginwindow\" to «event aevt\(code)»"
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            notchLog("energia: \(code) falhou: \(error)")
            if code == "slep" {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
                p.arguments = ["sleepnow"]
                try? p.run()
            }
        }
    }
}


/// Botão do cabeçalho: o mesmo tamanho e aspeto dos separadores.
struct HeaderButton: View {
    let symbol: String
    var tint: Color = .white
    var help: String = ""
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let active = tint != .white
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(active ? tint : Color.white.opacity(hovering ? 0.9 : 0.55))
                .frame(width: 30, height: 22)
                .background(Capsule().fill(Color.white.opacity(active ? 0.11 : (hovering ? 0.08 : 0))))
                .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
        .help(help)
    }
}
