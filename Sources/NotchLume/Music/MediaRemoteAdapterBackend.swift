import AppKit

/// Lê o "a tocar agora" de qualquer app através do MediaRemote.
/// O MediaRemote só responde a processos da Apple (macOS 15.4+), por isso corremos
/// o /usr/bin/perl com a nossa libNotchLumeMediaBridge.dylib carregada lá dentro.
@MainActor
final class MediaRemoteAdapterBackend: MediaBackend {
    let name = "MediaRemote (via perl)"
    var onSources: (([NowPlayingSnapshot], String?) -> Void)?
    var onArtwork: ((String, NSImage?) -> Void)?
    var onFailure: ((String) -> Void)?

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var buffer = Data()
    private var stopping = false
    private var receivedReady = false
    private var startedAt = Date()
    private var restarts = 0
    /// Se o modo de várias fontes rebentar (assinaturas privadas diferentes noutra versão do macOS),
    /// passa ao modo de uma fonte, que usa só funções antigas e estáveis.
    private var singleMode = false
    private var multiCrashes = 0

    private static let perlURL = URL(fileURLWithPath: "/usr/bin/perl")
    private static let loaderScript = """
    use strict; use warnings; use DynaLoader;
    my $path = shift @ARGV or die "sem caminho\\n";
    my $handle = DynaLoader::dl_load_file($path, 0) or die DynaLoader::dl_error() . "\\n";
    my $symbol = DynaLoader::dl_find_symbol($handle, "notchlume_media_stream") or die DynaLoader::dl_error() . "\\n";
    DynaLoader::dl_install_xsub("main::notchlume_media_stream", $symbol);
    notchlume_media_stream();
    """

    static func bridgeLibraryURL() -> URL? {
        let name = "libNotchLumeMediaBridge.dylib"
        var candidates: [URL] = []
        if let frameworks = Bundle.main.privateFrameworksURL {
            candidates.append(frameworks.appendingPathComponent(name))
        }
        if let exe = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent() {
            candidates.append(exe.appendingPathComponent(name))
            candidates.append(exe.deletingLastPathComponent().appendingPathComponent("Frameworks").appendingPathComponent(name))
        }
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    func start() {
        stopping = false
        guard FileManager.default.isExecutableFile(atPath: Self.perlURL.path) else {
            onFailure?("O /usr/bin/perl não existe neste Mac.")
            return
        }
        guard let library = Self.bridgeLibraryURL() else {
            onFailure?("A biblioteca libNotchLumeMediaBridge.dylib não foi encontrada.")
            return
        }
        launch(library: library)
    }

    private func launch(library: URL) {
        let proc = Process()
        proc.executableURL = Self.perlURL
        proc.arguments = ["-e", Self.loaderScript, library.path]
        var env = ProcessInfo.processInfo.environment
        env["NOTCHLUME_MODE"] = singleMode ? "single" : "multi"
        proc.environment = env
        let input = Pipe()
        let output = Pipe()
        proc.standardInput = input
        proc.standardOutput = output
        proc.standardError = FileHandle.nullDevice

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            Task { @MainActor [weak self] in self?.consume(data) }
        }
        proc.terminationHandler = { [weak self] p in
            let status = p.terminationStatus
            let crashed = p.terminationReason == .uncaughtSignal
            Task { @MainActor [weak self] in self?.processEnded(status: status, crashed: crashed, library: library) }
        }

        buffer.removeAll()
        receivedReady = false
        startedAt = Date()
        do {
            try proc.run()
            process = proc
            stdinHandle = input.fileHandleForWriting
        } catch {
            onFailure?("Não foi possível arrancar o perl: \(error.localizedDescription)")
        }
    }

    private func processEnded(status: Int32, crashed: Bool, library: URL) {
        process = nil
        stdinHandle = nil
        guard !stopping else { return }
        let livedLong = Date().timeIntervalSince(startedAt) > 15
        notchLog("música: a ponte terminou (código \(status), \(crashed ? "rebentou" : "saiu"), modo \(singleMode ? "uma fonte" : "várias"), \(restarts) reinícios)")
        // Sem ponte não se sabe o que está a tocar: não deixa a última faixa congelada no notch.
        onSources?([], nil)
        if livedLong {
            // Trabalhou bem até aqui: recomeça a contagem e volta a tentar com várias fontes.
            restarts = 0
            multiCrashes = 0
            singleMode = false
        }
        if crashed && !singleMode && !livedLong {
            multiCrashes += 1
            if multiCrashes >= 2 { singleMode = true }
        }
        if receivedReady && restarts < 7 {
            // 1, 2, 4, 8… até 60 s entre tentativas.
            let delay = min(60, pow(2, Double(restarts)))
            restarts += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, !self.stopping else { return }
                self.launch(library: library)
            }
        } else if crashed && !singleMode {
            singleMode = true
            launch(library: library)
        } else {
            onFailure?("A ponte MediaRemote terminou (código \(status)).")
        }
    }

    func stop() {
        stopping = true
        try? stdinHandle?.close()
        stdinHandle = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
    }

    func send(_ command: MediaCommand, to sourceID: String?) {
        let target = (sourceID?.isEmpty == false) ? sourceID! : "now"
        let line: String
        switch command {
        case .togglePlayPause: line = "cmd \(target) toggle"
        case .next: line = "cmd \(target) next"
        case .previous: line = "cmd \(target) previous"
        case .seek(let seconds): line = String(format: "seek %@ %.3f", target, seconds)
        case .shuffle: line = "cmd \(target) shuffle"
        case .repeatMode: line = "cmd \(target) repeat"
        }
        guard let data = (line + "\n").data(using: .utf8) else { return }
        try? stdinHandle?.write(contentsOf: data)
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            guard !lineData.isEmpty,
                  let object = try? JSONSerialization.jsonObject(with: Data(lineData)) as? [String: Any]
            else { continue }
            handle(object)
        }
    }

    private func handle(_ object: [String: Any]) {
        switch object["type"] as? String {
        case "ready":
            receivedReady = true
        case "log":
            notchLog("música: \(object["message"] as? String ?? "")")
        case "error":
            stopping = true
            onFailure?(object["message"] as? String ?? "Erro na ponte MediaRemote.")
        case "sources":
            let items = (object["items"] as? [[String: Any]]) ?? []
            let active = (object["active"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            onSources?(items.compactMap(Self.parseSource), active)
        case "artwork":
            guard let id = object["id"] as? String else { return }
            if let base64 = object["data"] as? String, let data = Data(base64Encoded: base64), let image = NSImage(data: data) {
                onArtwork?(id, image)
            } else {
                onArtwork?(id, nil)
            }
        default:
            break
        }
    }

    private static func parseSource(_ o: [String: Any]) -> NowPlayingSnapshot? {
        guard let id = o["id"] as? String else { return nil }
        let bundle = (o["bundle"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let name = (o["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return NowPlayingSnapshot(
            id: id,
            title: (o["title"] as? String) ?? "",
            artist: (o["artist"] as? String) ?? "",
            album: (o["album"] as? String) ?? "",
            duration: (o["duration"] as? NSNumber)?.doubleValue ?? 0,
            elapsed: (o["elapsed"] as? NSNumber)?.doubleValue ?? 0,
            timestamp: Date(timeIntervalSince1970: (o["timestamp"] as? NSNumber)?.doubleValue ?? Date().timeIntervalSince1970),
            rate: (o["rate"] as? NSNumber)?.doubleValue ?? 0,
            isPlaying: (o["playing"] as? Bool) ?? false,
            bundleID: bundle,
            displayName: name,
            shuffleMode: (o["shuffle"] as? NSNumber)?.intValue ?? 0,
            repeatMode: (o["repeat"] as? NSNumber)?.intValue ?? 0
        )
    }
}
