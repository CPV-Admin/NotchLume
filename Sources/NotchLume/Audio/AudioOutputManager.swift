import AudioToolbox
import CoreAudio
import Foundation

struct AudioOutputDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let name: String
    let uid: String
    let transport: UInt32

    var symbolName: String {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods pro") { return "airpodspro" }
        if lower.contains("airpods") { return "airpods" }
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn:
            return lower.contains("headphone") || lower.contains("auscultador") ? "headphones" : "laptopcomputer"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return "headphones"
        case kAudioDeviceTransportTypeAirPlay:
            return "airplayaudio"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            return "tv"
        case kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeThunderbolt:
            return "hifispeaker"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate:
            return "waveform"
        default:
            return "speaker.wave.2"
        }
    }
}

/// Lista as saídas de áudio (CoreAudio) e troca a saída por defeito.
@MainActor
final class AudioOutputManager: ObservableObject {
    @Published private(set) var devices: [AudioOutputDevice] = []
    @Published private(set) var defaultDeviceID: AudioDeviceID = 0
    @Published private(set) var volume: Float = 0
    @Published private(set) var canSetVolume = false
    @Published private(set) var isMuted = false
    /// A saída não tem volume próprio (ex.: dock USB): o volume é feito pela NotchLume, por software.
    @Published private(set) var isSoftwareVolume = false
    /// Ganho a aplicar por software (1 = intacto).
    var onSoftwareGain: ((Float) -> Void)?
    /// Volume/silêncio mudado fora da app (teclas, Centro de Controlo).
    var onVolumeChanged: ((Float, Bool) -> Void)?
    /// A saída por defeito passou a ser outra (ex.: ligaram-se os AirPods).
    var onDefaultOutputChanged: ((AudioOutputDevice) -> Void)?
    @Published private(set) var lastError: String?

    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var started = false
    private var volumeListenerDevice: AudioDeviceID = 0
    private var volumeListener: AudioObjectPropertyListenerBlock?
    private var muteListener: AudioObjectPropertyListenerBlock?
    private var lastOwnVolumeSet = Date.distantPast
    private var softVolumes: [String: Float] =
        (UserDefaults.standard.dictionary(forKey: "notchlume.softVolumes") as? [String: Double])?.mapValues { Float($0) } ?? [:]
    private var softMuted: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "notchlume.softMuted") ?? [])
    private var lastSoftGain: Float = -1

    private var softwareVolumeAvailable: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    /// Curva parecida com a do macOS: metade do slider ≈ −18 dB.
    static func softwareGain(volume: Float, muted: Bool) -> Float {
        muted ? 0 : max(0, min(1, volume * volume * volume))
    }

    private func publishSoftGain() {
        let g: Float = isSoftwareVolume ? Self.softwareGain(volume: volume, muted: isMuted && !hasHardwareMute(defaultDeviceID)) : 1
        guard g != lastSoftGain else { return }
        lastSoftGain = g
        onSoftwareGain?(g)
    }

    private func saveSoft() {
        UserDefaults.standard.set(softVolumes.mapValues { Double($0) }, forKey: "notchlume.softVolumes")
        UserDefaults.standard.set(Array(softMuted), forKey: "notchlume.softMuted")
    }

    private func hardwareMuted(_ id: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput,
                                              mElement: kAudioObjectPropertyElementMain)
        guard id != 0, AudioObjectHasProperty(id, &addr) else { return false }
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &muted)
        return muted != 0
    }

    private func setHardwareMute(_ id: AudioDeviceID, _ muted: Bool) {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput,
                                              mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = muted ? 1 : 0
        AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }

    private func hasHardwareMute(_ id: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput,
                                              mElement: kAudioObjectPropertyElementMain)
        guard id != 0, AudioObjectHasProperty(id, &addr) else { return false }
        var settable: DarwinBoolean = false
        AudioObjectIsPropertySettable(id, &addr, &settable)
        return settable.boolValue
    }

    var defaultDevice: AudioOutputDevice? { devices.first { $0.id == defaultDeviceID } }

    func start() {
        guard !started else { return }
        started = true
        reload()
        var devicesAddress = address(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(system, &devicesAddress, DispatchQueue.main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        var defaultAddress = address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(system, &defaultAddress, DispatchQueue.main) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let old = self.defaultDeviceID
                self.reload()
                if self.defaultDeviceID != old, let device = self.defaultDevice { self.onDefaultOutputChanged?(device) }
            }
        }
    }

    func reload() {
        devices = Self.outputDevices()
        defaultDeviceID = Self.currentDefaultOutput()
        observeVolume(of: defaultDeviceID)
        refreshVolume()
    }

    func select(_ device: AudioOutputDevice) {
        var id = device.id
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        let status = AudioObjectSetPropertyData(system, &addr, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &id)
        if status == noErr {
            lastError = nil
            defaultDeviceID = device.id
            observeVolume(of: device.id)
            refreshVolume()
        } else {
            lastError = "Não foi possível mudar para \(device.name) (erro \(status))."
        }
    }

    func setVolume(_ value: Float) {
        var v = max(0, min(1, value))
        if isSoftwareVolume, let uid = defaultDevice?.uid {
            volume = v
            if v >= 0.999 { softVolumes[uid] = nil } else { softVolumes[uid] = v }
            lastOwnVolumeSet = Date()
            if isMuted && v > 0 { setMuted(false) }
            saveSoft()
            publishSoftGain()
            return
        }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard defaultDeviceID != 0, AudioObjectHasProperty(defaultDeviceID, &addr) else { return }
        let status = AudioObjectSetPropertyData(defaultDeviceID, &addr, 0, nil, UInt32(MemoryLayout<Float>.size), &v)
        if status == noErr {
            volume = v
            lastOwnVolumeSet = Date()
            if isMuted && v > 0 { setMuted(false) }
        }
    }

    func setMuted(_ muted: Bool) {
        // Volume por software: o silêncio também é nosso. Mexer no silêncio da saída faz o macOS
        // mostrar o aviso dele; só o tiramos se tiver ficado ligado de antes.
        if isSoftwareVolume, let uid = defaultDevice?.uid {
            if !muted, hardwareMuted(defaultDeviceID) { setHardwareMute(defaultDeviceID, false) }
            isMuted = muted
            if muted { softMuted.insert(uid) } else { softMuted.remove(uid) }
            lastOwnVolumeSet = Date()
            saveSoft()
            publishSoftGain()
            return
        }
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput,
                                              mElement: kAudioObjectPropertyElementMain)
        guard defaultDeviceID != 0, AudioObjectHasProperty(defaultDeviceID, &addr) else { return }
        var value: UInt32 = muted ? 1 : 0
        if AudioObjectSetPropertyData(defaultDeviceID, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr {
            isMuted = muted
            lastOwnVolumeSet = Date()
            publishSoftGain()
        }
    }

    private func refreshVolume() {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var settable: DarwinBoolean = false
        if defaultDeviceID != 0, AudioObjectHasProperty(defaultDeviceID, &addr) {
            AudioObjectIsPropertySettable(defaultDeviceID, &addr, &settable)
        }
        if !settable.boolValue {
            // Sem volume próprio: a NotchLume faz o volume por software.
            guard defaultDeviceID != 0, softwareVolumeAvailable, let uid = defaultDevice?.uid else {
                canSetVolume = false
                isSoftwareVolume = false
                publishSoftGain()
                return
            }
            if !isSoftwareVolume { notchLog("volume: \(defaultDevice?.name ?? uid) sem volume próprio — volume por software") }
            isSoftwareVolume = true
            canSetVolume = true
            volume = softVolumes[uid] ?? 1
            isMuted = softMuted.contains(uid) || hardwareMuted(defaultDeviceID)
            publishSoftGain()
            return
        }
        isSoftwareVolume = false
        canSetVolume = true
        var v: Float = 0
        var size = UInt32(MemoryLayout<Float>.size)
        if AudioObjectGetPropertyData(defaultDeviceID, &addr, 0, nil, &size, &v) == noErr {
            volume = v
        }
        var muteAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput,
                                                  mElement: kAudioObjectPropertyElementMain)
        var muted: UInt32 = 0
        var muteSize = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectHasProperty(defaultDeviceID, &muteAddr),
           AudioObjectGetPropertyData(defaultDeviceID, &muteAddr, 0, nil, &muteSize, &muted) == noErr {
            isMuted = muted != 0
        } else {
            isMuted = false
        }
        publishSoftGain()
    }

    private func volumeDidChangeExternally() {
        let oldVolume = volume, oldMuted = isMuted
        refreshVolume()
        guard abs(oldVolume - volume) > 0.001 || oldMuted != isMuted else { return }
        if Date().timeIntervalSince(lastOwnVolumeSet) > 0.6 { onVolumeChanged?(volume, isMuted) }
    }

    private func observeVolume(of device: AudioDeviceID) {
        guard device != volumeListenerDevice else { return }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var muteAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput,
                                                  mElement: kAudioObjectPropertyElementMain)
        if let old = volumeListener, volumeListenerDevice != 0 {
            AudioObjectRemovePropertyListenerBlock(volumeListenerDevice, &addr, DispatchQueue.main, old)
        }
        if let old = muteListener, volumeListenerDevice != 0 {
            AudioObjectRemovePropertyListenerBlock(volumeListenerDevice, &muteAddr, DispatchQueue.main, old)
        }
        volumeListener = nil
        muteListener = nil
        volumeListenerDevice = device
        guard device != 0 else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.volumeDidChangeExternally() }
        }
        if AudioObjectHasProperty(device, &addr),
           AudioObjectAddPropertyListenerBlock(device, &addr, DispatchQueue.main, block) == noErr {
            volumeListener = block
        }
        if AudioObjectHasProperty(device, &muteAddr),
           AudioObjectAddPropertyListenerBlock(device, &muteAddr, DispatchQueue.main, block) == noErr {
            muteListener = block
        }
    }

    // MARK: CoreAudio

    private func address(_ selector: AudioObjectPropertySelector,
                         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func currentDefaultOutput() -> AudioDeviceID {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return id
    }

    private static func outputDevices() -> [AudioOutputDevice] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }

        return ids.compactMap { id -> AudioOutputDevice? in
            guard hasOutputStreams(id), !isHidden(id) else { return nil }
            let name = stringProperty(id, kAudioObjectPropertyName) ?? "Dispositivo \(id)"
            let uid = stringProperty(id, kAudioDevicePropertyDeviceUID) ?? "\(id)"
            return AudioOutputDevice(id: id, name: name, uid: uid, transport: uint32Property(id, kAudioDevicePropertyTransportType))
        }
        .sorted { lhs, rhs in
            if (lhs.transport == kAudioDeviceTransportTypeBuiltIn) != (rhs.transport == kAudioDeviceTransportTypeBuiltIn) {
                return lhs.transport == kAudioDeviceTransportTypeBuiltIn
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    private static func hasOutputStreams(_ id: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr && size > 0
    }

    private static func isHidden(_ id: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyIsHidden,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(id, &addr) else { return false }
        return uint32Property(id, kAudioDevicePropertyIsHidden) != 0
    }

    private static func uint32Property(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value)
        return value
    }

    private static func stringProperty(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}
