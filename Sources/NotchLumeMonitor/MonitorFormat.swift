import Foundation
import SwiftUI

/// Formatação em pt-PT (vírgula decimal). Sem valor → "—" ou "Indisponível", nunca um zero a fingir.
enum Fmt {
    static let unavailable = "Indisponível"
    static let dash = "—"
    private static let locale = Locale(identifier: "pt_PT")

    private static let memory: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .memory
        f.allowedUnits = [.useMB, .useGB, .useTB]
        return f
    }()
    private static let file: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

    static func number(_ v: Double, decimals: Int) -> String {
        let f = NumberFormatter()
        f.locale = locale
        f.minimumFractionDigits = decimals
        f.maximumFractionDigits = decimals
        return f.string(from: NSNumber(value: v)) ?? String(format: "%.\(decimals)f", v)
    }

    static func memoryBytes(_ b: UInt64) -> String {
        if b == 0 { return "0 MB" }     // o formatador escreve "Zero KB"
        return memory.string(fromByteCount: Int64(clamping: b)).replacingDot()
    }
    static func fileBytes(_ b: Int64) -> String { file.string(fromByteCount: b).replacingDot() }

    static func rate(_ bytesPerSecond: Double?) -> String {
        guard let bytesPerSecond else { return dash }
        return file.string(fromByteCount: Int64(bytesPerSecond.rounded())).replacingDot() + "/s"
    }

    static func percent(_ fraction: Double?) -> String {
        guard let fraction else { return dash }
        return "\(Int((min(1, max(0, fraction)) * 100).rounded()))%"
    }

    static func processCPU(_ percent: Double?) -> String {
        guard let percent else { return dash }
        return number(percent, decimals: 1)
    }

    static func processMemory(_ bytes: UInt64?) -> String { bytes.map(memoryBytes) ?? dash }
}

private extension String {
    /// O `ByteCountFormatter` já usa a localização do sistema; isto só garante a vírgula quando corre noutro locale.
    func replacingDot() -> String {
        Locale.current.identifier.hasPrefix("pt") ? self : replacingOccurrences(of: ".", with: ",")
    }
}

/// Cor conforme a carga (as mesmas do separador Sistema do notch).
func monitorLoadColor(_ v: Double) -> Color {
    switch v {
    case ..<0.5: return Color(red: 0.35, green: 0.85, blue: 0.55)
    case ..<0.75: return Color(red: 1, green: 0.84, blue: 0.25)
    case ..<0.9: return Color(red: 1, green: 0.58, blue: 0.2)
    default: return Color(red: 1, green: 0.3, blue: 0.3)
    }
}
