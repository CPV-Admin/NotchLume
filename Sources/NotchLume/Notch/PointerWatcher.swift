import AppKit

/// Onde anda o rato, para todos os notches e para a barra preta.
///
/// Ouvir cada movimento custava 10 a 30% de um núcleo: um rato rápido manda centenas por segundo e cada notch
/// tratava-os todos. Assim lê-se a posição 20 vezes por segundo, e 60 quando ele se mexe perto do topo de um ecrã.
@MainActor
final class PointerWatcher {
    static let shared = PointerWatcher()

    private static let slow = 1.0 / 20
    private static let fast = 1.0 / 60
    /// Distância ao topo do ecrã a partir da qual se lê mais depressa.
    private static let nearTop: CGFloat = 260

    private var listeners: [UUID: (NSPoint) -> Void] = [:]
    private var timer: Timer?
    private var last = NSPoint(x: CGFloat.infinity, y: 0)
    private var lastMove: TimeInterval = 0
    private var skipped = false

    #if DEBUG
    /// Para testes: finge que o rato está aqui, sem mexer no verdadeiro.
    static var simulated: NSPoint?
    static var location: NSPoint { simulated ?? NSEvent.mouseLocation }
    #else
    static var location: NSPoint { NSEvent.mouseLocation }
    #endif

    func add(_ listener: @escaping (NSPoint) -> Void) -> UUID {
        let id = UUID()
        listeners[id] = listener
        if timer == nil { schedule(Self.slow) }
        return id
    }

    func remove(_ id: UUID) {
        listeners[id] = nil
        if listeners.isEmpty {
            timer?.invalidate()
            timer = nil
        }
    }

    private func schedule(_ interval: TimeInterval) {
        timer?.invalidate()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = interval * 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        let point = Self.location
        let now = ProcessInfo.processInfo.systemUptime
        if point != last {
            last = point
            lastMove = now
        } else if !skipped {
            // Parado, metade das leituras chega (o notch pode ter mudado de tamanho debaixo dele).
            skipped = true
            return
        }
        skipped = false
        for listener in Array(listeners.values) { listener(point) }
        guard timer != nil else { return }
        let interval = now - lastMove < 0.3 && isNearTop(point) ? Self.fast : Self.slow
        if timer?.timeInterval != interval { schedule(interval) }
    }

    private func isNearTop(_ point: NSPoint) -> Bool {
        NSScreen.screens.contains { NSMouseInRect(point, $0.frame, false) && $0.frame.maxY - point.y < Self.nearTop }
    }
}
