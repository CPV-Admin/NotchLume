import Darwin
import Foundation
import XCTest
@testable import NotchLumeMonitor

final class RingBufferTests: XCTestCase {
    func testKeepsOnlyLastCapacityElementsInOrder() {
        var ring = RingBuffer<Int>(capacity: 4)
        XCTAssertEqual(ring.elements, [])
        XCTAssertNil(ring.last)
        for i in 1...3 { ring.append(i) }
        XCTAssertEqual(ring.elements, [1, 2, 3])
        for i in 4...10 { ring.append(i) }
        XCTAssertEqual(ring.elements, [7, 8, 9, 10])
        XCTAssertEqual(ring.count, 4)
        XCTAssertEqual(ring.last, 10)
    }

    func testRemoveAllResets() {
        var ring = RingBuffer<Int>(capacity: 3)
        (1...5).forEach { ring.append($0) }
        ring.removeAll()
        XCTAssertEqual(ring.count, 0)
        XCTAssertEqual(ring.elements, [])
        ring.append(9)
        XCTAssertEqual(ring.elements, [9])
    }

    func testMemoryStaysFixedAt120() {
        var ring = RingBuffer<Double>(capacity: 120)
        for i in 0..<100_000 { ring.append(Double(i)) }
        XCTAssertEqual(ring.count, 120)
        XCTAssertEqual(ring.elements.first, 99_880)
    }
}

final class CPUCollectorTests: XCTestCase {
    func testUsageFromSyntheticTicks() {
        // 2 núcleos × (user, system, idle, nice). Núcleo 0: 50 ocupado / 50 idle; núcleo 1: tudo idle.
        let prev: [UInt32] = [0, 0, 0, 0, 0, 0, 0, 0]
        let cur: [UInt32] = [30, 20, 50, 0, 0, 0, 100, 0]
        let u = CPUCollector.usage(previous: prev, current: cur)
        XCTAssertEqual(u?.perCore, [0.5, 0.0])
        XCTAssertEqual(u?.total ?? -1, 50.0 / 200.0, accuracy: 1e-9)
    }

    func testCounterWraparoundIsHandled() {
        let prev: [UInt32] = [UInt32.max - 9, 0, UInt32.max - 9, 0]
        let cur: [UInt32] = [10, 0, 10, 0]        // +20 user, +20 idle, com volta de 32 bits
        let u = CPUCollector.usage(previous: prev, current: cur)
        XCTAssertEqual(u?.total ?? -1, 0.5, accuracy: 1e-9)
    }

    func testNoDeltaMeansUnavailable() {
        XCTAssertNil(CPUCollector.usage(previous: [], current: [1, 2, 3, 4]))
        XCTAssertNil(CPUCollector.usage(previous: [1, 2, 3, 4], current: [1, 2, 3, 4]))   // nada mudou: sem base
    }

    func testRealReadingIsPlausible() {
        let c = CPUCollector()
        let first = c.collect(now: MonotonicClock.now())
        XCTAssertNil(first.total, "a 1.ª leitura não pode inventar um valor")
        XCTAssertEqual(first.logicalCores, ProcessInfo.processInfo.processorCount)
        Thread.sleep(forTimeInterval: 0.5)
        let second = c.collect(now: MonotonicClock.now())
        let total = try! XCTUnwrap(second.total)
        XCTAssertTrue((0...1).contains(total))
        XCTAssertEqual(second.perCore?.count, first.logicalCores)
        XCTAssertTrue(second.perCore!.allSatisfy { (0...1).contains($0) })
        if !second.levels.isEmpty { XCTAssertEqual(second.levels.reduce(0, +), first.logicalCores) }
    }
}

final class MemoryCollectorTests: XCTestCase {
    func testMemoryIsCoherentWithHwMemsize() {
        var memsize: UInt64 = 0
        var len = MemoryLayout<UInt64>.size
        XCTAssertEqual(sysctlbyname("hw.memsize", &memsize, &len, nil, 0), 0)
        let r = MemoryCollector().collect(now: MonotonicClock.now())
        XCTAssertEqual(r.total, memsize)
        XCTAssertGreaterThan(r.used, 0)
        XCTAssertLessThanOrEqual(r.used, r.total)
        XCTAssertEqual(r.used, r.app + r.wired + r.compressed)
        // As partes não podem somar muito mais do que a RAM física.
        XCTAssertLessThanOrEqual(r.wired + r.active + r.inactive + r.free + r.compressed, r.total + r.total / 20)
        XCTAssertTrue((0...1).contains(r.usedFraction))
    }

    func testSwapMatchesSysctl() throws {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { throw XCTSkip("vm.swapusage indisponível") }
        let swap = try XCTUnwrap(MemoryCollector().collect(now: 0).swap)
        XCTAssertEqual(swap.total, usage.xsu_total)
        XCTAssertLessThanOrEqual(swap.used, swap.total)
    }

    func testAppPagesNeverUnderflow() {
        XCTAssertEqual(MemoryCollector.appPages(internalPages: 10, purgeable: 25), 0)
        XCTAssertEqual(MemoryCollector.appPages(internalPages: 30, purgeable: 25), 5)
    }
}

final class StorageCollectorTests: XCTestCase {
    func testBootVolumeIsListedWithSaneNumbers() throws {
        let boot = try XCTUnwrap(StorageCollector.volumes().first(where: { $0.isBoot }))
        XCTAssertGreaterThan(boot.total, 0)
        XCTAssertLessThanOrEqual(boot.available, boot.total)
        XCTAssertTrue((0...1).contains(boot.fraction))
    }
}

final class NetworkCollectorTests: XCTestCase {
    func testRateFromSyntheticCounters() {
        let prev = ["en0": InterfaceCounters(rx: 1_000, tx: 500)]
        let cur = ["en0": InterfaceCounters(rx: 3_000, tx: 1_500)]
        let r = NetworkCollector.rates(previous: prev, current: cur, seconds: 2)
        XCTAssertEqual(r, [InterfaceRate(name: "en0", rxBytesPerSecond: 1_000, txBytesPerSecond: 500)])
    }

    func testThirtyTwoBitWrapIsNotASpike() {
        // Contador a 100 B do fim, depois 400 B → +500 B de verdade.
        XCTAssertEqual(NetworkCollector.delta(previous: UInt32.max - 99, current: 400, seconds: 1), 500)
    }

    func testCounterResetInvalidatesTheSample() {
        // Estava a ~1 GB e passa a 10 B: como volta de 32 bits seriam ~3,3 GB num segundo (26 Gbit/s): é reinício, não tráfego.
        XCTAssertNil(NetworkCollector.delta(previous: 1_000_000_000, current: 10, seconds: 1))
        // Já com o mesmo salto num intervalo longo é plausível como volta do contador.
        XCTAssertEqual(NetworkCollector.delta(previous: 4_000_000_000, current: 10, seconds: 5), 294_967_306)
        XCTAssertNil(NetworkCollector.delta(previous: 100, current: 200, seconds: 0))
    }

    func testNewInterfaceHasNoRateYet() {
        let r = NetworkCollector.rates(previous: [:], current: ["en5": InterfaceCounters(rx: 10, tx: 10)], seconds: 1)
        XCTAssertTrue(r.isEmpty)
    }

    func testOnlyPhysicalUpInterfacesAreCounted() {
        let up = UInt32(IFF_UP)
        XCTAssertTrue(NetworkCollector.isCounted(name: "en0", flags: up))
        XCTAssertFalse(NetworkCollector.isCounted(name: "en0", flags: 0))
        for n in ["lo0", "utun3", "bridge0", "awdl0", "llw0", "gif0", "ap1"] {
            XCTAssertFalse(NetworkCollector.isCounted(name: n, flags: up), n)
        }
    }

    func testFirstRealReadingHasNoRate() {
        let c = NetworkCollector()
        let first = c.collect(now: MonotonicClock.now())
        XCTAssertNil(first.receiveBytesPerSecond)
        XCTAssertNil(first.sendBytesPerSecond)
        Thread.sleep(forTimeInterval: 0.3)
        let second = c.collect(now: MonotonicClock.now())
        if let rx = second.receiveBytesPerSecond { XCTAssertGreaterThanOrEqual(rx, 0) }
    }
}

final class ProcessCollectorTests: XCTestCase {
    func testCurrentProcessAppearsWithMemoryAndThreads() throws {
        let c = ProcessCollector()
        let reading = c.collect(now: MonotonicClock.now())
        let me = try XCTUnwrap(reading.entries.first(where: { $0.pid == getpid() }))
        XCTAssertFalse(me.name.isEmpty)
        XCTAssertEqual(me.user, NSUserName())
        XCTAssertGreaterThan(me.memoryBytes ?? 0, 1_000_000)
        XCTAssertGreaterThanOrEqual(me.threads ?? 0, 1)
        XCTAssertNil(me.cpuPercent, "a 1.ª leitura não tem delta")
        XCTAssertGreaterThan(reading.entries.count, 20)
    }

    func testUnreadableProcessesGiveNilNotZero() throws {
        let reading = ProcessCollector().collect(now: MonotonicClock.now())
        // launchd (pid 1) é do root: normalmente sem permissão para memória/CPU, mas nome e utilizador existem.
        let launchd = try XCTUnwrap(reading.entries.first(where: { $0.pid == 1 }))
        XCTAssertFalse(launchd.name.isEmpty)
        if getuid() != 0 {
            XCTAssertNil(launchd.memoryBytes)
            XCTAssertNil(launchd.threads)
        }
    }

    func testCPUPercentMath() {
        XCTAssertEqual(ProcessCollector.cpuPercent(previousNs: 0, currentNs: 500_000_000, wallNs: 1_000_000_000), 50)
        XCTAssertEqual(ProcessCollector.cpuPercent(previousNs: 0, currentNs: 2_000_000_000, wallNs: 1_000_000_000), 200)
        XCTAssertNil(ProcessCollector.cpuPercent(previousNs: 5, currentNs: 1, wallNs: 10))
        XCTAssertNil(ProcessCollector.cpuPercent(previousNs: 0, currentNs: 1, wallNs: 0))
    }

    /// Prova de fim a fim da conversão de unidades mach: uma thread em ciclo durante ~1 s tem de dar ~100 %.
    /// Um erro de timebase em Apple Silicon daria ~2 % ou ~4000 %.
    func testSpinningThreadReadsAboutOneHundredPercent() throws {
        let c = ProcessCollector()
        _ = c.collect(now: MonotonicClock.now())
        let deadline = Date().addingTimeInterval(1.2)
        let spinner = Thread { while Date() < deadline { _ = sin(Double.random(in: 0...1)) } }
        spinner.start()
        while !spinner.isFinished && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        let reading = c.collect(now: MonotonicClock.now())
        let me = try XCTUnwrap(reading.entries.first(where: { $0.pid == getpid() }))
        let cpu = try XCTUnwrap(me.cpuPercent)
        XCTAssertGreaterThan(cpu, 80, "CPU% do processo de testes: \(cpu)")
        XCTAssertLessThan(cpu, 170, "CPU% do processo de testes: \(cpu)")
    }
}

final class SamplerTests: XCTestCase {
    func testSnapshotCombinesAllCollectors() {
        let s = MonitorSampler().sampleNow()
        XCTAssertGreaterThan(s.memory.total, 0)
        XCTAssertFalse(s.storage.volumes.isEmpty)
        XCTAssertFalse(s.processes.entries.isEmpty)
        XCTAssertNil(s.cpu.total)
    }

    func testStartedSamplerDeliversAndStopStopsTheTimer() {
        let sampler = MonitorSampler()
        let delivered = expectation(description: "dois snapshots")
        delivered.expectedFulfillmentCount = 2
        sampler.start(interval: .oneSecond) { _ in delivered.fulfill() }
        wait(for: [delivered], timeout: 5)
        XCTAssertTrue(sampler.isRunning)
        sampler.stop()
        XCTAssertFalse(sampler.isRunning, "parado, o timer não pode ficar a correr")
        let extra = expectation(description: "nenhum snapshot depois de parar")
        extra.isInverted = true
        sampler.start(interval: .fiveSeconds) { _ in }   // reiniciar com outro intervalo não pode duplicar o timer
        sampler.stop()
        wait(for: [extra], timeout: 1.5)
        XCTAssertFalse(sampler.isRunning)
    }
}
