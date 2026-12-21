import Foundation

/// Tira o endereço Bluetooth clássico (BR/EDR) dos dados de fabricante de um anúncio BLE.
/// É o que permite emparelhar e ligar sem procurar dispositivos.
public enum ClassicAddress {
    /// Microsoft Swift Pair: 06 00 | 03 | 01 | rssi | endereço (6, little-endian) | classe (3) | nome
    public static func swiftPair(_ m: [UInt8]) -> String? {
        guard m.count >= 11, m[0] == 0x06, m[1] == 0x00, m[2] == 0x03, m[3] == 0x01 else { return nil }
        return format(Array(m[5..<11]))
    }

    /// Nothing/CMF (empresa 0x0CCB, ou payload de só 6 bytes): os últimos 6 bytes, little-endian.
    public static func nothing(_ m: [UInt8]) -> String? {
        let isNothing = m.count >= 8 && m[0] == 0xCB && m[1] == 0x0C
        guard m.count == 6 || isNothing else { return nil }
        return format(Array(m.suffix(6)))
    }

    public static func format(_ littleEndian: [UInt8]) -> String {
        littleEndian.reversed().map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    /// MAC público: não é zero e o bit 0x02 do primeiro byte (administrado localmente) está a 0.
    public static func isPublic(_ address: String) -> Bool {
        guard address != "00:00:00:00:00:00", let first = UInt8(address.prefix(2), radix: 16) else { return false }
        return first & 0x02 == 0
    }

    /// Regra: um candidato já emparelhado ganha; depois o Swift Pair; depois os 6 bytes da Nothing, se for MAC público.
    public static func address(fromManufacturerData data: Data?, isPaired: (String) -> Bool) -> String? {
        guard let data else { return nil }
        return address(from: [UInt8](data), isPaired: isPaired)
    }

    public static func address(from m: [UInt8], isPaired: (String) -> Bool) -> String? {
        let sp = swiftPair(m), nt = nothing(m)
        if let paired = [sp, nt].compactMap({ $0 }).first(where: isPaired) { return paired }
        if let sp { return sp }
        if let nt, isPublic(nt) { return nt }
        return nil
    }

    /// Normaliza "3c-b0-ed-c4-45-e7" / "3cb0edc445e7" para "3C:B0:ED:C4:45:E7".
    public static func normalize(_ s: String) -> String {
        let hex = s.uppercased().filter(\.isHexDigit)
        guard hex.count == 12 else { return s.uppercased() }
        var parts: [String] = []
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            parts.append(String(hex[i..<j]))
            i = j
        }
        return parts.joined(separator: ":")
    }
}
