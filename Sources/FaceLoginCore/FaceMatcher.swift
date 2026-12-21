import Foundation

public enum FaceMatcher {
    public static func normalized(_ v: [Float]) -> [Float] {
        let norm = sqrt(v.reduce(0) { $0 + $1 * $1 })
        guard norm > 0 else { return v }
        return v.map { $0 / norm }
    }

    /// 1 - semelhança de cosseno (0 = idêntico, 2 = oposto).
    public static func distance(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 2 }
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in 0..<a.count { dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
        guard na > 0, nb > 0 else { return 2 }
        return 1 - dot / (sqrt(na) * sqrt(nb))
    }

    public static func bestDistance(_ probe: [Float], templates: [[Float]]) -> Float {
        templates.map { distance(probe, $0) }.min() ?? 2
    }

    /// Mediana das melhores distâncias de cada frame capturado: robusta a frames maus.
    public static func score(probes: [[Float]], templates: [[Float]]) -> Float {
        let d = probes.map { bestDistance($0, templates: templates) }.sorted()
        guard !d.isEmpty else { return 2 }
        return d[d.count / 2]
    }

    /// Limite sugerido a partir da variação entre as próprias amostras do registo.
    public static let minThreshold: Float = 0.06
    public static let maxThreshold: Float = 0.35

    public static func suggestedThreshold(templates: [[Float]]) -> Float {
        guard templates.count >= 3 else { return 0.15 }
        var loo: [Float] = []
        for (i, t) in templates.enumerated() {
            var others = templates; others.remove(at: i)
            loo.append(bestDistance(t, templates: others))
        }
        let worst = loo.max() ?? 0.1
        return min(max(worst * 2.0, minThreshold), maxThreshold)
    }
}
