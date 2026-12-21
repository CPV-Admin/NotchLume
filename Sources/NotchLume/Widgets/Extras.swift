import AppKit
import Combine
import SwiftUI

// MARK: Batidas da música

/// Deteta as batidas (graves que sobem de repente) no som do sistema,
/// para o brilho do notch pulsar ao ritmo da música.
@MainActor
final class BeatDetector: ObservableObject {
    /// Muda a cada batida; a vista anima o brilho quando isto muda.
    @Published private(set) var beat = 0
    /// Força da última batida (0…1).
    private var lastStrength: Double = 0
    func strength() -> Double { lastStrength }

    private var listener: UUID?
    private var average: Float = 0
    private var lastBeat = Date.distantPast

    func setActive(_ on: Bool) {
        if on, listener == nil {
            listener = AudioSpectrum.shared.addListener { [weak self] levels in
                MainActor.assumeIsolated { self?.feed(levels) }
            }
            SpectrumGate.shared.retain()
        } else if !on, let id = listener {
            AudioSpectrum.shared.removeListener(id)
            listener = nil
            SpectrumGate.shared.release()
        }
    }

    private func feed(_ levels: [Float]) {
        guard let bass = levels.first else { return }
        // Média lenta dos graves: uma batida é um salto bem acima dela.
        average = average * 0.9 + bass * 0.1
        let now = Date()
        guard bass > 0.35, bass > average * 1.3, now.timeIntervalSince(lastBeat) > 0.22 else { return }
        lastBeat = now
        lastStrength = Double(min(1, (bass - average) / max(0.15, average) * 0.6 + 0.4))
        beat &+= 1
    }
}

// MARK: Avisos curtos no notch (olá, encomendas…)

@MainActor
final class ToastCenter: ObservableObject {
    struct Toast: Equatable {
        var symbol: String
        var text: String
        var detail: String
        var tint: Color
        var id = UUID()
    }

    @Published private(set) var current: Toast?
    private var hide: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []
    var greetingEnabled: () -> Bool = { true }

    func show(_ toast: Toast, seconds: Double = 4) {
        hide?.cancel()
        withAnimation(.spring(response: 0.5, dampingFraction: 0.72)) { current = toast }
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { self?.current = nil }
        }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func dismiss() {
        hide?.cancel()
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { current = nil }
    }

    /// Primeiro nome do utilizador do Mac.
    static var firstName: String {
        let full = NSFullUserName().trimmingCharacters(in: .whitespaces)
        return full.split(separator: " ").first.map(String.init) ?? NSUserName()
    }

    func startGreeting() {
        let center = DistributedNotificationCenter.default()
        observers.append(center.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.greetingEnabled() else { return }
                // Uma pausa para o ecrã de bloqueio sair antes de cumprimentar.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.greet() }
            }
        })
    }

    func greet() {
        let hour = Calendar.current.component(.hour, from: Date())
        let (hello, symbol, tint): (String, String, Color) = switch hour {
        case 6..<13: ("Bom dia", "sun.max.fill", Color(red: 1, green: 0.8, blue: 0.3))
        case 13..<20: ("Boa tarde", "sun.haze.fill", Color(red: 1, green: 0.6, blue: 0.3))
        default: ("Boa noite", "moon.stars.fill", Color(red: 0.62, green: 0.55, blue: 1))
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "pt_PT")
        f.dateFormat = "HH:mm"
        notchLog("olá: \(hello)")
        show(Toast(symbol: symbol, text: "\(hello), \(Self.firstName)", detail: f.string(from: Date()), tint: tint), seconds: 3.5)
    }
}

// MARK: Tempo passado em cada app

@MainActor
final class AppUsageTracker: ObservableObject {
    struct Entry: Identifiable {
        let bundleID: String
        let name: String
        let seconds: Double
        var id: String { bundleID }
    }

    /// Segundos por app, hoje.
    @Published private(set) var today: [String: Double] = [:]
    private var names: [String: String] = [:]
    private var currentApp: String?
    private var since = Date()
    private var paused = false
    private var day = AppUsageTracker.dayKey(Date())
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?

    private static func dayKey(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: d)
    }
    private var storeKey: String { "notchlume.usage.\(day)" }

    func start() {
        today = (UserDefaults.standard.dictionary(forKey: storeKey) as? [String: Double]) ?? [:]
        names = (UserDefaults.standard.dictionary(forKey: "notchlume.usage.names") as? [String: String]) ?? [:]
        if let app = NSWorkspace.shared.frontmostApplication { switchTo(app) }
        let ws = NSWorkspace.shared.notificationCenter
        observers.append(ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { if let app { self?.switchTo(app) } }
        })
        // Mac a dormir ou bloqueado não conta.
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.pause(true) }
            })
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.pause(false) }
            })
        }
        let dist = DistributedNotificationCenter.default()
        observers.append(dist.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pause(true) }
        })
        observers.append(dist.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pause(false) }
        })
        // Guarda de minuto a minuto (e muda de dia à meia-noite).
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
    }

    private func switchTo(_ app: NSRunningApplication) {
        flush()
        guard let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier else { return }
        currentApp = id
        if let name = app.localizedName, names[id] != name {
            names[id] = name
            UserDefaults.standard.set(names, forKey: "notchlume.usage.names")
        }
    }

    private func pause(_ on: Bool) {
        flush()
        paused = on
        since = Date()
    }

    /// Soma o tempo da app da frente desde a última vez.
    private func flush() {
        let now = Date()
        let key = Self.dayKey(now)
        if key != day {
            day = key
            today = [:]
        }
        if !paused, let app = currentApp {
            let dt = now.timeIntervalSince(since)
            if dt > 0, dt < 3 * 3600 { today[app, default: 0] += dt }
        }
        since = now
        UserDefaults.standard.set(today, forKey: storeKey)
    }

    /// As apps com mais tempo hoje.
    func top(_ n: Int) -> [Entry] {
        var t = today
        if !paused, let app = currentApp { t[app, default: 0] += Date().timeIntervalSince(since) }
        return t.sorted { $0.value > $1.value }.prefix(n).map {
            Entry(bundleID: $0.key, name: names[$0.key] ?? $0.key.components(separatedBy: ".").last ?? $0.key, seconds: $0.value)
        }
    }

    var totalToday: Double {
        today.values.reduce(0, +) + ((!paused && currentApp != nil) ? Date().timeIntervalSince(since) : 0)
    }

    static func format(_ s: Double) -> String {
        let m = Int(s / 60)
        return m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(max(m, 1)) min"
    }

    static func icon(_ bundleID: String) -> NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map { NSWorkspace.shared.icon(forFile: $0.path) }
    }
}
