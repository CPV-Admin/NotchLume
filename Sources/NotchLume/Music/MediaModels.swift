import AppKit

/// Estado de uma fonte de áudio (uma app que está a reproduzir ou tem algo em pausa).
struct NowPlayingSnapshot: Equatable, Identifiable {
    /// Identificador estável da fonte (processo + app).
    var id: String
    var title: String
    var artist: String
    var album: String
    var duration: Double
    var elapsed: Double
    var timestamp: Date
    var rate: Double
    var isPlaying: Bool
    var bundleID: String?
    /// Nome dado pelo sistema (ex.: "Brave Browser"), usado se não houver app com esse bundle.
    var displayName: String?
    /// Modos do MediaRemote: 0 = desconhecido, 1 = desligado; aleatório 2/3 = ligado; repetir 2 = uma, 3 = todas.
    var shuffleMode: Int = 0
    var repeatMode: Int = 0

    /// Posição atual extrapolada a partir do último instante conhecido.
    func position(at date: Date = Date()) -> Double {
        guard isPlaying else { return clamp(elapsed) }
        let speed = rate > 0 ? rate : 1
        return clamp(elapsed + date.timeIntervalSince(timestamp) * speed)
    }

    private func clamp(_ value: Double) -> Double {
        if duration > 0 { return min(max(0, value), duration) }
        return max(0, value)
    }

    var trackKey: String { "\(id)|\(title)|\(artist)|\(album)" }

    /// Igualdade "visível": ignora pequenas diferenças de relógio que o MediaRemote reporta a cada leitura.
    func isVisiblySame(as other: NowPlayingSnapshot) -> Bool {
        id == other.id && title == other.title && artist == other.artist && album == other.album
            && isPlaying == other.isPlaying && abs(duration - other.duration) < 0.5
            && abs(position() - other.position()) < 1.5
    }
}

enum MediaCommand {
    case togglePlayPause
    case next
    case previous
    case seek(Double)
    case shuffle
    case repeatMode
}

@MainActor
protocol MediaBackend: AnyObject {
    var name: String { get }
    /// Lista de fontes e o id da que o sistema considera ativa.
    var onSources: (([NowPlayingSnapshot], String?) -> Void)? { get set }
    /// Capa de uma fonte (nil = sem capa).
    var onArtwork: ((String, NSImage?) -> Void)? { get set }
    var onFailure: ((String) -> Void)? { get set }
    func start()
    func stop()
    func send(_ command: MediaCommand, to sourceID: String?)
}
