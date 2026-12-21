import AppKit
import ApplicationServices
import Combine
import EventKit
import IOKit.ps
import SwiftUI

// MARK: - Bateria do Mac

@MainActor
final class BatteryMonitor: ObservableObject {
    @Published private(set) var hasBattery = false
    @Published private(set) var level: Int = 100
    @Published private(set) var isCharging = false
    @Published private(set) var isPluggedIn = false
    /// Minutos até acabar (ou até carregar); nil se o sistema ainda está a calcular.
    @Published private(set) var minutesRemaining: Int?
    /// Modo de Pouca Energia (poupança de bateria).
    @Published private(set) var isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    private var powerStateObserver: NSObjectProtocol?

    /// Amarelo em Pouca Energia, verde a carregar (ou ligado à corrente), branco no resto.
    var tint: Color {
        if isLowPowerMode { return Color(red: 1, green: 0.84, blue: 0.2) }
        if isCharging || isPluggedIn { return .green }
        return .white
    }

    /// Chamado quando o carregador é ligado ou a bateria passa os 20 % / 10 %.
    var onEvent: ((BatteryMonitor, _ lowWarning: Bool) -> Void)?

    private var runLoopSource: CFRunLoopSource?
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        refresh(notify: false)
        powerStateObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled }
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let monitor = Unmanaged<BatteryMonitor>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.refresh(notify: true) }
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = source
        }
    }

    func refresh(notify: Bool) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return }
        let wasPlugged = isPluggedIn
        let oldLevel = level
        var found = false
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            found = true
            let current = d[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = d[kIOPSMaxCapacityKey] as? Int ?? 100
            level = max > 0 ? Int((Double(current) / Double(max) * 100).rounded()) : current
            isCharging = d[kIOPSIsChargingKey] as? Bool ?? false
            isPluggedIn = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            let minutes = isCharging ? d[kIOPSTimeToFullChargeKey] as? Int : d[kIOPSTimeToEmptyKey] as? Int
            minutesRemaining = (minutes ?? -1) > 0 ? minutes : nil
        }
        hasBattery = found
        isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        guard notify, found else { return }
        if isPluggedIn && !wasPlugged {
            onEvent?(self, false)
        } else if !isPluggedIn, [20, 10].contains(where: { oldLevel > $0 && level <= $0 }) {
            onEvent?(self, true)
        }
    }

    var symbol: String {
        if isCharging || isPluggedIn { return "battery.100percent.bolt" }
        switch level {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    var detail: String {
        if isPluggedIn && !isCharging { return level >= 99 ? "Carregada" : "Ligada à corrente" }
        guard let m = minutesRemaining else { return isCharging ? "A carregar" : "Bateria" }
        let text = m >= 60 ? "\(m / 60) h \(String(format: "%02d", m % 60))" : "\(m) min"
        return isCharging ? "Cheia em \(text)" : "Faltam \(text)"
    }
}

// MARK: - Dispositivos Bluetooth (AirPods, auscultadores, ratos…)

struct BluetoothDevice: Identifiable, Equatable {
    let name: String
    let kind: String
    /// Nível principal, ou o menor dos auriculares (esq./dir.).
    let level: Int?
    let left: Int?
    let right: Int?
    let caseLevel: Int?
    var id: String { name }

    var symbol: String {
        let n = name.lowercased(), k = kind.lowercased()
        if n.contains("airpods max") { return "airpodsmax" }
        if n.contains("airpods pro") { return "airpodspro" }
        if n.contains("airpods") { return "airpods" }
        if n.contains("beats") { return "beats.headphones" }
        if k.contains("headphone") || k.contains("headset") || k.contains("auscult") { return "headphones" }
        if k.contains("mouse") { return "magicmouse" }
        if k.contains("keyboard") { return "keyboard" }
        if k.contains("trackpad") { return "rectangle.and.hand.point.up.left" }
        if k.contains("phone") { return "iphone" }
        if k.contains("speaker") { return "hifispeaker" }
        if k.contains("game") { return "gamecontroller" }
        return "dot.radiowaves.left.and.right"
    }

    var detail: String? {
        if let left, let right {
            var s = "E \(left)% · D \(right)%"
            if let caseLevel { s += " · Caixa \(caseLevel)%" }
            return s
        }
        return nil
    }
}

/// Lê os dispositivos ligados e a bateria deles com o `system_profiler` (cerca de 0,2 s, fora da thread principal).
@MainActor
final class BluetoothMonitor: ObservableObject {
    @Published private(set) var devices: [BluetoothDevice] = []
    private var timer: Timer?
    private var loading = false

    func start() {
        refresh()
        let t = Timer(timeInterval: 90, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func refresh(completion: (() -> Void)? = nil) {
        guard !loading else { return }
        loading = true
        Task.detached(priority: .utility) {
            let result = Self.load()
            await MainActor.run {
                self.loading = false
                if self.devices != result { self.devices = result }
                completion?()
            }
        }
    }

    /// O dispositivo cujo nome bate com uma saída de áudio (ex.: os AirPods escolhidos como saída).
    func device(named name: String) -> BluetoothDevice? {
        devices.first { $0.name == name } ?? devices.first { name.contains($0.name) || $0.name.contains(name) }
    }

    nonisolated private static func load() -> [BluetoothDevice] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        p.arguments = ["SPBluetoothDataType", "-json", "-detailLevel", "basic"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let controllers = json["SPBluetoothDataType"] as? [[String: Any]] else { return [] }
        var result: [BluetoothDevice] = []
        for controller in controllers {
            for entry in controller["device_connected"] as? [[String: Any]] ?? [] {
                for (name, value) in entry {
                    guard let info = value as? [String: Any] else { continue }
                    func pct(_ key: String) -> Int? {
                        guard let s = info[key] as? String else { return nil }
                        return Int(s.filter(\.isNumber))
                    }
                    let left = pct("device_batteryLevelLeft"), right = pct("device_batteryLevelRight")
                    let main = pct("device_batteryLevelMain") ?? pct("device_batteryLevel")
                        ?? [left, right].compactMap { $0 }.min()
                    result.append(BluetoothDevice(name: name, kind: info["device_minorType"] as? String ?? "",
                                                  level: main, left: left, right: right,
                                                  caseLevel: pct("device_batteryLevelCase")))
                }
            }
        }
        return result.sorted { ($0.level != nil ? 0 : 1, $0.name) < ($1.level != nil ? 0 : 1, $1.name) }
    }
}

// MARK: - Brilho do ecrã (DisplayServices, framework privada)

@MainActor
final class BrightnessController: ObservableObject {
    @Published private(set) var brightness: Float = 0.5
    @Published private(set) var available = false
    var onExternalChange: ((Float) -> Void)?

    // Retroiluminação do teclado (CoreBrightness, KeyboardBrightnessClient).
    @Published private(set) var keyboardBrightness: Float = 0
    @Published private(set) var keyboardAvailable = false
    var onKeyboardChange: ((Float) -> Void)?
    private var keyboardClient: NSObject?
    private var keyboardID: UInt64 = 0
    private var lastOwnKeyboardSet = Date.distantPast
    private typealias KBGetter = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias KBSetter = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool

    private typealias Getter = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias Setter = @convention(c) (UInt32, Float) -> Int32
    private var getter: Getter?
    private var setter: Setter?
    private var timer: Timer?
    private var lastOwnSet = Date.distantPast

    init() {
        if let h = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW),
           let g = dlsym(h, "DisplayServicesGetBrightness"), let s = dlsym(h, "DisplayServicesSetBrightness") {
            getter = unsafeBitCast(g, to: Getter.self)
            setter = unsafeBitCast(s, to: Setter.self)
        }
        if let v = read() {
            available = true
            brightness = v
        }
        setUpKeyboard()
    }

    private func setUpKeyboard() {
        Bundle(path: "/System/Library/PrivateFrameworks/CoreBrightness.framework")?.load()
        guard let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else { return }
        let client = cls.init()
        let idsSel = NSSelectorFromString("copyKeyboardBacklightIDs")
        guard client.responds(to: idsSel),
              let ids = client.perform(idsSel)?.takeRetainedValue() as? [NSNumber] else { return }
        let builtInSel = NSSelectorFromString("isKeyboardBuiltIn:")
        typealias BuiltIn = @convention(c) (AnyObject, Selector, UInt64) -> Bool
        let isBuiltIn: (UInt64) -> Bool = { id in
            guard client.responds(to: builtInSel) else { return true }
            return unsafeBitCast(client.method(for: builtInSel), to: BuiltIn.self)(client, builtInSel, id)
        }
        guard let id = ids.map(\.uint64Value).first(where: isBuiltIn) ?? ids.first?.uint64Value else { return }
        keyboardClient = client
        keyboardID = id
        if let v = readKeyboard() {
            keyboardAvailable = true
            keyboardBrightness = v
        }
    }

    private func readKeyboard() -> Float? {
        let sel = NSSelectorFromString("brightnessForKeyboard:")
        guard let client = keyboardClient, client.responds(to: sel) else { return nil }
        return unsafeBitCast(client.method(for: sel), to: KBGetter.self)(client, sel, keyboardID)
    }

    func setKeyboard(_ value: Float) {
        let sel = NSSelectorFromString("setBrightness:forKeyboard:")
        guard let client = keyboardClient, client.responds(to: sel) else { return }
        let v = max(0, min(1, value))
        if unsafeBitCast(client.method(for: sel), to: KBSetter.self)(client, sel, v, keyboardID) {
            lastOwnKeyboardSet = Date()
            keyboardBrightness = v
        }
    }

    /// Ecrã com notch (o embutido) ou o principal.
    private var displayID: UInt32 {
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main
        return (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            ?? CGMainDisplayID()
    }

    private func read() -> Float? {
        guard let getter else { return nil }
        var v: Float = 0
        return getter(displayID, &v) == 0 ? v : nil
    }

    /// Vigia mudanças (teclas de brilho, sensor de luz) para o aviso no notch.
    func startWatching() {
        guard available || keyboardAvailable, timer == nil else { return }
        let t = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stopWatching() {
        timer?.invalidate()
        timer = nil
    }

    private func poll() {
        // Ignora o que nós próprios mudámos com os controlos deslizantes.
        if let v = read(), abs(v - brightness) > 0.004 {
            brightness = v
            if Date().timeIntervalSince(lastOwnSet) > 0.8 { onExternalChange?(v) }
        }
        if keyboardAvailable, let k = readKeyboard(), abs(k - keyboardBrightness) > 0.004 {
            keyboardBrightness = k
            // O teclado apaga-se/acende-se sozinho quando está parado: só avisa se houve teclado/rato há pouco.
            let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
            if Date().timeIntervalSince(lastOwnKeyboardSet) > 0.8 && idle < 3 { onKeyboardChange?(k) }
        }
    }

    func refresh() {
        if let v = read() { brightness = v }
        if let k = readKeyboard() { keyboardBrightness = k }
    }

    func set(_ value: Float) {
        let v = max(0, min(1, value))
        guard let setter, setter(displayID, v) == 0 else { return }
        lastOwnSet = Date()
        brightness = v
    }
}

// MARK: - Calendário

struct UpcomingEvent: Identifiable, Equatable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let color: Color
    let location: String?
    let url: URL?
}

@MainActor
final class CalendarStore: ObservableObject {
    enum Access { case unknown, granted, denied }
    @Published private(set) var access: Access = .unknown
    @Published private(set) var events: [UpcomingEvent] = []

    private let store = EKEventStore()
    private var observer: NSObjectProtocol?
    private var timer: Timer?

    init() {
        access = Self.currentAccess()
    }

    private static func currentAccess() -> Access {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return .granted
        case .notDetermined: return .unknown
        default: return .denied
        }
    }

    func start() {
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        reload()
    }

    func requestAccess() {
        NSApp.activate(ignoringOtherApps: true)
        store.requestFullAccessToEvents { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.access = Self.currentAccess()
                if self.access == .granted { self.store.reset() }
                self.reload()
            }
        }
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }

    func reload() {
        access = Self.currentAccess()
        guard access == .granted else { events = []; return }
        let now = Date()
        let cal = Calendar.current
        // Até ao fim de amanhã: à noite ainda se vê o que vem de manhã.
        let end = cal.date(byAdding: .day, value: 2, to: cal.startOfDay(for: now)) ?? now.addingTimeInterval(86400)
        let predicate = store.predicateForEvents(withStart: now.addingTimeInterval(-3 * 3600), end: end, calendars: nil)
        let found = store.events(matching: predicate)
            .filter { $0.endDate > now && $0.status != .canceled }
            .sorted { ($0.isAllDay ? 1 : 0, $0.startDate) < ($1.isAllDay ? 1 : 0, $1.startDate) }
            .prefix(6)
            .map { e in
                UpcomingEvent(id: e.eventIdentifier ?? UUID().uuidString, title: e.title ?? "Sem título",
                              start: e.startDate, end: e.endDate, isAllDay: e.isAllDay,
                              color: Color(nsColor: e.calendar?.color ?? .systemBlue),
                              location: e.location?.isEmpty == false ? e.location : nil,
                              url: e.url ?? Self.meetingURL(in: [e.location, e.notes]))
            }
        let list = Array(found)
        if list != events { events = list }
    }

    /// Procura um link de videochamada (Zoom, Meet, Teams…) na localização ou nas notas.
    private static func meetingURL(in texts: [String?]) -> URL? {
        let hosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com", "facetime.apple.com", "webex.com"]
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        for text in texts.compactMap({ $0 }) {
            for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let url = match.url, let host = url.host, hosts.contains(where: { host.hasSuffix($0) }) { return url }
            }
        }
        return nil
    }

    func open(_ event: UpcomingEvent) {
        if let url = event.url {
            NSWorkspace.shared.open(url)
        } else {
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
                NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
            }
        }
    }
}

// MARK: - Avisos rápidos no notch fechado

enum HUDKind: Equatable {
    case volume(Float, muted: Bool)
    case brightness(Float)
    case keyboard(Float)
    case battery(level: Int, charging: Bool, low: Bool)
    case device(name: String, symbol: String, level: Int?)

    var category: Int {
        switch self {
        case .volume: return 0
        case .brightness: return 1
        case .battery: return 2
        case .device: return 3
        case .keyboard: return 4
        }
    }
}

@MainActor
final class HUDCenter: ObservableObject {
    @Published private(set) var current: HUDKind?
    private var hideWork: DispatchWorkItem?

    func show(_ kind: HUDKind, duration: TimeInterval = 1.8) {
        let animate = current?.category != kind.category
        if animate {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { current = kind }
        } else {
            current = kind
        }
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.spring(response: 0.4, dampingFraction: 0.9)) { self?.current = nil }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    /// Atualiza o aviso que está à vista sem prolongar o tempo (ex.: chegou a bateria dos AirPods).
    func update(_ kind: HUDKind) {
        guard let current, current.category == kind.category else { return }
        self.current = kind
    }

    func dismiss() {
        hideWork?.cancel()
        current = nil
    }
}

// MARK: - Cronómetro

@MainActor
final class Stopwatch: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var laps: [TimeInterval] = []
    /// Tempo acumulado antes do arranque atual.
    @Published private(set) var accumulated: TimeInterval = 0
    @Published private(set) var startedAt: Date?

    var hasTime: Bool { isRunning || accumulated > 0 }

    func elapsed(at date: Date = Date()) -> TimeInterval {
        accumulated + (startedAt.map { date.timeIntervalSince($0) } ?? 0)
    }

    func toggle() { isRunning ? pause() : start() }

    func start() {
        guard !isRunning else { return }
        startedAt = Date()
        isRunning = true
    }

    func pause() {
        guard isRunning else { return }
        accumulated = elapsed()
        startedAt = nil
        isRunning = false
    }

    func reset() {
        isRunning = false
        startedAt = nil
        accumulated = 0
        laps = []
    }

    func lap() {
        guard hasTime else { return }
        laps.insert(elapsed(), at: 0)
    }

    static func format(_ t: TimeInterval, hundredths: Bool = true) -> String {
        let total = max(0, t)
        let s = Int(total)
        let cs = Int((total - Double(s)) * 100)
        let body = s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
        return hundredths && s < 3600 ? body + String(format: ",%02d", cs) : body
    }
}

// MARK: - Ecrã inteiro

/// Sabe se a app da frente está em ecrã inteiro no ecrã do notch (a janela dela cobre o ecrã todo,
/// incluindo a faixa da barra de menus). Não precisa de autorizações: só lê os limites das janelas.
@MainActor
final class FullscreenDetector: ObservableObject {
    @Published private(set) var isFullscreen = false
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // A animação de entrada em ecrã inteiro demora um pouco.
                for delay in [0.1, 0.8] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self?.check() }
                }
            })
        }
        let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        check()
    }

    /// Teste: finge ecrã inteiro até esta data (notchlume://ecrainteiro).
    var simulateUntil: Date?

    func check() {
        let value = (simulateUntil.map { Date() < $0 } ?? false) || Self.detect()
        if value != isFullscreen { isFullscreen = value }
    }

    private static func detect() -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else { return false }
        // Com Acessibilidade (já pedida para as teclas de média) a resposta é exata.
        if AXIsProcessTrusted() {
            let element = AXUIElementCreateApplication(app.processIdentifier)
            var window: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &window) == .success,
                  let window else { return false }
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window as! AXUIElement, "AXFullScreen" as CFString, &value) == .success
            else { return false }
            return (value as? Bool) ?? false
        }
        return geometricGuess(pid: app.processIdentifier)
    }

    /// Sem Acessibilidade: janela da app da frente com a largura e a altura todas do ecrã do notch,
    /// abaixo (ou por cima) da faixa da barra de menus. Pode confundir uma janela maximizada com a Dock escondida.
    private static func geometricGuess(pid: pid_t) -> Bool {
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main,
              let primary = NSScreen.screens.first else { return false }
        let f = screen.frame
        let top = primary.frame.maxY - f.maxY
        let inset = max(screen.safeAreaInsets.top, f.maxY - screen.visibleFrame.maxY)
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        return list.contains { info in
            guard (info[kCGWindowOwnerPID as String] as? Int32) == pid,
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let b = CGRect(dictionaryRepresentation: dict) else { return false }
            let startsAtTop = abs(b.minY - top) < 2 || abs(b.minY - (top + inset)) < 2
            return abs(b.minX - f.minX) < 2 && abs(b.width - f.width) < 2 && startsAtTop
                && abs(b.maxY - (top + f.height)) < 2
        }
    }
}
