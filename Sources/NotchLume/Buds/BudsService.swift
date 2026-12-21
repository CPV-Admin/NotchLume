import AppKit
import Combine
import SwiftUI
import IOBluetooth
import NotchLumeBuds

/// Fones Bluetooth: aparecem no notch quando abres a caixa (sem estarem ligados), com o botão
/// Emparelhar/Ligar; depois de ligados mostra L/C/R. A lógica Bluetooth está no módulo NotchLumeBuds.
@MainActor
final class BudsService: ObservableObject {
    enum Status: Equatable {
        case notPaired, paired, connecting(String), connected, failed(String)
    }

    /// O que o notch fechado mostra agora.
    struct Presence: Equatable {
        var key: String
        var name: String
        var kind: BudsKind
        var address: String?
        var profileID: String?
        var battery: BatteryInfo?
        var status: Status
    }

    @Published private(set) var presence: Presence?
    /// Fones de áudio ligados ao Mac, por endereço.
    @Published private(set) var connected: [String: ConnectedBuds] = [:]
    @Published private(set) var scanState = ""
    /// Muda quando uma imagem é escolhida (para as vistas recarregarem).
    @Published private(set) var imageRevision = 0

    let catalog = BudsCatalog()
    var isEnabled: () -> Bool = { true }
    /// Os avisos só aparecem com o notch fechado.
    var canShow: () -> Bool = { true }

    private let scanner = BudsScanner()
    private let connector = BudsConnector()
    private let watcher = ConnectedAudioWatcher()
    private var trigger = PresenceTrigger()
    private var hideWork: DispatchWorkItem?
    private var running = false
    private let paired = PairedCache()
    private var observers: [NSObjectProtocol] = []
    private var lastPrune = Date()

    init() {
        scanner.isPaired = { [paired] in paired.contains($0) }
        scanner.onState = { [weak self] s in
            self?.scanState = s
            notchLog("fones: \(s)")
        }
        scanner.onSighting = { [weak self] s in self?.handle(s) }
        if ProcessInfo.processInfo.environment["NOTCHLUME_BUDS_LOG"] != nil {
            scanner.onLog = { notchLog("fones: \($0)") }
        }
        connector.onState = { [weak self] s in self?.connectStateChanged(s) }
        watcher.onConnect = { [weak self] buds, device in self?.deviceConnected(buds, device) }
        watcher.onDisconnect = { [weak self] address in self?.deviceDisconnected(address) }
    }

    // MARK: Arranque

    func start() {
        guard !running, isEnabled() else { return }
        running = true
        paired.refresh()
        watcher.start()
        scanner.start()
        observeSleep()
        notchLog("fones: módulo ligado")
    }

    func stop() {
        guard running else { return }
        running = false
        scanner.stop()
        watcher.stop()
        connected = [:]
        hide()
        observers.forEach {
            NSWorkspace.shared.notificationCenter.removeObserver($0)
            DistributedNotificationCenter.default().removeObserver($0)
        }
        observers.removeAll()
    }

    /// Sem scan com o ecrã a dormir ou bloqueado (não há ninguém a ver o notch).
    private func observeSleep() {
        let ws = NSWorkspace.shared.notificationCenter
        let dn = DistributedNotificationCenter.default()
        let pause: (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.scanner.stop() } }
        let resume: (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.running else { return }
                self.scanner.start()
            }
        }
        observers.append(ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main, using: pause))
        observers.append(ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main, using: pause))
        observers.append(ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main, using: resume))
        observers.append(dn.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main, using: pause))
        observers.append(dn.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main, using: resume))
    }

    // MARK: Anúncios BLE

    private func handle(_ s: BudsSighting) {
        let now = Date()
        if now.timeIntervalSince(lastPrune) > 300 {
            trigger.prune(now: now)
            lastPrune = now
        }
        if let id = s.modelID, s.pairingMode, let n = s.name { catalog.learn(modelID: id, name: n) }
        if let a = s.address, let n = s.name { catalog.remember(address: a, name: n) }

        var address = s.address
        var name = s.name ?? address.flatMap { catalog.name(forAddress: $0) }
            ?? address.flatMap { IOBluetoothDevice(addressString: $0)?.name }
        let profile = catalog.profile(modelID: s.modelID, name: name)
        name = name ?? profile?.displayName
        guard let name else { return }
        // Sem endereço no anúncio: tenta um dispositivo emparelhado com o mesmo nome.
        if address == nil { address = paired.address(named: name) }
        guard let address else { return }

        let decision = trigger.observe(key: address, rssi: s.rssi, at: now)
        guard decision != .ignore else { return }
        let status = currentStatus(address)
        if decision == .update {
            guard var p = presence, p.key == address else { return }
            if let b = s.battery { p.battery = (p.battery ?? BatteryInfo()).merged(with: b) }
            switch p.status {
            case .connecting, .failed: break // a ligar ou com erro: fica como está até acabar
            default: p.status = status
            }
            presence = p
            return
        }
        guard isEnabled(), canShow() else { return }
        notchLog("fones: \(name) por perto (\(address), \(s.rssi) dBm, \(statusText(status)))")
        let p = Presence(key: address, name: profile?.displayName ?? name,
                         kind: profile?.kind ?? .guess(name: name), address: address,
                         profileID: profile?.id, battery: battery(for: address) ?? s.battery, status: status)
        show(p, seconds: 10)
    }

    private func currentStatus(_ address: String) -> Status {
        guard let dev = IOBluetoothDevice(addressString: address) else { return .notPaired }
        if dev.isConnected() { return .connected }
        return dev.isPaired() ? .paired : .notPaired
    }

    private func statusText(_ s: Status) -> String {
        switch s {
        case .notPaired: return "não emparelhados"
        case .paired: return "emparelhados"
        case .connecting(let m): return m
        case .connected: return "ligados"
        case .failed(let m): return "erro: \(m)"
        }
    }

    // MARK: Mostrar no notch

    private func show(_ p: Presence, seconds: TimeInterval) {
        withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) { presence = p }
        scheduleHide(after: seconds)
    }

    private func scheduleHide(after seconds: TimeInterval) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func hide() {
        hideWork?.cancel()
        guard presence != nil else { return }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.9)) { presence = nil }
    }

    /// Botão do notch: emparelha e liga, ou só liga.
    func connectShown() {
        guard var p = presence, let address = p.address else { return }
        if p.status == .connected { return }
        p.status = .connecting(p.status == .notPaired ? "A emparelhar…" : "A ligar…")
        presence = p
        hideWork?.cancel()
        notchLog("fones: \(p.status == .connecting("A emparelhar…") ? "a emparelhar" : "a ligar") \(p.name) (\(address))")
        connector.connect(address: address)
    }

    private func connectStateChanged(_ s: BudsConnectState) {
        guard var p = presence else { return }
        switch s {
        case .idle: return
        case .working(let m): p.status = .connecting(m)
        case .connected:
            p.status = .connected
            paired.refresh()
            notchLog("fones: \(p.name) ligados")
            scheduleHide(after: 6)
        case .failed(let m):
            // O macOS às vezes dá erro e o emparelhamento resulta na mesma: espera um pouco antes de dizer que falhou.
            let key = p.key
            notchLog("fones: o macOS diz que falhou (\(m)); a confirmar")
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, var cur = self.presence, cur.key == key else { return }
                if case .connected = cur.status { return }
                if let dev = IOBluetoothDevice(addressString: key), dev.isConnected() {
                    cur.status = .connected
                    self.scheduleHide(after: 6)
                } else {
                    cur.status = .failed(m)
                    notchLog("fones: falhou — \(m)")
                    self.scheduleHide(after: 8)
                }
                self.presence = cur
            }
            return
        }
        presence = p
    }

    // MARK: Fones ligados

    private func deviceConnected(_ buds: ConnectedBuds, _ device: IOBluetoothDevice) {
        guard running else { return }
        let isNew = connected[buds.address] == nil
        connected[buds.address] = buds
        paired.refresh()
        if isNew { notchLog("fones: \(buds.name) ligado (\(buds.address))") }
        // A bateria que o macOS sabe chega uns instantes depois.
        for delay in [2.5, 6.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, var c = self.connected[buds.address] else { return }
                c.battery = ConnectedAudioWatcher.battery(of: device) ?? c.battery
                self.connected[buds.address] = c
                self.refreshPresenceBattery(buds.address)
            }
        }
        guard isNew, isEnabled(), canShow() else {
            refreshPresenceBattery(buds.address)
            return
        }
        // Substitui o aviso "auscultadores ligados".
        let profile = catalog.profile(modelID: nil, name: buds.name)
        if var p = presence, p.key == buds.address {
            p.status = .connected
            p.battery = battery(for: buds.address) ?? p.battery
            presence = p
            scheduleHide(after: 6)
        } else {
            show(Presence(key: buds.address, name: profile?.displayName ?? buds.name, kind: profile?.kind ?? buds.kind,
                          address: buds.address, profileID: profile?.id, battery: battery(for: buds.address),
                          status: .connected), seconds: 5)
        }
    }

    private func deviceDisconnected(_ address: String) {
        if let c = connected.removeValue(forKey: address) { notchLog("fones: \(c.name) desligado") }
        if var p = presence, p.key == address, p.status == .connected {
            p.status = .paired
            presence = p
        }
    }

    /// Melhor bateria conhecida: macOS > anúncio.
    func battery(for address: String) -> BatteryInfo? {
        return connected[address]?.battery
    }

    private func refreshPresenceBattery(_ address: String) {
        guard var p = presence, p.key == address, let b = battery(for: address) else { return }
        p.battery = b
        if p.battery != presence?.battery { presence = p }
    }

    /// Bateria para os círculos do Hoje, pelo nome do dispositivo.
    func battery(named name: String) -> BatteryInfo? {
        guard let c = connected.values.first(where: { $0.name == name }) else { return nil }
        return battery(for: c.address)
    }

    /// Há fones de áudio Bluetooth com este nome ligados (o aviso antigo fica calado).
    func handlesDevice(named name: String) -> Bool {
        running && connected.values.contains { $0.name == name || name.contains($0.name) }
    }

    // MARK: Página dos fones

    /// Os fones da página: o primeiro ligado.
    var pageBuds: ConnectedBuds? {
        return connected.values.sorted { $0.name < $1.name }.first
    }

    func profile(for name: String) -> BudsProfile {
        catalog.ensureProfile(name: name, modelID: nil)
    }

    func imageURL(profileID: String?) -> URL? {
        catalog.imageURL(for: catalog.profiles.first { $0.id == profileID })
    }

    func setImage(_ url: URL?, forName name: String) {
        let p = profile(for: name)
        catalog.setImage(url, for: p.id)
        imageRevision += 1
        if var pr = presence, pr.name == name || pr.profileID == p.id {
            pr.profileID = p.id
            presence = pr
        }
    }

    // MARK: Teste (notchlume://fones/teste)

    func simulate(status: Status) {
        let p = Presence(key: "teste", name: "CMF Buds Pro 2", kind: .earbuds, address: nil,
                         profileID: catalog.profile(modelID: "F29566", name: nil)?.id,
                         battery: status == .connected
                            ? BatteryInfo(left: .init(percent: 80, charging: false), right: .init(percent: 75, charging: false),
                                          caseLevel: .init(percent: 60, charging: true))
                            : nil,
                         status: status)
        show(p, seconds: 8)
    }
}

/// Endereços emparelhados, lidos na thread principal e consultados pelo scanner na fila dele.
final class PairedCache: @unchecked Sendable {
    private let lock = NSLock()
    private var addresses: Set<String> = []
    private var names: [String: String] = [:]

    @MainActor
    func refresh() {
        var set: Set<String> = []
        var byName: [String: String] = [:]
        for dev in IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? [] {
            guard let raw = dev.addressString else { continue }
            let a = ClassicAddress.normalize(raw)
            set.insert(a)
            if let n = dev.name { byName[n] = a }
        }
        lock.lock()
        addresses = set
        names = byName
        lock.unlock()
    }

    func contains(_ address: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return addresses.contains(address)
    }

    func address(named name: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return names[name]
    }
}
