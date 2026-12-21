import Foundation
import IOBluetooth

/// Fones de áudio (classe principal 0x04) ligados ao Mac.
public struct ConnectedBuds: Equatable, Sendable {
    public var address: String
    public var name: String
    public var kind: BudsKind
    public var battery: BatteryInfo?
}

/// Reserva para fones que não anunciam por BLE: avisa quando ligam/desligam e lê a bateria
/// que o macOS conhece (propriedades privadas do IOBluetoothDevice). Só na thread principal.
public final class ConnectedAudioWatcher: NSObject {
    public var onConnect: ((ConnectedBuds, IOBluetoothDevice) -> Void)?
    public var onDisconnect: ((String) -> Void)?
    private var connectNote: IOBluetoothUserNotification?
    private var disconnectNotes: [String: IOBluetoothUserNotification] = [:]

    public override init() { super.init() }

    public func start() {
        connectNote = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(connected(_:device:)))
        // IOBluetooth também avisa dos que já estavam ligados quando se regista; por via das dúvidas, vê-os agora.
        for dev in IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? [] where dev.isConnected() {
            handle(dev)
        }
    }

    public func stop() {
        connectNote?.unregister()
        connectNote = nil
        disconnectNotes.values.forEach { $0.unregister() }
        disconnectNotes.removeAll()
    }

    /// Classe áudio (0x04); se o macOS não souber a classe (acontece com os CMF), conta quem tiver
    /// A2DP (0x110B) ou mãos-livres (0x111E), ou um nome de fones.
    public static func isAudio(_ dev: IOBluetoothDevice) -> Bool {
        if dev.deviceClassMajor == 0x04 { return true }
        if dev.deviceClassMajor != 0 && dev.deviceClassMajor != 0x1F { return false }
        for uuid16 in [0x110B, 0x111E, 0x1108] as [UInt16] {
            if let uuid = IOBluetoothSDPUUID(uuid16: BluetoothSDPUUID16(uuid16)), dev.getServiceRecord(for: uuid) != nil {
                return true
            }
        }
        return BudsScanner.looksLikeAudio(dev.name)
    }

    @objc private func connected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        handle(device)
    }

    private func handle(_ dev: IOBluetoothDevice) {
        guard Self.isAudio(dev), let raw = dev.addressString else { return }
        let address = ClassicAddress.normalize(raw)
        if disconnectNotes[address] == nil {
            disconnectNotes[address] = dev.register(forDisconnectNotification: self,
                                                    selector: #selector(disconnected(_:device:)))
        }
        onConnect?(Self.snapshot(dev, address: address), dev)
    }

    @objc private func disconnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        let address = ClassicAddress.normalize(device.addressString ?? "")
        disconnectNotes.removeValue(forKey: address)?.unregister()
        onDisconnect?(address)
    }

    public static func snapshot(_ dev: IOBluetoothDevice, address: String) -> ConnectedBuds {
        let name = dev.name ?? "Fones Bluetooth"
        let kind: BudsKind = dev.deviceClassMinor == 0x06 ? .headphones : .guess(name: name)
        return ConnectedBuds(address: address, name: name, kind: kind, battery: battery(of: dev))
    }

    /// Bateria que o macOS sabe (KVC privado, verificado com responds(to:)).
    public static func battery(of dev: IOBluetoothDevice) -> BatteryInfo? {
        func read(_ key: String) -> BatteryLevel? {
            guard dev.responds(to: NSSelectorFromString(key)),
                  let n = dev.value(forKey: key) as? NSNumber, (1...100).contains(n.intValue) else { return nil }
            return BatteryLevel(percent: n.intValue, charging: false)
        }
        let info = BatteryInfo(left: read("batteryPercentLeft"), right: read("batteryPercentRight"),
                               caseLevel: read("batteryPercentCase"),
                               single: read("batteryPercentSingle") ?? read("batteryPercentCombined"))
        return info.isEmpty ? nil : info
    }
}
