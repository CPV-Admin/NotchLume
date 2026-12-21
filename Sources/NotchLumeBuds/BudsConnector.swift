import Foundation
import IOBluetooth

public enum BudsConnectState: Equatable, Sendable {
    case idle
    case working(String)
    case connected
    case failed(String)
}

/// Emparelha (se preciso) e liga uns fones por Bluetooth clássico, com o endereço que vem no anúncio BLE.
/// Testado com os CMF Buds Pro 2 (protótipo BudsPop). Só na thread principal.
public final class BudsConnector: NSObject {
    public var onState: ((BudsConnectState) -> Void)?
    private var pairing: IOBluetoothDevicePair?
    private var device: IOBluetoothDevice?

    public override init() { super.init() }

    public static func device(_ address: String) -> IOBluetoothDevice? { IOBluetoothDevice(addressString: address) }
    public static func isPaired(_ address: String) -> Bool { device(address)?.isPaired() ?? false }
    public static func isConnected(_ address: String) -> Bool { device(address)?.isConnected() ?? false }

    public func connect(address: String) {
        guard let dev = Self.device(address) else { onState?(.failed("Endereço inválido")); return }
        device = dev
        if dev.isConnected() { onState?(.connected); return }
        if dev.isPaired() {
            openConnection(dev)
            return
        }
        onState?(.working("A emparelhar…"))
        let pair = IOBluetoothDevicePair(device: dev)
        pair?.delegate = self
        pairing = pair
        if (pair?.start() ?? kIOReturnError) != kIOReturnSuccess {
            pairing = nil
            onState?(.failed("Põe os fones em modo de emparelhamento"))
        }
    }

    private func openConnection(_ dev: IOBluetoothDevice) {
        onState?(.working("A ligar…"))
        let r = dev.openConnection(self)
        if r != kIOReturnSuccess { onState?(.failed("Falhou a ligação (\(r))")) }
    }

    @objc public func connectionComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        onState?(status == kIOReturnSuccess ? .connected : .failed("Falhou a ligação (\(status))"))
    }
}

extension BudsConnector: IOBluetoothDevicePairDelegate {
    public func devicePairingUserConfirmationRequest(_ sender: Any!, numericValue: BluetoothNumericValue) {
        (sender as? IOBluetoothDevicePair)?.replyUserConfirmation(true)
    }

    public func devicePairingPINCodeRequest(_ sender: Any!) {
        var pin = BluetoothPINCode()
        withUnsafeMutableBytes(of: &pin.data) { buf in
            for (i, c) in "0000".utf8.enumerated() { buf[i] = c }
        }
        (sender as? IOBluetoothDevicePair)?.replyPINCode(4, pinCode: &pin)
    }

    public func devicePairingFinished(_ sender: Any!, error: IOReturn) {
        pairing = nil
        guard error == kIOReturnSuccess, let device else {
            onState?(.failed("O emparelhamento falhou (\(error))"))
            return
        }
        openConnection(device)
    }
}
