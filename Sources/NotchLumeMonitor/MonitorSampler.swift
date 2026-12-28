import Foundation

/// Tudo o que um ciclo de amostragem mede, de uma só vez.
public struct MonitorSnapshot: Sendable {
    public var date: Date
    public var cpu: CPUReading
    public var memory: MemoryReading
    public var storage: StorageReading
    public var network: NetworkReading
    public var processes: ProcessReading
}

public enum SamplingInterval: Double, CaseIterable, Identifiable, Sendable {
    case oneSecond = 1, twoSeconds = 2, fiveSeconds = 5
    public var id: Double { rawValue }
    public var label: String { "\(Int(rawValue)) s" }
}

/// Um único ciclo de amostragem partilhado por todos os coletores, fora da thread principal.
/// Só corre enquanto alguém o pediu (`start`); parado, não gasta nada.
public final class MonitorSampler: @unchecked Sendable {
    private let queue = DispatchQueue(label: "notchlume.monitor.sampler", qos: .utility)
    private var timer: DispatchSourceTimer?
    private let cpu = CPUCollector()
    private let memory = MemoryCollector()
    private let storage = StorageCollector()
    private let network = NetworkCollector()
    private let processes = ProcessCollector()
    private var handler: (@Sendable (MonitorSnapshot) -> Void)?

    public init() {}

    public var isRunning: Bool { queue.sync { timer != nil } }

    /// Começa (ou muda o intervalo). Os deltas recomeçam do zero: a primeira leitura devolve "indisponível" nos débitos.
    public func start(interval: SamplingInterval, handler: @escaping @Sendable (MonitorSnapshot) -> Void) {
        queue.async { [self] in
            stopLocked()
            self.handler = handler
            cpu.reset(); network.reset(); processes.reset(); storage.reset()
            let t = DispatchSource.makeTimerSource(queue: queue)
            let period = DispatchTimeInterval.milliseconds(Int(interval.rawValue * 1000))
            t.schedule(deadline: .now(), repeating: period, leeway: .milliseconds(Int(interval.rawValue * 100)))
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
        }
    }

    public func stop() {
        queue.async { [self] in stopLocked() }
    }

    private func stopLocked() {
        timer?.cancel()
        timer = nil
        handler = nil
    }

    /// Uma amostra completa, na hora (também usada nos testes).
    public func sampleNow() -> MonitorSnapshot {
        queue.sync { makeSnapshot() }
    }

    private func tick() {
        guard let handler else { return }
        handler(makeSnapshot())
    }

    private func makeSnapshot() -> MonitorSnapshot {
        let now = MonotonicClock.now()
        return MonitorSnapshot(date: Date(), cpu: cpu.collect(now: now), memory: memory.collect(now: now),
                               storage: storage.collect(now: now), network: network.collect(now: now),
                               processes: processes.collect(now: now))
    }
}
