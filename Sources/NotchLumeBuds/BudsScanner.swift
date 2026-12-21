import CoreBluetooth
import Foundation

/// Uns fones vistos num anúncio BLE (sem ligação).
public struct BudsSighting: Equatable, Sendable {
    public var key: String
    public var name: String?
    public var modelID: String?
    public var battery: BatteryInfo?
    public var rssi: Int
    public var address: String?
    public var pairingMode: Bool
}

/// Ouve anúncios Bluetooth LE numa fila própria e só passa à app os que interessam
/// (Fast Pair 0xFE2C, Swift Pair 0x0006, Nothing 0x0CCB, ou nome de fones). O resto é descartado logo.
public final class BudsScanner: NSObject, CBCentralManagerDelegate {
    /// Chamado na thread principal.
    public var onSighting: ((BudsSighting) -> Void)?
    public var onState: ((String) -> Void)?
    public var onLog: ((String) -> Void)?
    /// Diz se um endereço já está emparelhado (IOBluetooth); chamado na fila do scanner.
    public var isPaired: (String) -> Bool = { _ in false }

    private let queue = DispatchQueue(label: "notchlume.buds.scan", qos: .utility)
    private var central: CBCentralManager?
    private var wantScan = false
    /// Só na fila do scanner.
    private var lastLogged: [String: String] = [:]
    private var addressNames: [String: String] = [:]

    public override init() { super.init() }

    public func start() {
        queue.async {
            self.wantScan = true
            if let central = self.central {
                if central.state == .poweredOn { self.beginScan(central) }
            } else {
                self.central = CBCentralManager(delegate: self, queue: self.queue)
            }
        }
    }

    public func stop() {
        queue.async {
            self.wantScan = false
            self.central?.stopScan()
        }
    }

    private func beginScan(_ central: CBCentralManager) {
        guard wantScan, !central.isScanning else { return }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let text: String
        switch central.state {
        case .poweredOn:
            beginScan(central)
            text = "a procurar fones"
        case .unauthorized: text = "sem autorização de Bluetooth"
        case .poweredOff: text = "Bluetooth desligado"
        default: text = "Bluetooth indisponível"
        }
        DispatchQueue.main.async { self.onState?(text) }
    }

    public func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                               advertisementData ad: [String: Any], rssi RSSI: NSNumber) {
        let rssi = RSSI.intValue
        guard rssi != 127 else { return }
        let serviceData = ad[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] ?? [:]
        let fpData = serviceData[CBUUID(string: FastPairParser.serviceUUID)]
        let mfr = (ad[CBAdvertisementDataManufacturerDataKey] as? Data).map { [UInt8]($0) } ?? []
        var name = ad[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        // O Fast Pair às vezes anuncia um número sem significado ("23272").
        if let n = name, n.isEmpty || n.allSatisfy(\.isNumber) { name = nil }

        let company: UInt16? = mfr.count >= 2 ? UInt16(mfr[0]) | UInt16(mfr[1]) << 8 : nil
        let vendorHit = company == 0x0006 || company == 0x0CCB || mfr.count == 6
        guard fpData != nil || vendorHit || Self.looksLikeAudio(name) else { return }

        let address = ClassicAddress.address(from: mfr, isPaired: isPaired)
        if let address {
            if let name { addressNames[address] = name } else { name = addressNames[address] }
        }
        var modelID: String?
        var battery: BatteryInfo?
        var pairing = false
        switch fpData.flatMap(FastPairParser.parse) {
        case .discoverable(let id)?: modelID = id; pairing = true
        case .notDiscoverable(_, let b, _)?: battery = b
        case nil: break
        }
        // Sem endereço, sem nome e sem modelo não há como dar uma chave estável: ignora.
        guard let key = address ?? modelID.map({ "fp:" + $0 }) ?? name else { return }
        if fpData == nil && address == nil && !Self.looksLikeAudio(name) { return }

        if onLog != nil {
            var parts: [String] = []
            if let fpData { parts.append("FE2C=[\(fpData.hexBytes)]") }
            if !mfr.isEmpty { parts.append("mfr=[\(Data(mfr.prefix(16)).hexBytes)]") }
            let body = "name=\(name ?? "-") " + parts.joined(separator: " ")
            if lastLogged[key] != body {
                lastLogged[key] = body
                let line = "anúncio \(key) rssi=\(rssi) \(body)"
                DispatchQueue.main.async { self.onLog?(line) }
            }
        }
        let sighting = BudsSighting(key: key, name: name, modelID: modelID, battery: battery,
                                    rssi: rssi, address: address, pairingMode: pairing)
        DispatchQueue.main.async { self.onSighting?(sighting) }
    }

    public static func looksLikeAudio(_ name: String?) -> Bool {
        guard let n = name?.lowercased() else { return false }
        return ["buds", "jbl", "cmf", "nothing", "ear (", "pods", "headphone", "headset", "tune", "wh-", "wf-",
                "galaxy b", "soundcore", "beats", "sony", "bose", "sennheiser"].contains(where: n.contains)
    }
}
