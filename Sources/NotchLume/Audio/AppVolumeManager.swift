import AppKit
import AudioToolbox
import CoreAudio

/// Volume por aplicação (macOS 14.2+).
///
/// Para uma app com volume ≠ 100 % (ou silenciada), cria-se um "tap" de áudio só dessa app que
/// silencia o som original e o volta a tocar na saída atual com o ganho escolhido.
/// A 100 % não há tap nenhum: o som da app fica intacto.
@MainActor
final class AppVolumeManager: ObservableObject {
    struct AudioApp: Identifiable, Equatable {
        let id: String            // bundle id (ou "pid:123")
        var name: String
        var icon: NSImage?
        var processObjects: [AudioObjectID]
        var isPlaying: Bool
        static func == (a: AudioApp, b: AudioApp) -> Bool {
            a.id == b.id && a.name == b.name && a.processObjects == b.processObjects && a.isPlaying == b.isPlaying
        }
    }

    @Published private(set) var apps: [AudioApp] = []
    @Published private(set) var volumes: [String: Float]
    @Published private(set) var muted: Set<String>
    @Published private(set) var failed: String?

    private var taps: [String: AppTap] = [:]
    /// Volume geral por software (saídas sem volume próprio, ex.: dock USB).
    private var masterTap: AppTap?
    private var masterGain: Float = 1
    private var timer: Timer?
    private var visible = false
    private var viewers = 0
    private var outputUID: String?
    private var lastSeen: [String: Date] = [:]
    /// Quem é cada objeto de processo (resolver isto é caro): nil = processo a ignorar.
    private struct Owner { let id: String; let name: String; let icon: NSImage? }
    private var owners: [AudioObjectID: Owner?] = [:]
    /// A lista de processos de som mudou desde a última vez (aviso do CoreAudio).
    private var processListDirty = true

    private let volumesKey = "notchlume.appVolumes"
    private let mutedKey = "notchlume.appMuted"

    init() {
        let d = UserDefaults.standard
        volumes = (d.dictionary(forKey: volumesKey) as? [String: Double])?.mapValues { Float($0) } ?? [:]
        muted = Set(d.stringArray(forKey: mutedKey) ?? [])
    }

    var isSupported: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    func start() {
        guard isSupported, timer == nil else { return }
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.processListDirty = true }
        }
        refresh()
        let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// O separador está à vista: atualiza mais vezes.
    func setVisible(_ v: Bool) {
        // Pode estar aberto em mais do que um notch: conta quantos.
        viewers = max(0, viewers + (v ? 1 : -1))
        visible = viewers > 0
        if v { refresh() }
    }

    private func tick() {
        // Só vale a pena olhar quando o separador está aberto ou há volumes ajustados.
        // Com o separador aberto: atualiza sempre (quem está a tocar muda).
        // Fechado: só quando aparecem/desaparecem processos de som e há volumes ajustados.
        if visible || (processListDirty && (!volumes.isEmpty || !muted.isEmpty)) { refresh() }
    }

    func outputChanged() {
        // A saída mudou (ex.: AirPods): refaz os taps para a nova saída.
        let old = taps
        taps.removeAll()
        old.values.forEach { $0.invalidate() }
        masterTap?.invalidate()
        masterTap = nil
        outputUID = nil
        refresh()
    }

    /// Ganho geral por software (1 = sem tap). Vem do AudioOutputManager.
    func setMasterGain(_ g: Float) {
        masterGain = max(0, min(1, g))
        AppTap.master = masterGain
        updateMasterTap()
    }

    private func updateMasterTap() {
        guard #available(macOS 14.2, *) else { return }
        guard masterGain < 0.995, let uid = currentOutputUID() else {
            if masterTap != nil { notchLog("volume geral por software: desligado (100%)") }
            masterTap?.invalidate()
            masterTap = nil
            return
        }
        // Exclui a própria NotchLume (senão apanhava o próprio som) e as apps com tap próprio.
        var excluded = Set(taps.values.flatMap(\.processObjects))
        if let own = Self.ownProcessObject() { excluded.insert(own) }
        let list = excluded.sorted()
        if let tap = masterTap, tap.outputUID == uid, tap.processObjects == list {
            tap.gain = masterGain
            return
        }
        masterTap?.invalidate()
        masterTap = AppTap(processObjects: list, outputUID: uid, gain: masterGain, global: true)
        if masterTap == nil {
            failed = "Não foi possível baixar o volume geral. Confirma a permissão de captura de som em Privacidade."
        } else {
            notchLog("volume geral por software: \(Int(masterGain * 100))% (exclui \(list.count) processos)")
            // A NotchLume pode só ganhar objeto de processo agora (ao tocar): volta a confirmar a exclusão.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.updateMasterTap() }
        }
    }

    @available(macOS 14.2, *)
    private static func ownProcessObject() -> AudioObjectID? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var pid = ProcessInfo.processInfo.processIdentifier
        var obj = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let err = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr,
                                             UInt32(MemoryLayout<pid_t>.size), &pid, &size, &obj)
        return err == noErr && obj != kAudioObjectUnknown ? obj : nil
    }

    // MARK: Volume

    func volume(for app: AudioApp) -> Float { volumes[app.id] ?? 1 }
    func isMuted(_ app: AudioApp) -> Bool { muted.contains(app.id) }

    func setVolume(_ v: Float, for app: AudioApp) {
        let value = min(1, max(0, v))
        if value >= 0.995 { volumes[app.id] = nil } else { volumes[app.id] = value }
        persist()
        apply(app)
        updateMasterTap()
    }

    func toggleMute(_ app: AudioApp) {
        if muted.contains(app.id) { muted.remove(app.id) } else { muted.insert(app.id) }
        persist()
        apply(app)
        updateMasterTap()
    }

    func reset(_ app: AudioApp) {
        volumes[app.id] = nil
        muted.remove(app.id)
        persist()
        apply(app)
        updateMasterTap()
    }

    private func persist() {
        let d = UserDefaults.standard
        d.set(volumes.mapValues { Double($0) }, forKey: volumesKey)
        d.set(Array(muted), forKey: mutedKey)
    }

    private func gain(for id: String) -> Float {
        muted.contains(id) ? 0 : (volumes[id] ?? 1)
    }

    private func apply(_ app: AudioApp) {
        let g = gain(for: app.id)
        if g >= 0.995 {
            if let tap = taps.removeValue(forKey: app.id) { tap.invalidate() }
            return
        }
        if let tap = taps[app.id], tap.processObjects == app.processObjects, tap.outputUID == currentOutputUID() {
            tap.gain = g
            return
        }
        taps.removeValue(forKey: app.id)?.invalidate()
        guard #available(macOS 14.2, *), let uid = currentOutputUID(), !app.processObjects.isEmpty else { return }
        if let tap = AppTap(processObjects: app.processObjects, outputUID: uid, gain: g) {
            taps[app.id] = tap
            failed = nil
            notchLog("volume por app: \(app.name) a \(Int(g * 100))%")
        } else {
            failed = "Não foi possível ajustar \(app.name). Confirma a permissão de captura de som em Privacidade."
        }
    }

    // MARK: Lista de apps

    func refresh() {
        guard #available(macOS 14.2, *) else { return }
        let uid = currentOutputUID()
        if uid != outputUID {
            if outputUID != nil {
                let old = taps
                taps.removeAll()
                old.values.forEach { $0.invalidate() }
                masterTap?.invalidate()
                masterTap = nil
            }
            outputUID = uid
        }

        processListDirty = false
        var groups: [String: AudioApp] = [:]
        let objects = Self.processObjects()
        let present = Set(objects)
        owners = owners.filter { present.contains($0.key) }
        for obj in objects {
            let resolved: Owner?
            if let cached = owners[obj] { resolved = cached } else { resolved = Self.resolveOwner(obj); owners[obj] = resolved }
            guard let owner = resolved else { continue }
            let playing = Self.isRunningOutput(obj)
            let id = owner.id
            var entry = groups[id] ?? AudioApp(id: id, name: owner.name, icon: owner.icon, processObjects: [], isPlaying: false)
            entry.processObjects.append(obj)
            entry.isPlaying = entry.isPlaying || playing
            groups[id] = entry
        }

        let now = Date()
        for (id, app) in groups where app.isPlaying { lastSeen[id] = now }
        // Mostra apps a tocar, as que tocaram há pouco (2 min) e as que têm volume ajustado.
        var list = groups.values.filter { app in
            app.isPlaying || now.timeIntervalSince(lastSeen[app.id] ?? .distantPast) < 120
                || volumes[app.id] != nil || muted.contains(app.id)
        }
        list.sort { ($0.isPlaying ? 0 : 1, $0.name.lowercased()) < ($1.isPlaying ? 0 : 1, $1.name.lowercased()) }
        for i in list.indices { list[i].processObjects.sort() }
        if list != apps { apps = list }

        // Aplica os volumes guardados às apps presentes; fecha taps de apps que desapareceram.
        for app in list { apply(app) }
        for id in taps.keys where !list.contains(where: { $0.id == id }) {
            taps.removeValue(forKey: id)?.invalidate()
        }
        updateMasterTap()
    }

    // MARK: CoreAudio

    /// A app dona de um objeto de processo (nil para a própria NotchLume e processos de sistema).
    private static func resolveOwner(_ obj: AudioObjectID) -> Owner? {
        guard #available(macOS 14.2, *) else { return nil }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        guard let pid = pid(of: obj), pid != ownPID else { return nil }
        let ownerPID = responsiblePID(pid)
        let running = NSRunningApplication(processIdentifier: ownerPID) ?? NSRunningApplication(processIdentifier: pid)
        guard let running, running.processIdentifier != ownPID else { return nil }
        // Ignora processos de sistema sem app visível (ex.: sons do sistema).
        guard running.activationPolicy != .prohibited || running.bundleURL?.pathExtension == "app" else { return nil }
        let id = running.bundleIdentifier ?? "pid:\(running.processIdentifier)"
        let name = running.localizedName ?? running.bundleURL?.deletingPathExtension().lastPathComponent ?? "App"
        return Owner(id: id, name: name, icon: running.icon)
    }

    private func currentOutputUID() -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var dev = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev) == noErr else { return nil }
        addr.mSelector = kAudioDevicePropertyDeviceUID
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &uid) == noErr, let uid else { return nil }
        return uid.takeRetainedValue() as String
    }

    @available(macOS 14.2, *)
    private static func processObjects() -> [AudioObjectID] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    @available(macOS 14.2, *)
    private static func pid(of obj: AudioObjectID) -> pid_t? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var pid: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        return AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &pid) == noErr ? pid : nil
    }

    @available(macOS 14.2, *)
    private static func isRunningOutput(_ obj: AudioObjectID) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningOutput,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var v: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &v) == noErr && v != 0
    }

    /// A app "responsável" por um processo auxiliar (ex.: o processo de som do WebKit → Safari).
    private static func responsiblePID(_ pid: pid_t) -> pid_t {
        typealias Fn = @convention(c) (pid_t) -> pid_t
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return pid }
        let r = unsafeBitCast(sym, to: Fn.self)(pid)
        return r > 0 ? r : pid
    }
}

/// Um tap de áudio de uma app: silencia o original e toca-o com outro volume.
final class AppTap: @unchecked Sendable {
    let processObjects: [AudioObjectID]
    let outputUID: String
    /// Ganho pedido (0…1); o IOProc aproxima-se dele suavemente para não dar estalidos.
    var gain: Float
    /// Volume geral por software, aplicado também aos taps por app (que não passam pelo tap geral).
    nonisolated(unsafe) static var master: Float = 1
    let isGlobal: Bool

    private var current: Float
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var tapChannels = 2
    private var tapInterleaved = true
    private let queue = DispatchQueue(label: "notchlume.apptap", qos: .userInteractive)

    @available(macOS 14.2, *)
    init?(processObjects: [AudioObjectID], outputUID: String, gain: Float, global: Bool = false) {
        self.processObjects = processObjects
        self.outputUID = outputUID
        self.gain = gain
        self.isGlobal = global
        self.current = global ? gain : gain * AppTap.master

        // global: todo o som menos os processos indicados; senão: só esses processos.
        let desc = global ? CATapDescription(stereoGlobalTapButExcludeProcesses: processObjects)
                          : CATapDescription(stereoMixdownOfProcesses: processObjects)
        desc.uuid = UUID()
        desc.muteBehavior = .mutedWhenTapped
        desc.isPrivate = true
        desc.name = "NotchLume volume por app"
        var tap = AudioObjectID(kAudioObjectUnknown)
        var err = AudioHardwareCreateProcessTap(desc, &tap)
        guard err == noErr else { notchLog("volume por app: tap falhou \(err)"); return nil }
        tapID = tap

        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        if AudioObjectGetPropertyData(tap, &addr, 0, nil, &size, &asbd) == noErr {
            tapChannels = max(1, Int(asbd.mChannelsPerFrame))
            tapInterleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        }

        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "NotchLume Volume",
            kAudioAggregateDeviceUIDKey: "app.notchlume.appvolume.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: desc.uuid.uuidString,
                                               kAudioSubTapDriftCompensationKey: true]],
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        err = AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &agg)
        guard err == noErr else { notchLog("volume por app: agregado falhou \(err)"); invalidate(); return nil }
        aggregateID = agg

        var proc: AudioDeviceIOProcID?
        err = AudioDeviceCreateIOProcIDWithBlock(&proc, agg, queue) { [weak self] _, input, _, output, _ in
            self?.render(input: input, output: output)
        }
        guard err == noErr, let proc else { notchLog("volume por app: ioproc falhou \(err)"); invalidate(); return nil }
        procID = proc
        err = AudioDeviceStart(agg, proc)
        guard err == noErr else { notchLog("volume por app: arranque falhou \(err)"); invalidate(); return nil }
    }

    func invalidate() {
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

    deinit { invalidate() }

    private func render(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>) {
        // Corre na thread de áudio: sem alocações, só ponteiros.
        let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outList = UnsafeMutableAudioBufferListPointer(output)
        // O som do tap vem nos últimos buffers de entrada (depois das entradas da própria saída, se as tiver).
        var left: UnsafeMutablePointer<Float>?
        var right: UnsafeMutablePointer<Float>?
        var stride = 1
        var tapFrames = 0
        let inCount = inList.count
        if tapInterleaved {
            guard inCount > 0, let d = inList[inCount - 1].mData else { silence(outList); return }
            stride = tapChannels
            left = d.assumingMemoryBound(to: Float.self)
            right = tapChannels > 1 ? left! + 1 : left
            tapFrames = Int(inList[inCount - 1].mDataByteSize) / (MemoryLayout<Float>.size * tapChannels)
        } else {
            let n = min(tapChannels, inCount)
            guard n > 0, let d0 = inList[inCount - n].mData else { silence(outList); return }
            left = d0.assumingMemoryBound(to: Float.self)
            right = n > 1 ? inList[inCount - n + 1].mData?.assumingMemoryBound(to: Float.self) ?? left : left
            tapFrames = Int(inList[inCount - n].mDataByteSize) / MemoryLayout<Float>.size
        }
        guard let l = left, let r = right, tapFrames > 0 else { silence(outList); return }

        let target = isGlobal ? gain : gain * AppTap.master
        let start = current
        for buffer in outList {
            guard let d = buffer.mData else { continue }
            let out = d.assumingMemoryBound(to: Float.self)
            let ch = max(1, Int(buffer.mNumberChannels))
            let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * ch)
            let n = min(frames, tapFrames)
            let step = (target - start) / Float(max(1, frames))
            var g = start
            for f in 0..<frames {
                let base = f * ch
                if f < n {
                    let ls = l[f * stride], rs = r[f * stride]
                    out[base] = ls * g
                    if ch > 1 {
                        out[base + 1] = rs * g
                        if ch > 2 { for c in 2..<ch { out[base + c] = (c % 2 == 0 ? ls : rs) * g } }
                    }
                } else {
                    for c in 0..<ch { out[base + c] = 0 }
                }
                g += step
            }
        }
        current = target
    }

    private func silence(_ outList: UnsafeMutableAudioBufferListPointer) {
        for buffer in outList { if let d = buffer.mData { memset(d, 0, Int(buffer.mDataByteSize)) } }
    }
}
