import Accelerate
import AudioToolbox
import CoreAudio
import Foundation

/// Ouve o som do sistema (captura de áudio do macOS 14.2+, só leitura, não altera nada)
/// e calcula a energia em 5 bandas de frequência para as barras do visualizador.
/// Nada é gravado nem sai do Mac. Enquanto está ativo, o macOS mostra o ponto roxo de captura.
final class AudioSpectrum: @unchecked Sendable {
    static let shared = AudioSpectrum()
    static let bandCount = 5

    private let lock = NSLock()
    private var listeners: [UUID: ([Float]) -> Void] = [:]
    private(set) var isRunning = false

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "notchlume.spectrum", qos: .userInteractive)

    private let fftSize = 1024
    private var ring = [Float](repeating: 0, count: 1024)
    private var ringFill = 0
    private var sampleRate: Double = 48000
    private var channels = 2
    private var interleaved = true
    private var dft: vDSP.DiscreteFourierTransform<Float>?
    private var window = [Float]()
    private var smoothed = [Float](repeating: 0, count: AudioSpectrum.bandCount)
    private var peak: Float = 1e-4
    private var lastEmit = Date.distantPast

    // MARK: Ouvintes

    func addListener(_ fn: @escaping ([Float]) -> Void) -> UUID {
        let id = UUID()
        lock.withLock { listeners[id] = fn }
        return id
    }

    func removeListener(_ id: UUID) {
        lock.withLock { listeners[id] = nil }
    }

    // MARK: Ligar / desligar

    @discardableResult
    func start() -> Bool {
        guard !isRunning else { return true }
        guard #available(macOS 14.2, *) else { return false }
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        desc.uuid = UUID()
        desc.muteBehavior = .unmuted
        desc.isPrivate = true
        desc.name = "NotchLume visualizador"
        var tap = AudioObjectID(kAudioObjectUnknown)
        var err = AudioHardwareCreateProcessTap(desc, &tap)
        guard err == noErr else { notchLog("visualizador: tap falhou \(err)"); return false }
        tapID = tap

        // Formato do tap
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        if AudioObjectGetPropertyData(tap, &addr, 0, nil, &size, &asbd) == noErr {
            sampleRate = asbd.mSampleRate > 0 ? asbd.mSampleRate : 48000
            channels = max(1, Int(asbd.mChannelsPerFrame))
            interleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        }

        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "NotchLume Visualizador",
            kAudioAggregateDeviceUIDKey: "app.notchlume.tap.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: desc.uuid.uuidString,
                                               kAudioSubTapDriftCompensationKey: true]],
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        err = AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &agg)
        guard err == noErr else { notchLog("visualizador: agregado falhou \(err)"); cleanup(); return false }
        aggregateID = agg

        dft = try? vDSP.DiscreteFourierTransform(previous: nil, count: fftSize, direction: .forward,
                                                 transformType: .complexComplex, ofType: Float.self)
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: fftSize, isHalfWindow: false)

        var proc: AudioDeviceIOProcID?
        err = AudioDeviceCreateIOProcIDWithBlock(&proc, agg, queue) { [weak self] _, input, _, _, _ in
            self?.consume(input)
        }
        guard err == noErr, let proc else { notchLog("visualizador: ioproc falhou \(err)"); cleanup(); return false }
        procID = proc
        err = AudioDeviceStart(agg, proc)
        guard err == noErr else { notchLog("visualizador: arranque falhou \(err)"); cleanup(); return false }
        isRunning = true
        notchLog("visualizador: a ouvir o som do sistema (\(Int(sampleRate)) Hz, \(channels) canais)")
        return true
    }

    func stop() {
        guard isRunning else { return }
        cleanup()
        isRunning = false
        smoothed = [Float](repeating: 0, count: Self.bandCount)
        notchLog("visualizador: parado")
    }

    private func cleanup() {
        if let procID, aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        if #available(macOS 14.2, *), tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    // MARK: Processamento (na fila de áudio)

    private func consume(_ input: UnsafePointer<AudioBufferList>) {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = list.first, let data = first.mData else { return }
        let frames: Int
        if interleaved {
            frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * channels)
            let ptr = data.assumingMemoryBound(to: Float.self)
            for f in 0..<frames {
                var s: Float = 0
                for c in 0..<channels { s += ptr[f * channels + c] }
                push(s / Float(channels))
            }
        } else {
            frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            let bufs = list.compactMap { $0.mData?.assumingMemoryBound(to: Float.self) }
            for f in 0..<frames {
                var s: Float = 0
                for b in bufs { s += b[f] }
                push(s / Float(max(1, bufs.count)))
            }
        }
    }

    private func push(_ sample: Float) {
        ring[ringFill] = sample
        ringFill += 1
        if ringFill == fftSize {
            ringFill = 0
            analyse()
        }
    }

    private func analyse() {
        guard let dft else { return }
        let now = Date()
        guard now.timeIntervalSince(lastEmit) > 1.0 / 40 else { return }
        lastEmit = now

        let windowed = vDSP.multiply(ring, window)
        let imagIn = [Float](repeating: 0, count: fftSize)
        var re = [Float](repeating: 0, count: fftSize)
        var im = [Float](repeating: 0, count: fftSize)
        dft.transform(inputReal: windowed, inputImaginary: imagIn, outputReal: &re, outputImaginary: &im)

        // Bandas (Hz): graves, graves-médios, médios, médios-agudos, agudos
        let edges: [Double] = [40, 140, 400, 1200, 3500, 10000]
        let binHz = sampleRate / Double(fftSize)
        var bands = [Float](repeating: 0, count: Self.bandCount)
        for b in 0..<Self.bandCount {
            let lo = max(1, Int(edges[b] / binHz)), hi = min(fftSize / 2 - 1, max(lo + 1, Int(edges[b + 1] / binHz)))
            var sum: Float = 0
            for k in lo..<hi { sum += (re[k] * re[k] + im[k] * im[k]).squareRoot() }
            bands[b] = sum / Float(hi - lo)
        }

        // Normaliza por um pico que se adapta ao volume (sobe depressa, desce devagar).
        let maxBand = bands.max() ?? 0
        peak = max(peak * 0.995, maxBand, 1e-4)
        let silent = maxBand < 1e-3
        for b in 0..<Self.bandCount {
            var v = silent ? 0 : bands[b] / peak
            v = powf(min(1, v), 0.6)
            // ataque rápido, queda suave
            smoothed[b] = v > smoothed[b] ? smoothed[b] * 0.3 + v * 0.7 : smoothed[b] * 0.8 + v * 0.2
        }
        let out = smoothed
        let fns = lock.withLock { Array(listeners.values) }
        DispatchQueue.main.async { for fn in fns { fn(out) } }
    }
}
