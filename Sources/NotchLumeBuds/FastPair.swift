import Foundation

/// O que um anúncio Google Fast Pair (dados de serviço 0xFE2C) diz.
public enum FastPairAdvert: Equatable, Sendable {
    /// Em modo de emparelhamento: anuncia o model ID de 24 bits.
    case discoverable(modelID: String)
    /// Já emparelhado com alguma conta. Pode trazer bateria.
    case notDiscoverable(showUI: Bool, battery: BatteryInfo?, batteryShowUI: Bool)
}

public enum FastPairParser {
    public static let serviceUUID = "FE2C"

    /// 3 bytes = model ID (modo de emparelhamento).
    /// Mais: [flags] e campos com um byte de cabeçalho (4 bits altos = comprimento, 4 baixos = tipo):
    ///   0 filtro de account key (mostrar UI) · 2 filtro (esconder UI) · 1 salt
    ///   3 bateria (mostrar UI) · 4 bateria (esconder UI)
    /// Cada byte de bateria: bit 7 = a carregar, bits 0-6 = nível (0x7F = desconhecido); esq., dir., caixa.
    public static func parse(_ data: Data) -> FastPairAdvert? {
        parse([UInt8](data))
    }

    public static func parse(_ bytes: [UInt8]) -> FastPairAdvert? {
        if bytes.count == 3 {
            return .discoverable(modelID: bytes.map { String(format: "%02X", $0) }.joined())
        }
        guard !bytes.isEmpty else { return nil }
        var showUI = false
        var battery: BatteryInfo?
        var batteryShowUI = false
        var i = 1
        while i < bytes.count {
            let header = bytes[i]
            let length = Int(header >> 4)
            let type = header & 0x0F
            let start = i + 1, end = start + length
            guard end <= bytes.count else { break }
            let field = Array(bytes[start..<end])
            switch type {
            case 0: showUI = true
            case 3, 4:
                batteryShowUI = type == 3
                battery = parseBattery(field)
            default: break
            }
            i = end
        }
        if let b = battery, b.isEmpty { battery = nil }
        return .notDiscoverable(showUI: showUI, battery: battery, batteryShowUI: batteryShowUI)
    }

    public static func parseBattery(_ field: [UInt8]) -> BatteryInfo {
        func level(_ b: UInt8) -> BatteryLevel? {
            let value = Int(b & 0x7F)
            guard value <= 100 else { return nil }
            return BatteryLevel(percent: value, charging: b & 0x80 != 0)
        }
        var info = BatteryInfo()
        if field.count == 1 {
            info.single = level(field[0])
        } else {
            if field.count > 0 { info.left = level(field[0]) }
            if field.count > 1 { info.right = level(field[1]) }
            if field.count > 2 { info.caseLevel = level(field[2]) }
        }
        return info
    }
}
