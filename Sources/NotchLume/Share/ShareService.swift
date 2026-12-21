import AppKit
import Network
import NotchLumeShare
import SwiftUI

/// Partilha de ficheiros com o telemóvel pela rede local, ao estilo do AirDrop:
/// o telemóvel aparece por Bonjour, o outro lado aceita, vai cifrado e mostra o progresso no notch.
@MainActor
final class ShareService: ObservableObject {
    static let serviceType = "_notchlume._tcp"
    static let preferredPort: UInt16 = 52718

    struct Phone: Equatable, Identifiable {
        var id: String
        var name: String
        var endpoint: NWEndpoint
    }

    enum State: Equatable {
        case searching
        case choose([Phone])
        case waiting(String)
        case incoming(name: String, summary: String, code: String?)
        case transferring(title: String, fraction: Double, speed: String)
        case done(String, urls: [URL])
        case failed(String)
        /// O macOS não deixou usar a rede local.
        case needsPermission
    }

    @Published private(set) var state: State?

    var isEnabled: () -> Bool = { true }
    var onReceived: ([URL]) -> Void = { _ in }
    var onShow: () -> Void = {}

    private var listener: NWListener?
    private var browser: NWBrowser?
    private var phones: [Phone] = []
    private var channel: ShareChannel?
    private var task: Task<Void, Never>?
    private var decision: CheckedContinuation<Bool, Never>?
    private var picked: CheckedContinuation<Phone?, Never>?
    private var hideWork: DispatchWorkItem?
    private var browserStop: DispatchWorkItem?
    private var lastProgress = Date.distantPast
    private var speedMark: (date: Date, bytes: Int64) = (Date(), 0)
    private var speed = ""
    private var localNetworkDenied = false
    let store = SharePeerStore()

    private var me: ShareIdentity {
        ShareIdentity(id: store.myID, name: Host.current().localizedName ?? "Mac", kind: "mac")
    }

    var busy: Bool { task != nil }

    // MARK: Serviço

    func start() {
        guard listener == nil, isEnabled() else { return }
        listen(on: NWEndpoint.Port(rawValue: Self.preferredPort)!)
    }

    private func listen(on port: NWEndpoint.Port) {
        let params = NWParameters.tcp
        params.prohibitedInterfaceTypes = [.cellular]
        params.allowLocalEndpointReuse = true
        do {
            let l = try NWListener(using: params, on: port)
            var txt = NWTXTRecord()
            txt["id"] = me.id
            txt["kind"] = "mac"
            l.service = NWListener.Service(name: me.name, type: Self.serviceType, txtRecord: txt)
            l.newConnectionHandler = { [weak self] c in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.accept(c) } }
            }
            l.stateUpdateHandler = { [weak self] s in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        switch s {
                        case .ready: notchLog("partilha: à escuta na porta \(l.port?.rawValue ?? 0)")
                        case .failed(let e):
                            notchLog("partilha: serviço falhou — \(e)")
                            // Porta ocupada: usa outra qualquer.
                            if port != .any, self?.listener === l {
                                l.cancel()
                                self?.listener = nil
                                self?.listen(on: .any)
                            }
                        default: break
                        }
                    }
                }
            }
            l.serviceRegistrationUpdateHandler = { change in
                if case .add(let endpoint) = change { notchLog("partilha: anunciado como \(endpoint)") }
                if case .remove = change { notchLog("partilha: anúncio retirado") }
            }
            l.start(queue: .main)
            listener = l
        } catch {
            notchLog("partilha: não abriu o serviço — \(error)")
            if port != .any { listen(on: .any) }
        }
    }

    func stop() {
        cancel()
        listener?.cancel()
        listener = nil
        browser?.cancel()
        browser = nil
        phones = []
    }

    // MARK: Procura

    /// Procura telemóveis por algum tempo (só quando é preciso, para não gastar nada parado).
    func browse(for seconds: TimeInterval = 30) {
        browserStop?.cancel()
        let stop = DispatchWorkItem { [weak self] in
            self?.browser?.cancel()
            self?.browser = nil
        }
        browserStop = stop
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: stop)
        guard browser == nil else { return }
        phones = []
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.found(results) } }
        }
        b.stateUpdateHandler = { s in
            if case .failed(let e) = s { notchLog("partilha: procura falhou — \(e)") }
            if case .waiting(let e) = s {
                notchLog("partilha: procura à espera — \(e)")
                if "\(e)".contains("PolicyDenied") { DispatchQueue.main.async { MainActor.assumeIsolated { self.localNetworkDenied = true } } }
            }
            if case .ready = s { DispatchQueue.main.async { MainActor.assumeIsolated { self.localNetworkDenied = false } } }
        }
        b.start(queue: .main)
        browser = b
    }

    private func found(_ results: Set<NWBrowser.Result>) {
        var list: [Phone] = []
        for r in results {
            guard case .service(let name, _, _, _) = r.endpoint, case .bonjour(let txt) = r.metadata,
                  txt["kind"] == "android", let id = txt["id"] else { continue }
            if !list.contains(where: { $0.id == id }) { list.append(Phone(id: id, name: name, endpoint: r.endpoint)) }
        }
        phones = list.sorted { $0.name < $1.name }
        if !phones.isEmpty { notchLog("partilha: encontrados \(phones.map(\.name).joined(separator: ", "))") }
    }

    // MARK: Enviar

    func send(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        guard !busy else { return }
        onShow()
        set(.searching)
        browse(for: 60)
        task = Task { await self.runSend(urls) }
    }

    private func runSend(_ urls: [URL]) async {
        var temp: [URL] = []
        defer {
            temp.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) }
            finishTask()
        }
        do {
            // Espera até 8 s por um telemóvel; depois de aparecer o primeiro, mais um instante pelos outros.
            for _ in 0..<80 where phones.isEmpty {
                try await Task.sleep(for: .milliseconds(100))
            }
            guard !phones.isEmpty else {
                if localNetworkDenied { set(.needsPermission) } else { set(.failed("Telemóvel não encontrado"), hide: 6) }
                return
            }
            try await Task.sleep(for: .milliseconds(300))
            var phone = phones[0]
            if phones.count > 1 {
                set(.choose(phones))
                guard let chosen = await choose() else { throw ShareError.cancelled }
                phone = chosen
            }
            set(.waiting(phone.name))

            var files: [URL] = []
            var infos: [ShareFileInfo] = []
            for url in urls {
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
                var file = url
                if isDir.boolValue {
                    file = try await Self.zip(url)
                    temp.append(file)
                }
                let size = (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                files.append(file)
                infos.append(ShareFileInfo(name: file.lastPathComponent, size: size))
            }
            guard !files.isEmpty else { throw ShareError.protocolError("sem ficheiros") }

            let ch = ShareChannel(connection: NWConnection(to: phone.endpoint, using: .tcp))
            channel = ch
            try await ch.start()
            if let address = ch.remoteAddress, !ShareFiles.isLocalAddress(address) {
                throw ShareError.protocolError("fora da rede local")
            }
            let store = store
            let peer = try await ShareHandshake.client(ch, me: me, secret: { store.secret($0) })
            try await ch.sendMessage(ShareMessage("offer", files: infos))
            set(.waiting(peer.identity.name))
            let answer = try await withDeadline(90, ch) { try await ch.receiveMessage() }
            guard answer.t == "accept" else { throw ShareError.declined }
            store.save(peer.identity, secret: peer.pairSecret)

            let total = infos.reduce(Int64(0)) { $0 + $1.size }
            let title = summary(infos)
            startSpeed()
            set(.transferring(title: title, fraction: 0, speed: ""))
            try await ShareTransfer.send(ch, urls: files) { [weak self] done in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.progress(title, done, total) } }
            }
            notchLog("partilha: enviado \(title) para \(peer.identity.name)")
            set(.done("Enviado para \(peer.identity.name)", urls: []), hide: 4)
        } catch {
            fail(error)
        }
    }

    private static func zip(_ folder: URL) async throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nlshare-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appendingPathComponent(folder.lastPathComponent + ".zip")
        try await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-c", "-k", "--keepParent", folder.path, out.path]
            try p.run()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw ShareError.protocolError("não deu para comprimir a pasta") }
        }.value
        return out
    }

    // MARK: Receber

    private func accept(_ connection: NWConnection) {
        let ch = ShareChannel(connection: connection)
        guard !busy, isEnabled() else {
            connection.cancel()
            return
        }
        channel = ch
        task = Task { await self.runReceive(ch) }
    }

    private func runReceive(_ ch: ShareChannel) async {
        defer { finishTask() }
        var shown = false
        do {
            try await ch.start()
            guard let address = ch.remoteAddress, ShareFiles.isLocalAddress(address) else {
                notchLog("partilha: ligação de fora da rede local recusada")
                return
            }
            let store = store
            let me = me
            let peer = try await withDeadline(10, ch) { try await ShareHandshake.server(ch, me: me, secret: { store.secret($0) }) }
            let offer = try await withDeadline(120, ch) { try await ch.receiveMessage() }
            guard offer.t == "offer", let files = offer.files, !files.isEmpty, files.count <= 500,
                  files.allSatisfy({ $0.size >= 0 }) else { throw ShareError.protocolError("oferta inválida") }
            let total = files.reduce(Int64(0)) { $0 + $1.size }
            let title = summary(files)
            shown = true
            onShow()
            NSSound(named: "Glass")?.play()
            notchLog("partilha: \(peer.identity.name) quer enviar \(title)")
            set(.incoming(name: peer.identity.name, summary: "\(title) · \(DownloadMonitor.formatBytes(total))",
                          code: nil))
            guard await ask(timeout: 60) else {
                try? await ch.sendMessage(ShareMessage("decline"))
                state = nil
                return
            }
            store.save(peer.identity, secret: peer.pairSecret)
            let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            startSpeed()
            set(.transferring(title: title, fraction: 0, speed: ""))
            try await ch.sendMessage(ShareMessage("accept"))
            // O remetente pode demorar a confirmar o código: dá-lhe tempo até ao primeiro bocado.
            let watchdog = DispatchWorkItem { ch.close() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 130, execute: watchdog)
            defer { watchdog.cancel() }
            let urls = try await ShareTransfer.receive(ch, files: files, into: folder) { [weak self] done in
                watchdog.cancel()
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.progress(title, done, total) } }
            }
            urls.forEach { Self.quarantine($0) }
            notchLog("partilha: recebido \(title) de \(peer.identity.name)")
            onReceived(urls)
            NSSound(named: "Hero")?.play()
            set(.done(urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) ficheiros recebidos", urls: urls), hide: 8)
        } catch {
            if shown { fail(error) } else { notchLog("partilha: ligação falhou — \(error.localizedDescription)") }
        }
    }

    // MARK: Botões do notch

    func answer(_ yes: Bool) {
        let c = decision
        decision = nil
        c?.resume(returning: yes)
    }

    func pick(_ phone: Phone?) {
        let c = picked
        picked = nil
        c?.resume(returning: phone)
    }

    func cancel() {
        answer(false)
        pick(nil)
        task?.cancel()
        channel?.close()
        hide()
    }

    func openLocalNetworkSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
            NSWorkspace.shared.open(url)
        }
        hide()
    }

    func openDone(_ urls: [URL]) {
        if urls.count == 1 { NSWorkspace.shared.open(urls[0]) } else { NSWorkspace.shared.activateFileViewerSelecting(urls) }
        hide()
    }

    func hide() {
        hideWork?.cancel()
        withAnimation(.spring(response: 0.4, dampingFraction: 0.9)) { state = nil }
    }

    // MARK: Ajudas

    private func ask(timeout: TimeInterval) async -> Bool {
        let timer = DispatchWorkItem { [weak self] in self?.answer(false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: timer)
        defer { timer.cancel() }
        return await withCheckedContinuation { decision = $0 }
    }

    private func choose() async -> Phone? {
        let timer = DispatchWorkItem { [weak self] in self?.pick(nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: timer)
        defer { timer.cancel() }
        return await withCheckedContinuation { picked = $0 }
    }

    /// Fecha a ligação se o outro lado não responder a tempo.
    private func withDeadline<T: Sendable>(_ seconds: TimeInterval, _ ch: ShareChannel,
                                           _ work: () async throws -> T) async throws -> T {
        let timer = DispatchWorkItem { ch.close() }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: timer)
        defer { timer.cancel() }
        return try await work()
    }

    /// Como o AirDrop: o Gatekeeper verifica o que veio de fora antes de abrir apps ou scripts.
    private static func quarantine(_ url: URL) {
        let value = String(format: "0083;%x;NotchLume;", Int(Date().timeIntervalSince1970))
        _ = value.withCString { setxattr(url.path, "com.apple.quarantine", $0, strlen($0), 0, 0) }
    }

    private func summary(_ files: [ShareFileInfo]) -> String {
        files.count == 1 ? ShareFiles.safeName(files[0].name) : "\(files.count) ficheiros"
    }

    private func startSpeed() {
        speedMark = (Date(), 0)
        speed = ""
        lastProgress = .distantPast
    }

    private func progress(_ title: String, _ done: Int64, _ total: Int64) {
        guard case .transferring = state else { return }
        let now = Date()
        guard now.timeIntervalSince(lastProgress) > 0.1 || done == total else { return }
        lastProgress = now
        let elapsed = now.timeIntervalSince(speedMark.date)
        if elapsed >= 0.6 {
            speed = DownloadMonitor.formatBytes(Int64(Double(done - speedMark.bytes) / elapsed)) + "/s"
            speedMark = (now, done)
        }
        state = .transferring(title: title, fraction: total > 0 ? Double(done) / Double(total) : 1, speed: speed)
    }

    private func set(_ new: State, hide seconds: TimeInterval? = nil) {
        hideWork?.cancel()
        withAnimation(.spring(response: 0.45, dampingFraction: 0.82)) { state = new }
        if let seconds {
            let work = DispatchWorkItem { [weak self] in self?.hide() }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        }
    }

    private func fail(_ error: Error) {
        if Task.isCancelled { return }
        let text: String
        switch error {
        case ShareError.cancelled: state = nil; return
        case ShareError.declined: text = "Recusado no telemóvel"
        case ShareError.closed, ShareError.timeout: text = "A ligação caiu"
        default: text = "Falhou a transferência"
        }
        notchLog("partilha: \(text) — \(error.localizedDescription)")
        set(.failed(text), hide: 6)
    }

    private func finishTask() {
        channel?.close()
        channel = nil
        task = nil
        browse(for: 5)
    }
}

/// Dispositivos já emparelhados (segredo de cada um), num ficheiro só legível pelo utilizador.
final class SharePeerStore: @unchecked Sendable {
    struct Entry: Codable {
        var name: String
        var secret: Data
    }

    private struct File: Codable {
        var myID: String
        var peers: [String: Entry]
    }

    private let lock = NSLock()
    private var file: File
    private let url: URL

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NotchLume/Partilha")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("dispositivos.json")
        if let data = try? Data(contentsOf: url), let f = try? JSONDecoder().decode(File.self, from: data) {
            file = f
        } else {
            file = File(myID: UUID().uuidString, peers: [:])
            write()
        }
    }

    var myID: String { lock.withLock { file.myID } }
    var names: [String] { lock.withLock { file.peers.values.map(\.name).sorted() } }
    func secret(_ id: String) -> Data? { lock.withLock { file.peers[id]?.secret } }

    func save(_ peer: ShareIdentity, secret: Data) {
        lock.withLock {
            file.peers[peer.id] = Entry(name: peer.name, secret: secret)
            write()
        }
    }

    func forgetAll() {
        lock.withLock {
            file.peers = [:]
            write()
        }
    }

    private func write() {
        guard let data = try? JSONEncoder().encode(file) else { return }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
