import AppKit

/// Alternativa sem APIs privadas: pergunta à Música e ao Spotify por AppleScript.
/// Só fala com apps que já estejam abertas, para nunca as lançar sem querer.
@MainActor
final class AppleScriptBackend: MediaBackend {
    let name = "AppleScript (Música/Spotify)"
    var onSources: (([NowPlayingSnapshot], String?) -> Void)?
    var onArtwork: ((String, NSImage?) -> Void)?
    var onFailure: ((String) -> Void)?
    /// Mensagem para as Definições quando falta a permissão de Automação.
    var onPermissionProblem: ((String?) -> Void)?

    fileprivate enum Player: String {
        case music = "com.apple.Music"
        case spotify = "com.spotify.client"
        var appName: String { self == .music ? "Music" : "Spotify" }
    }

    private let runner = ScriptRunner()
    private var timer: Timer?
    /// Faixa atual de cada leitor (para só pedir a capa quando a faixa muda).
    private var trackKeys: [Player: String] = [:]
    private var hadSources = false
    private var polling = false

    func start() {
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func runningPlayers() -> [Player] {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        return [Player.music, .spotify].filter { running.contains($0.rawValue) }
    }

    private func poll() {
        guard !polling else { return }
        let players = runningPlayers()
        guard !players.isEmpty else {
            if hadSources {
                hadSources = false
                trackKeys.removeAll()
                onSources?([], nil)
            }
            return
        }
        polling = true
        let names = players.map(\.appName)
        runner.queue.async { [runner, weak self] in
            var readings: [AppleScriptReading] = []
            var permissionError: String?
            for app in names {
                switch runner.read(app: app) {
                case .success(let r?): readings.append(r)
                case .success(nil): break
                case .failure(let error): permissionError = error.message
                }
            }
            DispatchQueue.main.async {
                self?.polling = false
                self?.apply(readings, permissionError: permissionError)
            }
        }
    }

    private func apply(_ readings: [AppleScriptReading], permissionError: String?) {
        onPermissionProblem?(permissionError)
        var snapshots: [NowPlayingSnapshot] = []
        var present: Set<Player> = []
        for reading in readings {
            guard let player = Player.allFromName(reading.player) else { continue }
            present.insert(player)
            let snapshot = NowPlayingSnapshot(
                id: player.rawValue, title: reading.title, artist: reading.artist, album: reading.album,
                duration: reading.duration, elapsed: reading.position, timestamp: Date(),
                rate: reading.playing ? 1 : 0, isPlaying: reading.playing, bundleID: player.rawValue,
                displayName: player == .music ? "Música" : "Spotify"
            )
            snapshots.append(snapshot)
            let key = snapshot.trackKey
            if trackKeys[player] != key {
                trackKeys[player] = key
                onArtwork?(player.rawValue, nil)
                fetchArtwork(for: player, key: key)
            }
        }
        for player in trackKeys.keys where !present.contains(player) { trackKeys[player] = nil }
        hadSources = !snapshots.isEmpty
        let active = snapshots.first(where: \.isPlaying)?.id ?? snapshots.first?.id
        onSources?(snapshots, active)
    }

    private func fetchArtwork(for player: Player, key: String) {
        runner.queue.async { [runner, weak self] in
            if player == .music {
                let data = runner.musicArtworkData()
                DispatchQueue.main.async {
                    guard let self, self.trackKeys[player] == key, let data, let image = NSImage(data: data) else { return }
                    self.onArtwork?(player.rawValue, image)
                }
            } else {
                guard let urlString = runner.spotifyArtworkURL(), let url = URL(string: urlString) else { return }
                URLSession.shared.dataTask(with: url) { data, _, _ in
                    DispatchQueue.main.async {
                        guard let self, self.trackKeys[player] == key, let data, let image = NSImage(data: data) else { return }
                        self.onArtwork?(player.rawValue, image)
                    }
                }.resume()
            }
        }
    }

    func send(_ command: MediaCommand, to sourceID: String?) {
        guard let player = sourceID.flatMap(Player.init(rawValue:)) ?? runningPlayers().first else { return }
        let verb: String
        switch command {
        case .togglePlayPause: verb = "playpause"
        case .next: verb = "next track"
        case .previous: verb = "previous track"
        case .seek(let seconds): verb = String(format: "set player position to %.2f", seconds)
        case .shuffle:
            verb = player == .spotify ? "set shuffling to not shuffling" : "set shuffle enabled to not shuffle enabled"
        case .repeatMode:
            verb = player == .spotify ? "set repeating to not repeating"
                : "if song repeat is off then\nset song repeat to all\nelse if song repeat is all then\nset song repeat to one\nelse\nset song repeat to off\nend if"
        }
        let source = "tell application \"\(player.appName)\"\n\(verb)\nend tell"
        runner.queue.async { [runner, weak self] in
            runner.run(source)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self?.poll() }
        }
    }
}

private extension AppleScriptBackend.Player {
    static func allFromName(_ name: String) -> Self? {
        name == "Music" ? .music : (name == "Spotify" ? .spotify : nil)
    }
}

struct AppleScriptReading: Sendable {
    var player: String
    var playing: Bool
    var title: String, artist: String, album: String
    var duration: Double, position: Double
}

struct ScriptError: Error {
    let message: String
}

/// Executa NSAppleScript sempre na mesma fila (NSAppleScript não é seguro entre threads).
private final class ScriptRunner: @unchecked Sendable {
    let queue = DispatchQueue(label: "notchlume.applescript", qos: .userInitiated)
    private var compiled: [String: NSAppleScript] = [:]

    func read(app: String) -> Result<AppleScriptReading?, ScriptError> {
        let source: String
        if app == "Music" {
            source = """
            tell application "Music"
                if player state is stopped then return "STOPPED"
                try
                    set t to current track
                on error
                    return "STOPPED"
                end try
                set st to "paused"
                if player state is playing then set st to "playing"
                return st & linefeed & (name of t) & linefeed & (artist of t) & linefeed & (album of t) & linefeed & ((duration of t) as text) & linefeed & ((player position) as text)
            end tell
            """
        } else {
            source = """
            tell application "Spotify"
                if player state is stopped then return "STOPPED"
                try
                    set t to current track
                on error
                    return "STOPPED"
                end try
                set st to "paused"
                if player state is playing then set st to "playing"
                return st & linefeed & (name of t) & linefeed & (artist of t) & linefeed & (album of t) & linefeed & (((duration of t) / 1000) as text) & linefeed & ((player position) as text)
            end tell
            """
        }
        let script = compiledScript(app, source)
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let error {
            let code = (error[NSAppleScript.errorNumber] as? Int) ?? 0
            if code == -1743 {
                return .failure(ScriptError(message: "Sem permissão de Automação para \(app == "Music" ? "Música" : "Spotify"). Ativa-a em Definições do Sistema › Privacidade e Segurança › Automação."))
            }
            return .success(nil)
        }
        guard let text = result.stringValue, text != "STOPPED" else { return .success(nil) }
        let parts = text.components(separatedBy: "\n")
        guard parts.count >= 6 else { return .success(nil) }
        func number(_ s: String) -> Double { Double(s.replacingOccurrences(of: ",", with: ".")) ?? 0 }
        return .success(AppleScriptReading(
            player: app, playing: parts[0] == "playing", title: parts[1], artist: parts[2], album: parts[3],
            duration: number(parts[4]), position: number(parts[5])
        ))
    }

    func musicArtworkData() -> Data? {
        let script = compiledScript("MusicArt", "tell application \"Music\" to get raw data of artwork 1 of current track")
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        guard error == nil else { return nil }
        let data = result.data
        return data.isEmpty ? nil : data
    }

    func spotifyArtworkURL() -> String? {
        let script = compiledScript("SpotifyArt", "tell application \"Spotify\" to get artwork url of current track")
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        guard error == nil else { return nil }
        return result.stringValue
    }

    func run(_ source: String) {
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
    }

    private func compiledScript(_ key: String, _ source: String) -> NSAppleScript {
        if let s = compiled[key] { return s }
        let s = NSAppleScript(source: source)!
        var error: NSDictionary?
        s.compileAndReturnError(&error)
        compiled[key] = s
        return s
    }
}
