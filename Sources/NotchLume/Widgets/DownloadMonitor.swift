import AppKit
import Foundation

/// Vigia a pasta Transferências: mostra o progresso das transferências a decorrer
/// (Safari, Chrome, Firefox…) e avisa quando um ficheiro acaba de chegar.
///
/// O progresso vem de dois lados:
/// - o `NSProgress` que os browsers publicam para o Finder (o mesmo das barras no Finder);
/// - no Safari, o Info.plist dentro do pacote `.download`.
/// O fim é detetado quando aparece um ficheiro novo com o atributo de quarentena
/// (só os ficheiros descarregados o têm).
@MainActor
final class DownloadMonitor: ObservableObject {
    struct Active: Identifiable, Equatable {
        let id: String
        var name: String
        var fraction: Double?
        var bytes: Int64
    }

    @Published private(set) var active: [Active] = []
    /// Último ficheiro que acabou de chegar (mostrado durante alguns segundos).
    @Published private(set) var finished: URL?

    var onFinished: ((URL) -> Void)?

    /// Progresso global (média ponderada das que têm total conhecido).
    var fraction: Double? {
        let known = active.compactMap(\.fraction)
        guard !known.isEmpty, known.count == active.count else { return nil }
        return known.reduce(0, +) / Double(known.count)
    }

    var totalBytes: Int64 { active.reduce(0) { $0 + $1.bytes } }

    private let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    private static let tempExtensions: Set<String> = ["download", "crdownload", "part", "partial", "opdownload"]

    private var known: Set<String> = []
    private var source: DispatchSourceFileSystemObject?
    private var fd: Int32 = -1
    private var timer: Timer?
    private var scanPending = false
    private var finishedTask: Task<Void, Never>?
    private var subscriber: Any?
    private let progresses = ProgressBox()
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        known = Set(regularFiles().map(\.lastPathComponent))
        watchFolder()
        subscribeToProgress()
        scan()
        notchLog("transferências: a vigiar \(folder.path)")
    }

    func stop() {
        started = false
        source?.cancel()
        source = nil
        timer?.invalidate()
        timer = nil
        if let subscriber { Progress.removeSubscriber(subscriber) }
        subscriber = nil
        progresses.removeAll()
        active = []
    }

    // MARK: Vigilância

    private func watchFolder() {
        fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.scheduleScan() }
        }
        let descriptor = fd
        src.setCancelHandler { close(descriptor) }
        src.resume()
        source = src
    }

    private func subscribeToProgress() {
        let box = progresses
        let rescan: @Sendable () -> Void = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.scheduleScan() } }
        }
        subscriber = Progress.addSubscriber(forFileURL: folder) { progress in
            box.insert(progress)
            rescan()
            return {
                box.remove(progress)
                rescan()
            }
        }
    }

    private func scheduleScan() {
        guard !scanPending else { return }
        scanPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.scanPending = false
            self.scan()
        }
    }

    private func scan() {
        guard started else { return }
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
                                                  options: [.skipsHiddenFiles])) ?? []
        let published = progresses.snapshot()

        var nowActive: [Active] = []
        for url in items where Self.tempExtensions.contains(url.pathExtension.lowercased()) {
            let name = url.deletingPathExtension().lastPathComponent
            var fraction: Double?
            var bytes = Self.size(of: url)
            if let p = published[url.path] ?? published[url.deletingPathExtension().path], p.total > 0 {
                fraction = min(1, max(0, p.fraction))
                if p.completed > 0 { bytes = p.completed }
            } else if url.pathExtension == "download", let info = Self.safariInfo(url) {
                fraction = info.fraction
                bytes = info.bytes
            }
            nowActive.append(Active(id: url.path, name: name, fraction: fraction, bytes: bytes))
        }
        if nowActive != active { active = nowActive }

        // Ficheiros novos com quarentena = transferências acabadas.
        let regular = regularFiles(items)
        let names = Set(regular.map(\.lastPathComponent))
        let fresh = regular.filter { !known.contains($0.lastPathComponent) }
        known = names
        for url in fresh where Self.isDownloaded(url) && !nowActive.contains(where: { $0.name == url.lastPathComponent }) {
            finish(url)
        }

        // Enquanto há transferências, atualiza o progresso duas vezes por segundo.
        if nowActive.isEmpty {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.scan() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    private func finish(_ url: URL) {
        notchLog("transferências: chegou \(url.lastPathComponent)")
        finished = url
        onFinished?(url)
        finishedTask?.cancel()
        finishedTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.finished = nil
        }
    }

    func dismissFinished() {
        finishedTask?.cancel()
        finished = nil
    }

    func revealFinished() {
        guard let finished else { return }
        NSWorkspace.shared.activateFileViewerSelecting([finished])
    }

    // MARK: Ajudas

    private func regularFiles(_ items: [URL]? = nil) -> [URL] {
        let list = items ?? ((try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
        return list.filter { !Self.tempExtensions.contains($0.pathExtension.lowercased()) }
    }

    private static func isDownloaded(_ url: URL) -> Bool {
        getxattr(url.path, "com.apple.quarantine", nil, 0, 0, 0) > 0
    }

    private static func size(of url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { Int64($0) } ?? 0
        }
        // Pacote .download do Safari: soma o que está lá dentro.
        let files = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    private static func safariInfo(_ url: URL) -> (fraction: Double?, bytes: Int64)? {
        guard let dict = NSDictionary(contentsOf: url.appendingPathComponent("Info.plist")) else { return nil }
        let done = (dict["DownloadEntryProgressBytesSoFar"] as? NSNumber)?.int64Value ?? 0
        let total = (dict["DownloadEntryProgressTotalToLoad"] as? NSNumber)?.int64Value ?? 0
        return (total > 0 ? Double(done) / Double(total) : nil, done)
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useKB, .useMB, .useGB]
        return f.string(fromByteCount: bytes)
    }
}

/// Progressos publicados pelos browsers (chegam de outra thread).
private final class ProgressBox: @unchecked Sendable {
    struct Snapshot { let fraction: Double; let completed: Int64; let total: Int64 }
    private let lock = NSLock()
    private var items: [ObjectIdentifier: Progress] = [:]

    func insert(_ p: Progress) { lock.withLock { items[ObjectIdentifier(p)] = p } }
    func remove(_ p: Progress) { lock.withLock { items[ObjectIdentifier(p)] = nil } }
    func removeAll() { lock.withLock { items.removeAll() } }

    func snapshot() -> [String: Snapshot] {
        lock.withLock {
            var out: [String: Snapshot] = [:]
            for p in items.values {
                guard let url = p.fileURL ?? (p.userInfo[.fileURLKey] as? URL) else { continue }
                out[url.path] = Snapshot(fraction: p.fractionCompleted, completed: p.completedUnitCount, total: p.totalUnitCount)
            }
            return out
        }
    }
}
