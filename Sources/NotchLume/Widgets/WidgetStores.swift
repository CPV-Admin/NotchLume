import AppKit
import SwiftUI

// MARK: - Prateleira de ficheiros

struct ShelfItem: Identifiable, Hashable {
    let url: URL
    var id: String { url.path }
    var name: String { url.lastPathComponent }
    var icon: NSImage { NSWorkspace.shared.icon(forFile: url.path) }
    var exists: Bool { FileManager.default.fileExists(atPath: url.path) }
}

@MainActor
final class ShelfStore: ObservableObject {
    @Published private(set) var items: [ShelfItem] = []
    @Published var selection: Set<String> = []

    private let key = "notchlume.shelf.paths"

    init() {
        let paths = UserDefaults.standard.stringArray(forKey: key) ?? []
        items = paths.map { ShelfItem(url: URL(fileURLWithPath: $0)) }.filter(\.exists)
    }

    func add(_ urls: [URL]) {
        var changed = false
        for url in urls where !items.contains(where: { $0.url == url }) {
            items.append(ShelfItem(url: url))
            changed = true
        }
        if changed { persist() }
    }

    func remove(_ item: ShelfItem) {
        items.removeAll { $0 == item }
        selection.remove(item.id)
        persist()
    }

    func clear() {
        items.removeAll()
        selection.removeAll()
        persist()
    }

    /// Itens a usar nas ações: a seleção, ou todos se nada estiver selecionado.
    var actionTargets: [URL] {
        let chosen = items.filter { selection.contains($0.id) }
        return (chosen.isEmpty ? items : chosen).map(\.url)
    }

    func toggleSelection(_ item: ShelfItem) {
        if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
    }

    func airDrop() {
        let urls = actionTargets
        guard !urls.isEmpty, let service = NSSharingService(named: .sendViaAirDrop) else { return }
        if service.canPerform(withItems: urls) {
            NSApp.activate(ignoringOtherApps: true)
            service.perform(withItems: urls)
        }
    }

    func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting(actionTargets)
    }

    func open(_ item: ShelfItem) {
        NSWorkspace.shared.open(item.url)
    }

    func prune() {
        let before = items.count
        items = items.filter(\.exists)
        if items.count != before { persist() }
    }

    private func persist() {
        UserDefaults.standard.set(items.map(\.url.path), forKey: key)
    }
}

// MARK: - Temporizador de foco (Pomodoro)

@MainActor
final class FocusTimer: ObservableObject {
    enum Phase { case focus, rest
        var label: String { self == .focus ? "Foco" : "Pausa" }
    }

    @Published private(set) var phase: Phase = .focus
    @Published private(set) var remaining: TimeInterval
    @Published private(set) var isRunning = false
    @Published private(set) var completedFocusSessions = 0
    /// Muda de valor quando uma fase termina, para o notch pulsar.
    @Published private(set) var completionPulse = 0

    private let settings: SettingsStore
    private var endDate: Date?
    private var timer: Timer?

    init(settings: SettingsStore) {
        self.settings = settings
        remaining = settings.focusMinutes * 60
    }

    var phaseDuration: TimeInterval {
        (phase == .focus ? settings.focusMinutes : settings.breakMinutes) * 60
    }

    var progress: Double {
        let total = phaseDuration
        return total > 0 ? 1 - remaining / total : 0
    }

    var isActive: Bool { isRunning || remaining < phaseDuration - 0.5 }

    var remainingText: String {
        let secs = Int(remaining.rounded(.up))
        return String(format: "%d:%02d", secs / 60, secs % 60)
    }

    func toggle() { isRunning ? pause() : start() }

    func start() {
        guard !isRunning else { return }
        if remaining <= 0 { remaining = phaseDuration }
        endDate = Date().addingTimeInterval(remaining)
        isRunning = true
        timer?.invalidate()
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func pause() {
        guard isRunning else { return }
        tick()
        isRunning = false
        timer?.invalidate()
        timer = nil
        endDate = nil
    }

    func reset() {
        pause()
        phase = .focus
        remaining = phaseDuration
    }

    func skip() {
        let wasRunning = isRunning
        pause()
        advancePhase(countSession: false)
        if wasRunning { start() }
    }

    /// Ajusta a duração quando as Definições mudam e o temporizador está parado no início.
    func syncWithSettings() {
        if !isRunning && !isActive { remaining = phaseDuration }
    }

    private func tick() {
        guard let endDate else { return }
        remaining = max(0, endDate.timeIntervalSinceNow)
        if remaining <= 0 {
            timer?.invalidate()
            timer = nil
            isRunning = false
            self.endDate = nil
            if settings.focusSound { NSSound(named: phase == .focus ? "Glass" : "Hero")?.play() }
            completionPulse += 1
            advancePhase(countSession: true)
            start()
        }
    }

    private func advancePhase(countSession: Bool) {
        if phase == .focus {
            if countSession { completedFocusSessions += 1 }
            phase = .rest
        } else {
            phase = .focus
        }
        remaining = phaseDuration
    }
}

// MARK: - Notas rápidas

@MainActor
final class NotesStore: ObservableObject {
    @Published var text: String {
        didSet { scheduleSave() }
    }

    private var saveWork: DispatchWorkItem?
    private let fileURL: URL

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("NotchLume", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        fileURL = support.appendingPathComponent("notas.txt")
        text = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveNow() }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func saveNow() {
        saveWork?.cancel()
        try? text.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    func copyAll() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    var wordCount: Int {
        text.split { $0.isWhitespace || $0.isNewline }.count
    }
}
