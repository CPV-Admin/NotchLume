import AppKit
import SwiftUI

struct NowPlayingView: View {
    @EnvironmentObject private var vm: NotchViewModel
    @EnvironmentObject private var nowPlaying: NowPlayingService
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        Group {
            if let snap = nowPlaying.snapshot {
                VStack(spacing: 0) {
                    // Em cima: capa + título à esquerda, letra à direita.
                    HStack(spacing: 14) {
                        // Capa ao centro, título e artista por baixo.
                        coverOrQueue(snap)
                        if settings.moduleLyrics {
                            Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)
                                .padding(.vertical, 4)
                            LyricsPanel(snap: snap)
                                .frame(width: vm.expandedSize.width * 0.52)
                        }
                    }
                    .frame(height: 148)
                    // Ao trocar de fonte, o conteúdo desliza para o lado da seta usada.
                    .id(snap.id)
                    .transition(.asymmetric(
                        insertion: .move(edge: nowPlaying.lastSwitchForward ? .trailing : .leading).combined(with: .opacity),
                        removal: .move(edge: nowPlaying.lastSwitchForward ? .leading : .trailing).combined(with: .opacity)
                    ))

                    Spacer(minLength: 6)
                    // Slider a toda a largura.
                    if snap.duration > 0 {
                        TimelineView(.periodic(from: .now, by: 0.5)) { context in
                            Scrubber(duration: snap.duration, position: snap.position(at: context.date), tint: vm.glowColor) { target in
                                nowPlaying.seek(to: target)
                            }
                        }
                    }
                    Spacer(minLength: 2)
                    // Em baixo: fonte à esquerda, controlos ao meio, saída de som à direita.
                    ZStack {
                        controls(snap)
                        HStack {
                            SourceSwitcher()
                            Spacer()
                            GlyphButton(symbol: "hifispeaker.2", size: 13,
                                        tint: vm.showOutputPicker ? vm.glowColor : .white,
                                        help: "Saída de som e volume") {
                                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                                    vm.showSourcePicker = false
                                    vm.showPowerMenu = false
                                    vm.showCaptureMenu = false
                                    vm.showOutputPicker.toggle()
                                }
                            }
                        }
                    }
                }
                .padding(.top, 4)
            } else {
                emptyState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// A capa ou, com o botão do canto, as próximas músicas (só o YouTube Music diz a fila).
    private func coverOrQueue(_ snap: NowPlayingSnapshot) -> some View {
        var browser: String?
        if case .youTubeMusic(let b)? = WebPlayerControl.target(for: snap) { browser = b }
        return ZStack {
            if showQueue, let browser {
                UpNextView(snap: snap, browser: browser)
                    .transition(.opacity.combined(with: .scale(scale: 0.95)))
            } else {
                VStack(spacing: 8) {
                    artworkStack(snap, size: 84)
                    titleBlock(snap)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity.combined(with: .scale(scale: 0.95)))
            }
        }
        .overlay(alignment: .topTrailing) {
            if browser != nil {
                GlyphButton(symbol: showQueue ? "xmark" : "list.bullet", size: showQueue ? 10 : 12,
                            help: showQueue ? "Voltar à capa" : "Próximas músicas") {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { showQueue.toggle() }
                }
            }
        }
    }

    @State private var showQueue = false

    private func titleBlock(_ snap: NowPlayingSnapshot) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: 8) {
                Text(snap.title.isEmpty ? "Sem título" : snap.title)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Visualizer(playing: snap.isPlaying, tint: vm.glowColor, bars: 5, barWidth: 3, maxHeight: 15)
                    .shadow(color: vm.glowColor.opacity(0.6), radius: 4)
                    .fixedSize()
            }
            Text([snap.artist, snap.album].filter { !$0.isEmpty }.joined(separator: " — "))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.55))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .id(snap.trackKey)
        .transition(.push(from: .bottom).combined(with: .opacity))
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: snap.trackKey)
    }

    /// Capa da fonte mostrada; com várias fontes, a seguinte espreita por trás como uma carta.
    private func artworkStack(_ snap: NowPlayingSnapshot, size: CGFloat) -> some View {
        ZStack {
            if nowPlaying.hasMultipleSources, let index = nowPlaying.currentIndex {
                let other = nowPlaying.sources[(index + 1) % nowPlaying.sources.count]
                ArtworkView(image: nowPlaying.artwork(for: other), size: size * 0.86,
                            glow: .clear, playing: false, cornerRadius: 12)
                    .rotationEffect(.degrees(7))
                    .offset(x: size * 0.12, y: 2)
                    .opacity(0.45)
                    .allowsHitTesting(false)
            }
            ArtworkView(image: nowPlaying.artwork, size: size, glow: vm.glowColor, playing: snap.isPlaying)
                .onTapGesture { openSourceApp(snap.bundleID) }
                .help("Abrir \(nowPlaying.sourceAppName ?? "app")")
        }
    }

    private func controls(_ snap: NowPlayingSnapshot) -> some View {
            ZStack {
                HStack(spacing: 10) {
                    modeButton(symbol: "shuffle", on: shuffleOn(snap), help: "Aleatório") {
                        if snap.shuffleMode == 0 { localShuffle = !(localShuffle ?? false) }
                        nowPlaying.toggleShuffle()
                    }
                    GlyphButton(symbol: "backward.fill", size: 14, tint: vm.glowColor, help: "Anterior") { nowPlaying.previous() }
                    Button { nowPlaying.togglePlayPause() } label: {
                        Image(systemName: snap.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 18, weight: .bold))
                            .contentTransition(.symbolEffect(.replace))
                            .foregroundStyle(.black)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(vm.glowColor))
                            .shadow(color: vm.glowColor.opacity(0.6), radius: snap.isPlaying ? 10 : 4)
                            .contentShape(Circle())
                    }
                    .buttonStyle(PressableStyle())
                    .help(snap.isPlaying ? "Pausa" : "Reproduzir")
                    GlyphButton(symbol: "forward.fill", size: 14, tint: vm.glowColor, help: "Seguinte") { nowPlaying.next() }
                    modeButton(symbol: repeatMode(snap) == 2 ? "repeat.1" : "repeat", on: repeatMode(snap) >= 2, help: "Repetir") {
                        if snap.repeatMode == 0 { localRepeat = ((localRepeat ?? 1) % 3) + 1 }
                        nowPlaying.cycleRepeat()
                    }
                }
            }
    }

    // Algumas apps não dizem o estado do aleatório/repetir: aí lembramos o que carregaste.
    @State private var localShuffle: Bool?
    @State private var localRepeat: Int?

    private func shuffleOn(_ s: NowPlayingSnapshot) -> Bool {
        s.shuffleMode == 0 ? (localShuffle ?? false) : s.shuffleMode >= 2
    }

    /// 1 = desligado, 2 = repetir uma, 3 = repetir todas.
    private func repeatMode(_ s: NowPlayingSnapshot) -> Int {
        s.repeatMode == 0 ? (localRepeat ?? 1) : s.repeatMode
    }

    private func modeButton(symbol: String, on: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(on ? vm.glowColor : Color.white.opacity(0.4))
                .frame(width: 26, height: 26)
                .background(Circle().fill(on ? vm.glowColor.opacity(0.18) : Color.clear))
                .contentShape(Circle())
                .animation(.spring(response: 0.3, dampingFraction: 0.7), value: on)
        }
        .buttonStyle(PressableStyle())
        .help(help)
    }

    private var emptyState: some View {
        HStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(LinearGradient(colors: [vm.glowColor.opacity(0.35), Color(white: 0.1)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "waveform")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.7))
                    .symbolEffect(.pulse, options: .repeating)
            }
            .frame(width: 74, height: 74)
            VStack(alignment: .leading, spacing: 5) {
                Text("Nada a tocar")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                Text("Carrega em reproduzir na Música, no Spotify, num browser ou noutra app.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
                if let message = nowPlaying.statusMessage {
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.orange.opacity(0.85))
                        .lineLimit(3)
                }
                HStack(spacing: 6) {
                    CapsuleButton(title: "Música", symbol: "music.note") { launch("com.apple.Music") }
                    if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.spotify.client") != nil {
                        CapsuleButton(title: "Spotify", symbol: "dot.radiowaves.left.and.right") { launch("com.spotify.client") }
                    }
                }
                .padding(.top, 2)
            }
            Spacer()
        }
        .foregroundStyle(.white)
    }

    private func launch(_ bundleID: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    private func openSourceApp(_ bundleID: String?) {
        guard let bundleID else { return }
        launch(bundleID)
    }
}

struct OutputPickerView: View {
    /// `compact`: mostrado como conteúdo principal (sem módulo de música).
    let compact: Bool
    @EnvironmentObject private var vm: NotchViewModel
    @EnvironmentObject private var audio: AudioOutputManager
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Saída de som", systemImage: "hifispeaker.2")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.85))
                Spacer()
                if !compact {
                    GlyphButton(symbol: "xmark", size: 10, help: "Fechar") {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { vm.showOutputPicker = false }
                    }
                }
            }
            if audio.canSetVolume {
                HStack(spacing: 8) {
                    Image(systemName: "speaker.fill").font(.system(size: 10))
                    Slider(value: Binding(get: { Double(audio.volume) }, set: { audio.setVolume(Float($0)) }), in: 0...1)
                        .controlSize(.mini)
                        .tint(vm.glowColor)
                    Image(systemName: "speaker.wave.3.fill").font(.system(size: 10))
                }
                .foregroundStyle(Color.white.opacity(0.6))
            }
            ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 2) {
                    ForEach(audio.devices) { device in
                        DeviceRow(device: device, selected: device.id == audio.defaultDeviceID, tint: vm.glowColor) {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { audio.select(device) }
                        }
                        .id(device.id)
                    }
                    if audio.devices.isEmpty {
                        Text("Nenhuma saída de áudio encontrada.")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.white.opacity(0.5))
                    }
                }
            }
            .onAppear { proxy.scrollTo(audio.defaultDeviceID, anchor: .center) }
            .onChange(of: audio.defaultDeviceID) { _, id in
                withAnimation { proxy.scrollTo(id, anchor: .center) }
            }
            }
            if let error = audio.lastError {
                Text(error).font(.system(size: 11)).foregroundStyle(Color.orange)
            }
        }
        .padding(.horizontal, compact ? 0 : 12)
        .padding(.vertical, compact ? 0 : 9)
        .background {
            if !compact {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(white: 0.07).opacity(0.96))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.09)))
                    .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
            }
        }
    }
}


private struct DeviceRow: View {
    let device: AudioOutputDevice
    let selected: Bool
    let tint: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: device.symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .foregroundStyle(selected ? Color.black : Color.white.opacity(0.8))
                    .background(Circle().fill(selected ? AnyShapeStyle(tint) : AnyShapeStyle(Color.white.opacity(0.08))))
                Text(device.name)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(Color.white.opacity(selected ? 1 : 0.8))
                    .lineLimit(1)
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(tint)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(hovering ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
    }
}

/// Mostra de que app vem o som; com várias fontes, setas para passar de uma para a outra
/// e um contador que abre a lista de todas.
struct SourceSwitcher: View {
    @EnvironmentObject private var vm: NotchViewModel
    @EnvironmentObject private var nowPlaying: NowPlayingService

    var body: some View {
        if nowPlaying.hasMultipleSources, let index = nowPlaying.currentIndex {
            let othersPlaying = nowPlaying.sources.enumerated().contains { $0.offset != index && $0.element.isPlaying }
            HStack(spacing: 0) {
                GlyphButton(symbol: "chevron.left", size: 9, weight: .bold, help: "Fonte anterior") {
                    nowPlaying.showPreviousSource()
                }
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        vm.showOutputPicker = false
                        vm.showSourcePicker.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        if let icon = nowPlaying.sourceAppIcon {
                            Image(nsImage: icon).resizable().frame(width: 14, height: 14)
                        }
                        Text("\(index + 1)/\(nowPlaying.sources.count)")
                            .font(.system(size: 10, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(Color.white.opacity(0.85))
                            .contentTransition(.numericText())
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.white.opacity(vm.showSourcePicker ? 0.18 : 0.09)))
                    .overlay(alignment: .topTrailing) {
                        // Outra fonte está a tocar neste momento.
                        if othersPlaying {
                            Circle().fill(vm.glowColor).frame(width: 6, height: 6).offset(x: 1, y: -1)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(PressableStyle())
                .help("Ver todas as fontes de áudio")
                GlyphButton(symbol: "chevron.right", size: 9, weight: .bold, help: "Fonte seguinte") {
                    nowPlaying.showNextSource()
                }
            }
            .transition(.scale(scale: 0.8).combined(with: .opacity))
        } else if let icon = nowPlaying.sourceAppIcon {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 18, height: 18)
                .opacity(0.85)
                .help(nowPlaying.sourceAppName ?? "")
        }
    }
}

/// Lista de todas as fontes de áudio, para escolher qual controlar.
struct SourcePickerView: View {
    @EnvironmentObject private var vm: NotchViewModel
    @EnvironmentObject private var nowPlaying: NowPlayingService

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Fontes de áudio", systemImage: "square.stack.3d.up")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.85))
                Spacer()
                GlyphButton(symbol: "xmark", size: 10, help: "Fechar") {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { vm.showSourcePicker = false }
                }
            }
            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 2) {
                    ForEach(nowPlaying.sources) { source in
                        SourceRow(source: source, selected: source.id == nowPlaying.snapshot?.id) {
                            nowPlaying.show(source)
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { vm.showSourcePicker = false }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(white: 0.07).opacity(0.96))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.09)))
                .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
        }
    }
}

private struct SourceRow: View {
    let source: NowPlayingSnapshot
    let selected: Bool
    let action: () -> Void
    @EnvironmentObject private var vm: NotchViewModel
    @EnvironmentObject private var nowPlaying: NowPlayingService
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ArtworkView(image: nowPlaying.artwork(for: source), size: 28,
                            glow: .clear, playing: true, cornerRadius: 6)
                VStack(alignment: .leading, spacing: 1) {
                    Text(source.title.isEmpty ? "Sem título" : source.title)
                        .font(.system(size: 12, weight: selected ? .bold : .medium))
                        .foregroundStyle(Color.white.opacity(selected ? 1 : 0.85))
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        if let icon = nowPlaying.appIcon(for: source) {
                            Image(nsImage: icon).resizable().frame(width: 11, height: 11)
                        }
                        Text([nowPlaying.appName(for: source), source.artist.isEmpty ? nil : source.artist]
                            .compactMap { $0 }.joined(separator: " · "))
                            .lineLimit(1)
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(0.5))
                }
                Spacer()
                if source.isPlaying {
                    Visualizer(playing: true, tint: vm.glowColor, bars: 3, barWidth: 2, maxHeight: 12)
                } else {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(Color.white.opacity(0.4))
                }
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(vm.glowColor)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.white.opacity(selected ? 0.07 : (hovering ? 0.08 : 0))))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
    }
}
