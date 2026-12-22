import NotchLumeFace
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct NotchRootView: View {
    let onOpenSettings: () -> Void
    let onQuit: () -> Void

    @EnvironmentObject private var vm: NotchViewModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var nowPlaying: NowPlayingService
    @EnvironmentObject private var focus: FocusTimer
    @EnvironmentObject private var shelf: ShelfStore
    @EnvironmentObject private var recorder: ScreenRecorder
    @EnvironmentObject private var beats: BeatDetector

    var body: some View {
        let _ = FaceModule.accent = vm.glowColor
        let size = vm.currentSize
        let shape = NotchShape(ear: vm.currentEar, bottomRadius: vm.currentBottomRadius)
        ZStack(alignment: .top) {
            // Halo com a cor dominante da capa (ou a cor de destaque).
            shape
                .fill(vm.glowColor)
                // Fechado: um pouco maior que o notch e sem descer, para o halo contornar os lados e não só o fundo.
                .frame(width: vm.isExpanded ? size.width - 20 : size.width + 8,
                       height: vm.isExpanded ? size.height : size.height + 2)
                .blur(radius: vm.isExpanded ? 16 : 9)
                .opacity(min(1, glowOpacity))
                .offset(y: vm.isExpanded ? 4 : 0)
                .allowsHitTesting(false)
            // Brilho ao ritmo da música: um impulso a cada batida que se desvanece.
            BeatHalo(beats: beats, shape: shape, color: vm.glowColor, blur: vm.isExpanded ? 16 : 9,
                     strength: settings.glowIntensity * (vm.isExpanded ? 0.35 : 0.6))
                .frame(width: vm.isExpanded ? size.width - 20 : size.width + 8,
                       height: vm.isExpanded ? size.height : size.height + 2)
                .offset(y: vm.isExpanded ? 4 : 0)
                .allowsHitTesting(false)

            ZStack(alignment: .top) {
                shape.fill(Color.black)
                // "Vidro": um véu da cor de destaque que sobe do fundo.
                shape
                    .fill(LinearGradient(colors: [vm.glowColor.opacity(0.16), vm.glowColor.opacity(0.02), .clear],
                                         startPoint: .bottom, endPoint: .top))
                    .opacity(vm.isExpanded ? 1 : 0)
                shape
                    .stroke(LinearGradient(colors: [Color.white.opacity(0.0), Color.white.opacity(0.13)],
                                           startPoint: .top, endPoint: .bottom), lineWidth: 1)
                    .opacity(vm.isExpanded ? 1 : 0)

                if vm.isExpanded {
                    ExpandedView(onOpenSettings: onOpenSettings)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.94, anchor: .top)).animation(.spring(response: 0.4, dampingFraction: 0.8).delay(0.05)),
                            removal: .opacity.animation(.easeOut(duration: 0.12))
                        ))
                } else {
                    CollapsedView()
                        .transition(.opacity.animation(.easeInOut(duration: 0.18)))
                }
                // O recorte da câmara não aparece em capturas nem gravações: aí lê-se o nome da app.
                // Num monitor externo não há câmara a tapá-lo: só aparece com o notch aberto.
                if vm.geometry.hasNotch && (!vm.geometry.isVirtual || vm.isExpanded) {
                    NotchLumeMark()
                        .frame(width: vm.geometry.notchWidth, height: vm.geometry.notchHeight)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .clipShape(shape)
            .clipShape(RoundedRectangle(cornerRadius: vm.topMaskRadius, style: .continuous))
            // Sombra só quando aberto: mesmo invisível, obrigaria a recompor tudo a cada fotograma.
            .shadow(color: .black.opacity(vm.isExpanded ? 0.55 : 0), radius: vm.isExpanded ? 20 : 0, y: vm.isExpanded ? 10 : 0)
            .contentShape(shape)
            .gesture(
                TapGesture().onEnded {
                    if !vm.isExpanded && settings.clickToOpen && vm.liveActivity != .face { vm.expand() }
                },
                including: vm.isExpanded ? .subviews : .all
            )
            .contextMenu {
                Button("Definições…") { vm.showSettingsPanel() }
                Button("Definições numa janela…", action: onOpenSettings)
                Divider()
                Button("Sair do NotchLume", action: onQuit)
            }
            .onDrop(of: [UTType.fileURL], isTargeted: dropBinding, perform: handleDrop)
        }
        .padding(.top, vm.currentTopInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
        .onChange(of: beatActive, initial: true) { _, on in beats.setActive(on) }
    }

    private var beatActive: Bool {
        settings.moduleBeatGlow && settings.moduleMusic && (nowPlaying.snapshot?.isPlaying ?? false)
    }

    private var glowOpacity: Double {
        if vm.isExpanded { return settings.glowIntensity * 0.4 }
        if vm.proximity > 0 { return max(settings.glowIntensity * 0.9 * vm.proximity, vm.liveActivity == .music ? settings.glowIntensity * 0.35 : 0) }
        if vm.liveActivity == .music || vm.liveActivity == .hud { return settings.glowIntensity * 0.35 }
        if vm.state == .peeking { return settings.glowIntensity * 0.3 }
        return 0
    }

    private var dropBinding: Binding<Bool> {
        Binding(get: { vm.isDropTargeted }, set: { value in
            withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { vm.isDropTargeted = value }
            if value && settings.moduleShelf { vm.expand(tab: .shelf) }
        })
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard settings.moduleShelf else { return false }
        var accepted = false
        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            accepted = true
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, url.isFileURL else { return }
                DispatchQueue.main.async {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) { shelf.add([url]) }
                }
            }
        }
        if accepted { vm.select(.shelf) }
        return accepted
    }
}

// MARK: - Recolhido

struct CollapsedView: View {
    @EnvironmentObject private var dnd: DoNotDisturb
    @EnvironmentObject private var keepAwake: KeepAwake
    @EnvironmentObject private var downloads: DownloadMonitor
    @EnvironmentObject private var vm: NotchViewModel
    @EnvironmentObject private var nowPlaying: NowPlayingService
    @EnvironmentObject private var focus: FocusTimer
    @EnvironmentObject private var hud: HUDCenter
    @EnvironmentObject private var stopwatch: Stopwatch
    @EnvironmentObject private var battery: BatteryMonitor
    @EnvironmentObject private var recorder: ScreenRecorder
    @EnvironmentObject private var toasts: ToastCenter
    @EnvironmentObject private var face: FaceModule

    var body: some View {
        let toast = vm.liveActivity == .toast ? toasts.current : nil
        let faceBelow = vm.liveActivity == .face && FaceDropdown.height(for: face.phase) > 0
        let h = (toast == nil && !faceBelow) ? vm.currentSize.height : vm.geometry.notchHeight
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                leftWing(height: h)
                    .frame(width: vm.wingWidth, height: h)
                Spacer(minLength: 0)
                rightWing(height: h)
                    .frame(width: vm.wingWidth, height: h)
            }
            .frame(height: h)
            if faceBelow {
                FaceDropdown()
                    .frame(height: vm.currentSize.height - h)
            }
            if let toast {
                Text(toast.text)
                    .font(.system(size: 14, weight: .heavy, design: .rounded))
                    .foregroundStyle(LinearGradient(colors: [.white, toast.tint], startPoint: .leading, endPoint: .trailing))
                    .shadow(color: toast.tint.opacity(0.5), radius: 6)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 14)
                    .frame(height: vm.currentSize.height - h)
                    .id(toast.id)
                    .transition(.asymmetric(insertion: .push(from: .top).combined(with: .opacity), removal: .opacity))
            }
        }
        .padding(.horizontal, vm.collapsedEar)
        .frame(width: vm.currentSize.width, height: vm.currentSize.height, alignment: .top)
        .opacity(vm.liveActivity == .none ? 0 : 1)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: vm.liveActivity)
    }

    static func elapsed(since start: Date?, now: Date) -> String {
        let t = Int(now.timeIntervalSince(start ?? now))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }

    @ViewBuilder
    private func leftWing(height: CGFloat) -> some View {
        switch vm.liveActivity {
        case .face:
            FaceLeftWing(height: height)
        case .share:
            ShareLeftWing(height: height)
        case .buds:
            BudsLeftWing(height: height)
        case .toast:
            if let t = toasts.current {
                Image(systemName: t.symbol)
                    .font(.system(size: height * 0.42, weight: .semibold))
                    .foregroundStyle(t.tint)
                    .symbolEffect(.bounce, value: t.id)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 12)
                    .transition(.scale.combined(with: .opacity))
            }
        case .recording:
            RecordingDot(size: height * 0.34)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 12)
                .contentShape(Rectangle())
                .onTapGesture { recorder.stop() }
                .help("Parar a gravação")
                .transition(.scale.combined(with: .opacity))
        case .music:
            ArtworkView(image: nowPlaying.liveArtwork, size: height - 10, glow: vm.glowColor,
                        playing: true, cornerRadius: 5)
                .shadow(radius: 0)
                .overlay(alignment: .bottomTrailing) {
                    // Mais do que uma fonte a tocar ao mesmo tempo: pequeno contador.
                    if nowPlaying.playingCount > 1 {
                        Text("\(nowPlaying.playingCount)")
                            .font(.system(size: 8, weight: .heavy, design: .rounded))
                            .foregroundStyle(.black)
                            .frame(width: 12, height: 12)
                            .background(Circle().fill(vm.glowColor))
                            .offset(x: 4, y: 3)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .id(nowPlaying.liveSource?.id)
                .transition(.scale.combined(with: .opacity))
        case .focus:
            ZStack {
                Circle().stroke(Color.white.opacity(0.15), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: focus.progress)
                    .stroke(vm.glowColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: height - 14, height: height - 14)
            .transition(.scale.combined(with: .opacity))
        case .hud:
            if let kind = hud.current, case .battery(_, true, _) = kind {
                ChargingBolt(height: height)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 10)
                    .transition(.scale.combined(with: .opacity))
            } else if let kind = hud.current {
                Image(systemName: hudSymbol(kind))
                    .font(.system(size: height * 0.42, weight: .semibold))
                    .foregroundStyle(hudTint(kind))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 10)
                    .transition(.scale.combined(with: .opacity))
            }
        case .status:
            Image(systemName: dnd.isOn ? "moon.fill" : "cup.and.saucer.fill")
                .font(.system(size: height * 0.36, weight: .semibold))
                .foregroundStyle(dnd.isOn ? Color(red: 0.62, green: 0.55, blue: 1) : Color(red: 0.95, green: 0.68, blue: 0.4))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 10)
                .transition(.scale.combined(with: .opacity))
        case .download:
            DownloadRing(fraction: downloads.finished != nil ? 1 : downloads.fraction,
                         done: downloads.finished != nil, tint: vm.glowColor)
                .frame(width: height - 14, height: height - 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 9)
                .transition(.scale.combined(with: .opacity))
        case .battery where vm.fullscreenControls:
            // Ecrã inteiro com controlos: relógio e bateria deste lado (é o lado que abre o notch).
            HStack(spacing: 6) {
                TimelineView(.everySecond) { context in
                    Text(context.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)
                            .locale(Locale(identifier: "pt_PT")))
                        .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                        .lineLimit(1)
                }
                HStack(spacing: 3) {
                    Image(systemName: battery.symbol)
                        .font(.system(size: height * 0.36, weight: .semibold))
                        .symbolRenderingMode(.monochrome)
                    Text("\(battery.level)%")
                        .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                }
                .help(battery.detail)
            }
            .foregroundStyle(batteryTint)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 10)
            .transition(.scale.combined(with: .opacity))
        case .battery:
            // Em ecrã inteiro: (capa da música) + relógio com segundos, da cor da bateria.
            HStack(spacing: 7) {
                if fullscreenMusic, let track = nowPlaying.liveSource {
                    TrackProgressArtwork(image: nowPlaying.liveArtwork, track: track, size: height - 8, tint: vm.glowColor)
                        .id(track.id)
                        .transition(.scale.combined(with: .opacity))
                }
            TimelineView(.everySecond) { context in
                Text(context.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)
                        .locale(Locale(identifier: "pt_PT")))
                    .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(batteryTint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 8)
            .transition(.scale.combined(with: .opacity))
        case .stopwatch:
            Image(systemName: "stopwatch.fill")
                .font(.system(size: height * 0.42, weight: .semibold))
                .foregroundStyle(vm.glowColor)
                .symbolEffect(.pulse, options: .repeating, isActive: stopwatch.isRunning)
                .transition(.scale.combined(with: .opacity))
        case .none:
            Color.clear
        }
    }

    @ViewBuilder
    private func rightWing(height: CGFloat) -> some View {
        switch vm.liveActivity {
        case .face:
            FaceRightWing(height: height)
        case .share:
            ShareRightWing(height: height)
        case .buds:
            BudsRightWing(height: height)
        case .toast:
            Text(toasts.current?.detail ?? "")
                .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(Color.white.opacity(0.8))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 12)
                .transition(.scale.combined(with: .opacity))
        case .recording:
            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                Text(Self.elapsed(since: recorder.startedAt, now: context.date))
                    .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Color(red: 1, green: 0.32, blue: 0.3))
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 12)
            .contentShape(Rectangle())
            .onTapGesture { recorder.stop() }
            .help("Parar a gravação")
            .transition(.scale.combined(with: .opacity))
        case .music:
            Visualizer(playing: nowPlaying.liveSource != nil, tint: vm.glowColor, bars: 4, barWidth: 2.5, maxHeight: height * 0.45)
                .transition(.scale.combined(with: .opacity))
        case .focus:
            Text(focus.remainingText)
                .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(vm.glowColor)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .transition(.scale.combined(with: .opacity))
        case .status:
            Group {
                if dnd.isOn && keepAwake.isActive {
                    Image(systemName: "cup.and.saucer.fill")
                        .font(.system(size: height * 0.36, weight: .semibold))
                        .foregroundStyle(Color(red: 0.95, green: 0.68, blue: 0.4))
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 10)
            .transition(.scale.combined(with: .opacity))
        case .hud:
            if let kind = hud.current { hudValue(kind, height: height) }
        case .download:
            Group {
                if let done = downloads.finished {
                    Text(done.deletingPathExtension().lastPathComponent)
                        .foregroundStyle(Color.white.opacity(0.85))
                        .truncationMode(.middle)
                } else if let f = downloads.fraction {
                    Text("\(Int((f * 100).rounded()))%")
                        .foregroundStyle(vm.glowColor)
                        .contentTransition(.numericText())
                } else {
                    Text(DownloadMonitor.formatBytes(downloads.totalBytes))
                        .foregroundStyle(vm.glowColor)
                }
            }
            .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 9)
            .help(downloads.active.map(\.name).joined(separator: "\n"))
            .onTapGesture { downloads.revealFinished() }
            .transition(.scale.combined(with: .opacity))
        case .battery where vm.fullscreenControls:
            // Capa + ⏮⏯⏭: o rato aqui não abre o notch, só deixa clicar.
            FullscreenMusicControls(height: height)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 8)
                .transition(.scale.combined(with: .opacity))
        case .battery:
            HStack(spacing: 4) {
                Image(systemName: battery.symbol)
                    .font(.system(size: height * 0.4, weight: .semibold))
                    .symbolRenderingMode(.monochrome)
                Text("\(battery.level)%")
                    .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText())
            }
            .foregroundStyle(batteryTint)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 8)
            .help(battery.detail)
            .transition(.scale.combined(with: .opacity))
        case .stopwatch:
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(Stopwatch.format(stopwatch.elapsed(at: context.date), hundredths: false))
                    .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(vm.glowColor)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
            }
            .transition(.scale.combined(with: .opacity))
        case .none:
            Color.clear
        }
    }

    private var batteryTint: Color { battery.tint }
    /// Em ecrã inteiro com música a tocar: junta a capa e as barras à bateria.
    private var fullscreenMusic: Bool { vm.fullscreenMusic }

    // MARK: Avisos

    private func hudSymbol(_ kind: HUDKind) -> String {
        switch kind {
        case let .volume(v, muted):
            if muted || v == 0 { return "speaker.slash.fill" }
            return v < 0.33 ? "speaker.wave.1.fill" : (v < 0.66 ? "speaker.wave.2.fill" : "speaker.wave.3.fill")
        case let .brightness(v): return v < 0.4 ? "sun.min.fill" : "sun.max.fill"
        case let .keyboard(v): return v < 0.01 ? "light.min" : (v < 0.5 ? "light.min" : "light.max")
        case let .battery(level, charging, _):
            if charging { return "battery.100percent.bolt" }
            return level <= 10 ? "battery.0percent" : "battery.25percent"
        case let .device(_, symbol, _): return symbol
        }
    }

    private func hudTint(_ kind: HUDKind) -> Color {
        switch kind {
        case .battery(_, let charging, let low): return low ? .orange : (charging ? .green : vm.glowColor)
        case .volume(_, let muted): return muted ? Color.white.opacity(0.6) : .white
        default: return .white
        }
    }

    @ViewBuilder
    private func hudValue(_ kind: HUDKind, height: CGFloat) -> some View {
        switch kind {
        case let .volume(v, muted):
            HUDLevel(fraction: muted ? 0 : v, tint: vm.glowColor, mutedText: muted ? "Sil." : nil)
        case let .brightness(v):
            HUDLevel(fraction: v, tint: Color(red: 1, green: 0.84, blue: 0.4))
        case let .keyboard(v):
            HUDLevel(fraction: v, tint: Color(red: 0.55, green: 0.85, blue: 1))
        case let .battery(level, true, _):
            ChargingCount(level: level)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 10)
        case let .battery(level, charging, low):
            Text("\(level)%")
                .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(low ? Color.orange : (charging ? Color.green : vm.glowColor))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 10)
        case let .device(_, _, level):
            Group {
                if let level {
                    Text("\(level)%")
                        .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(level <= 20 ? Color.orange : Color.green)
                        .transition(.scale.combined(with: .opacity))
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: height * 0.38))
                        .foregroundStyle(Color.green)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 10)
        }
    }
}

/// Barrinha com a percentagem ao lado (volume, brilho, teclado).
private struct HUDLevel: View {
    let fraction: Float
    let tint: Color
    var mutedText: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            HUDBar(fraction: CGFloat(fraction), tint: tint)
            Text(mutedText ?? "\(Int((fraction * 100).rounded()))%")
                .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(mutedText == nil ? Color.white.opacity(0.9) : Color.white.opacity(0.55))
                .contentTransition(.numericText())
                .animation(.snappy(duration: 0.2), value: fraction)
                .frame(width: 32, alignment: .trailing)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.trailing, 10)
    }
}

/// Barrinha de nível para o aviso de volume/brilho.
private struct HUDBar: View {
    let fraction: CGFloat
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18))
                Capsule().fill(tint)
                    .frame(width: max(4, geo.size.width * min(1, max(0, fraction))))
                    .shadow(color: tint.opacity(0.7), radius: 3)
            }
            .frame(height: 4)
            .frame(maxHeight: .infinity)
        }
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: fraction)
    }
}


/// Anel de progresso da transferência (gira sozinho quando o total é desconhecido).
private struct DownloadRing: View {
    let fraction: Double?
    let done: Bool
    let tint: Color
    @State private var spin = false

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.15), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: fraction.map { max(0.03, $0) } ?? 0.28)
                .stroke(done ? Color.green : tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .rotationEffect(.degrees(fraction == nil && spin ? 360 : 0))
                .animation(fraction == nil ? .linear(duration: 1).repeatForever(autoreverses: false) : .easeOut(duration: 0.3),
                           value: spin)
                .animation(.easeOut(duration: 0.3), value: fraction)
            Image(systemName: done ? "checkmark" : "arrow.down")
                .font(.system(size: 9, weight: .heavy))
                .foregroundStyle(done ? Color.green : .white)
                .contentTransition(.symbolEffect(.replace))
        }
        .onAppear { spin = true }
    }
}


/// Carregador ligado: raio verde que salta e brilha.
private struct ChargingBolt: View {
    let height: CGFloat
    @State private var pop = false

    var body: some View {
        Image(systemName: "bolt.fill")
            .font(.system(size: height * 0.46, weight: .heavy))
            .foregroundStyle(Color.green)
            .shadow(color: .green.opacity(pop ? 0.9 : 0), radius: pop ? 8 : 0)
            .scaleEffect(pop ? 1 : 0.3)
            .symbolEffect(.bounce, value: pop)
            .onAppear {
                withAnimation(.spring(response: 0.45, dampingFraction: 0.5)) { pop = true }
            }
    }
}

/// Percentagem que sobe até ao nível atual, como no iPhone.
private struct ChargingCount: View {
    let level: Int
    @State private var shown = 0

    var body: some View {
        Text("\(shown)%")
            .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
            .foregroundStyle(Color.green)
            .contentTransition(.numericText(value: Double(shown)))
            .task(id: level) {
                let start = max(0, level - 25)
                shown = start
                let steps = max(1, level - start)
                for v in start...level {
                    withAnimation(.snappy(duration: 0.08)) { shown = v }
                    try? await Task.sleep(for: .milliseconds(max(12, 700 / steps)))
                }
            }
    }
}


extension TimelineSchedule where Self == PeriodicTimelineSchedule {
    /// Uma vez por segundo, no segundo certo: os relógios dos vários notches mudam ao mesmo tempo.
    static var everySecond: PeriodicTimelineSchedule {
        .periodic(from: Date(timeIntervalSinceReferenceDate: Date().timeIntervalSinceReferenceDate.rounded(.down)), by: 1)
    }
}

/// Capa redonda com um anel à volta que mostra quanto falta para a música acabar.
private struct TrackProgressArtwork: View {
    let image: NSImage?
    let track: NowPlayingSnapshot
    let size: CGFloat
    let tint: Color

    var body: some View {
        // Sem animar o anel: avança menos de meio ponto por segundo e obrigava a redesenhar o notch sem parar.
        TimelineView(.everySecond) { context in
            let fraction = track.duration > 0 ? min(1, max(0, track.position(at: context.date) / track.duration)) : 0
            ZStack {
                Circle().stroke(Color.white.opacity(0.15), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Group {
                    if let image {
                        Image(nsImage: image).resizable().scaledToFill()
                    } else {
                        Image(systemName: "music.note")
                            .font(.system(size: size * 0.35, weight: .bold))
                            .foregroundStyle(tint)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.white.opacity(0.08))
                    }
                }
                .frame(width: size - 6, height: size - 6)
                .clipShape(Circle())
            }
            .frame(width: size, height: size)
            .help("\(track.title) — falta \(Scrubber.format(max(0, track.duration - track.position(at: context.date))))")
        }
    }
}


/// Ponto vermelho a pulsar enquanto se grava o ecrã.
struct RecordingDot: View {
    let size: CGFloat
    @State private var pulse = false

    var body: some View {
        Circle()
            .fill(Color(red: 1, green: 0.23, blue: 0.2))
            .frame(width: size, height: size)
            .shadow(color: .red.opacity(0.8), radius: pulse ? 5 : 1)
            .opacity(pulse ? 1 : 0.55)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulse = true }
            }
    }
}

/// Nome da app no sítio da câmara (só se vê em capturas e gravações de ecrã).
struct NotchLumeMark: View {
    var body: some View {
        Text("NotchLume")
            .font(.system(size: 11, weight: .heavy, design: .rounded))
            .tracking(0.6)
            .foregroundStyle(LinearGradient(colors: [.white, Color.white.opacity(0.7)], startPoint: .top, endPoint: .bottom))
    }
}


/// Capa + ⏮ ⏯ ⏭ numa asa do notch quando uma app está em ecrã inteiro (sem abrir o notch).
private struct FullscreenMusicControls: View {
    let height: CGFloat
    @EnvironmentObject private var vm: NotchViewModel
    @EnvironmentObject private var nowPlaying: NowPlayingService

    var body: some View {
        let playing = nowPlaying.snapshot?.isPlaying ?? false
        HStack(spacing: 6) {
            if let track = nowPlaying.liveSource {
                TrackProgressArtwork(image: nowPlaying.liveArtwork, track: track, size: height - 10, tint: vm.glowColor)
                    .id(track.id)
            }
            GlyphButton(symbol: "backward.fill", size: 10, tint: vm.glowColor, help: "Anterior") { nowPlaying.previous() }
            Button { nowPlaying.togglePlayPause() } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 10, weight: .bold))
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(.black)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(vm.glowColor))
                    .contentShape(Circle())
            }
            .buttonStyle(PressableStyle())
            .help(playing ? "Pausa" : "Reproduzir")
            GlyphButton(symbol: "forward.fill", size: 10, tint: vm.glowColor, help: "Seguinte") { nowPlaying.next() }
        }
    }
}
