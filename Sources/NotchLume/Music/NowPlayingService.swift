import AppKit
import Combine
import SwiftUI

@MainActor
final class NowPlayingService: ObservableObject {
    /// Todas as fontes com algo para mostrar, por ordem estável.
    @Published private(set) var sources: [NowPlayingSnapshot] = []
    @Published private(set) var artworks: [String: NSImage] = [:]
    @Published private(set) var artworkColors: [String: Color] = [:]
    /// Fonte escolhida com as setas; nil = automático (segue a que está a tocar).
    @Published private(set) var pinnedSourceID: String?
    /// Direção da última troca de fonte, para a animação deslizar para o lado certo.
    @Published private(set) var lastSwitchForward = true
    @Published private(set) var activeSourceName = "—"
    @Published private(set) var statusMessage: String?

    private var systemActiveID: String?
    private let settings: SettingsStore
    private var backend: MediaBackend?
    private var cancellables: Set<AnyCancellable> = []
    private var running = false
    /// Ao saltar de faixa, o sistema passa uns instantes sem nada: seguramos a faixa anterior até 3 s.
    private static let holdTime: TimeInterval = 3
    private var holds: [String: (snapshot: NowPlayingSnapshot, since: Date)] = [:]
    private var lastRaw: (list: [NowPlayingSnapshot], active: String?) = ([], nil)
    private var holdTimer: Timer?
    /// Depois da pausa, a música fica no notch fechado durante 10 min (sem mexer nos controlos).
    private static let lingerTime: TimeInterval = 600
    @Published private(set) var lingerID: String?
    private var lingerTimer: Timer?
    private var artworkGeneration: [String: Int] = [:]

    init(settings: SettingsStore) {
        self.settings = settings
        settings.$mediaSource
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.restart() }
            }
            .store(in: &cancellables)
        settings.$moduleMusic
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] enabled in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if enabled { self.start() } else { self.stop() }
                }
            }
            .store(in: &cancellables)
    }

    // MARK: Fonte mostrada

    /// A fonte mostrada no notch aberto.
    var snapshot: NowPlayingSnapshot? {
        if let pinnedSourceID, let pinned = sources.first(where: { $0.id == pinnedSourceID }) { return pinned }
        return automaticSource
    }

    private var automaticSource: NowPlayingSnapshot? {
        let playing = sources.filter(\.isPlaying)
        if let active = systemActiveID, let s = playing.first(where: { $0.id == active }) { return s }
        if let s = playing.first { return s }
        if let active = systemActiveID, let s = sources.first(where: { $0.id == active }) { return s }
        return sources.first
    }

    /// A fonte mostrada no notch fechado: a escolhida se estiver a tocar, senão a primeira a tocar.
    var liveSource: NowPlayingSnapshot? {
        if let s = snapshot, s.isPlaying { return s }
        if let s = sources.first(where: \.isPlaying) { return s }
        // Em pausa há menos de 10 min: continua à vista com os controlos.
        if let lingerID, let s = sources.first(where: { $0.id == lingerID }) { return s }
        return nil
    }

    /// Um único temporizador (sem verificações periódicas): ao acabar, a música sai do notch.
    private func startLinger(_ id: String) {
        lingerTimer?.invalidate()
        lingerID = id
        let t = Timer(timeInterval: Self.lingerTime, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.lingerTimer = nil
                withAnimation(.spring(response: 0.45, dampingFraction: 0.82)) { self.lingerID = nil }
            }
        }
        t.tolerance = 30
        RunLoop.main.add(t, forMode: .common)
        lingerTimer = t
    }

    private func stopLinger() {
        lingerTimer?.invalidate()
        lingerTimer = nil
        if lingerID != nil { lingerID = nil }
    }

    /// Mexer nos controlos durante a pausa recomeça a contagem dos 10 min.
    private func touchLinger() {
        if let id = lingerID { startLinger(id) }
    }

    var playingCount: Int { sources.filter(\.isPlaying).count }
    var hasMultipleSources: Bool { sources.count > 1 }

    var currentIndex: Int? {
        guard let id = snapshot?.id else { return nil }
        return sources.firstIndex { $0.id == id }
    }

    var isPlaying: Bool { snapshot?.isPlaying ?? false }
    var hasTrack: Bool { snapshot != nil }

    var artwork: NSImage? { snapshot.flatMap { artworks[$0.id] } }
    var artworkColor: Color? { snapshot.flatMap { artworkColors[$0.id] } }
    var liveArtwork: NSImage? { liveSource.flatMap { artworks[$0.id] } }

    func artwork(for source: NowPlayingSnapshot) -> NSImage? { artworks[source.id] }

    func showNextSource() { moveSelection(by: 1) }
    func showPreviousSource() { moveSelection(by: -1) }

    func show(_ source: NowPlayingSnapshot) {
        guard let target = sources.firstIndex(where: { $0.id == source.id }) else { return }
        lastSwitchForward = target >= (currentIndex ?? 0)
        withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) { pinnedSourceID = source.id }
    }

    private func moveSelection(by delta: Int) {
        guard sources.count > 1 else { return }
        let index = currentIndex ?? 0
        let next = (index + delta + sources.count) % sources.count
        lastSwitchForward = delta > 0
        withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) {
            pinnedSourceID = sources[next].id
        }
    }

    // MARK: Ícones e nomes

    func appIcon(for source: NowPlayingSnapshot?) -> NSImage? {
        guard let id = source?.bundleID,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    func appName(for source: NowPlayingSnapshot?) -> String? {
        guard let source else { return nil }
        if let id = source.bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return source.displayName ?? source.bundleID
    }

    var sourceAppIcon: NSImage? { appIcon(for: snapshot) }
    var sourceAppName: String? { appName(for: snapshot) }

    // MARK: Ciclo de vida

    func start() {
        guard settings.moduleMusic, !running else { return }
        running = true
        statusMessage = nil
        switch settings.mediaSource {
        case .automatic, .mediaRemote:
            use(MediaRemoteAdapterBackend())
        case .appleScript:
            use(makeAppleScriptBackend())
        }
    }

    func stop() {
        running = false
        backend?.stop()
        backend = nil
        sources = []
        artworks = [:]
        artworkColors = [:]
        pinnedSourceID = nil
        systemActiveID = nil
        activeSourceName = "—"
    }

    func restart() {
        stop()
        start()
    }

    private func makeAppleScriptBackend() -> AppleScriptBackend {
        let b = AppleScriptBackend()
        b.onPermissionProblem = { [weak self] message in self?.statusMessage = message }
        return b
    }

    private func use(_ newBackend: MediaBackend) {
        backend?.stop()
        backend = newBackend
        activeSourceName = newBackend.name
        newBackend.onSources = { [weak self, weak newBackend] list, active in
            guard let self, let newBackend, self.backend === newBackend else { return }
            self.apply(list, active: active)
        }
        newBackend.onArtwork = { [weak self, weak newBackend] id, image in
            guard let self, let newBackend, self.backend === newBackend else { return }
            self.applyArtwork(id, image)
        }
        newBackend.onFailure = { [weak self, weak newBackend] message in
            guard let self, let newBackend, self.backend === newBackend else { return }
            if self.settings.mediaSource == .automatic && newBackend is MediaRemoteAdapterBackend {
                self.statusMessage = "\(message) A usar AppleScript para Música e Spotify."
                self.apply([], active: nil)
                self.use(self.makeAppleScriptBackend())
                self.retryMediaRemoteLater()
            } else {
                self.statusMessage = message
            }
        }
        newBackend.start()
    }

    /// A alternativa por AppleScript não vê os browsers: volta a experimentar a ponte ao fim de 10 min.
    private func retryMediaRemoteLater() {
        let fallback = backend
        DispatchQueue.main.asyncAfter(deadline: .now() + 600) { [weak self] in
            guard let self, self.running, let fallback, self.backend === fallback,
                  self.settings.mediaSource == .automatic else { return }
            self.statusMessage = nil
            self.use(MediaRemoteAdapterBackend())
        }
    }

    private func apply(_ list: [NowPlayingSnapshot], active: String?) {
        lastRaw = (list, active)
        let now = Date()
        var list = list
        // Fontes que tinham música e agora desapareceram ou ficaram sem título: mostra a anterior por momentos.
        for old in sources where !old.title.isEmpty {
            let new = list.firstIndex { $0.id == old.id }
            let vanished = new == nil || list[new!].title.isEmpty
            guard vanished else { holds[old.id] = nil; continue }
            let since = holds[old.id]?.since ?? now
            guard now.timeIntervalSince(since) < Self.holdTime else { holds[old.id] = nil; continue }
            holds[old.id] = (holds[old.id]?.snapshot ?? old, since)
            let held = holds[old.id]!.snapshot
            if let new { list[new] = held } else { list.append(held) }
        }
        let shown = Set(sources.map(\.id))
        holds = holds.filter { shown.contains($0.key) }
        holdTimer?.invalidate()
        holdTimer = nil
        if !holds.isEmpty {
            // Se a faixa nova não chegar, deixa de segurar ao fim do tempo.
            let t = Timer(timeInterval: Self.holdTime + 0.1, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.apply(self.lastRaw.list, active: self.lastRaw.active)
                }
            }
            RunLoop.main.add(t, forMode: .common)
            holdTimer = t
        }
        systemActiveID = active
        // Mantém os valores antigos quando a diferença é só ruído de relógio, para não redesenhar à toa.
        let merged = list.map { new -> NowPlayingSnapshot in
            if let old = sources.first(where: { $0.id == new.id }), old.isVisiblySame(as: new) { return old }
            return new
        }
        // Pausa: a fonte que estava à vista fica mais 10 min; volta a tocar → cancela.
        let wasLive = sources.first(where: \.isPlaying)?.id ?? lingerID
        if merged.contains(where: \.isPlaying) {
            stopLinger()
        } else if let id = wasLive, merged.contains(where: { $0.id == id }) {
            if lingerID != id { startLinger(id) }
        } else {
            stopLinger()
        }
        if merged != sources {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.82)) { sources = merged }
        }
        if let pinnedSourceID, !merged.contains(where: { $0.id == pinnedSourceID }) {
            self.pinnedSourceID = nil
        }
        let ids = Set(merged.map(\.id))
        if artworks.keys.contains(where: { !ids.contains($0) }) {
            artworks = artworks.filter { ids.contains($0.key) }
            artworkColors = artworkColors.filter { ids.contains($0.key) }
        }
    }

    private func applyArtwork(_ id: String, _ image: NSImage?) {
        let generation = (artworkGeneration[id] ?? 0) + 1
        artworkGeneration[id] = generation
        if image == nil, artworks[id] != nil {
            // Ao trocar de faixa a capa some antes da nova chegar: espera um pouco antes de a apagar.
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdTime) { [weak self] in
                guard let self, self.artworkGeneration[id] == generation else { return }
                self.artworks[id] = nil
                self.artworkColors[id] = nil
            }
            return
        }
        if let image {
            artworks[id] = image
            artworkColors[id] = ArtworkPalette.dominantColor(of: image).map { Color(nsColor: $0) }
        } else {
            artworks[id] = nil
            artworkColors[id] = nil
        }
    }

    // MARK: Comandos (vão sempre para a fonte mostrada)

    func togglePlayPause() {
        guard let current = snapshot else { return }
        if let i = sources.firstIndex(where: { $0.id == current.id }) {
            // Resposta imediata na interface; o estado real chega logo a seguir.
            var s = sources[i]
            s.elapsed = s.position()
            s.timestamp = Date()
            s.isPlaying.toggle()
            sources[i] = s
            // Ao carregar em play/pausa, a fonte fica escolhida (não salta para outra que esteja a tocar).
            pinnedSourceID = s.id
        }
        route(.togglePlayPause, to: current)
    }

    /// YouTube Music como app web: o comando vai pela página (o browser desviava-o para outros vídeos).
    /// Se a página não responder, usa o caminho normal do sistema.
    private func route(_ command: MediaCommand, to current: NowPlayingSnapshot) {
        touchLinger()
        guard let target = WebPlayerControl.target(for: current) else {
            backend?.send(command, to: current.id)
            return
        }
        WebPlayerControl.send(command, to: target) { [weak self] ok, message in
            guard let self else { return }
            if ok { notchLog("música: \(command) pela página (\(target))"); return }
            notchLog("música: a página não respondeu (\(message)); a usar o sistema")
            self.backend?.send(command, to: current.id)
            self.onWebControlFailed?(message)
        }
    }

    /// Para avisar no notch quando falta ligar o JavaScript por Eventos Apple no browser.
    var onWebControlFailed: ((String) -> Void)?

    func next() {
        guard let current = snapshot else { return }
        route(.next, to: current)
    }

    func toggleShuffle() {
        guard let current = snapshot else { return }
        route(.shuffle, to: current)
    }

    func cycleRepeat() {
        guard let current = snapshot else { return }
        route(.repeatMode, to: current)
    }

    func previous() {
        guard let current = snapshot else { return }
        route(.previous, to: current)
    }

    func seek(to seconds: Double) {
        guard let current = snapshot else { return }
        if let i = sources.firstIndex(where: { $0.id == current.id }) {
            sources[i].elapsed = seconds
            sources[i].timestamp = Date()
        }
        route(.seek(seconds), to: current)
    }
}
