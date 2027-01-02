import NotchLumeRing
import SwiftUI

/// Uma fatia do anel, com uma pequena folga entre vizinhas.
private struct Slice: Shape {
    let index: Int
    let count: Int
    let inner: CGFloat
    let outer: CGFloat

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let step = 360.0 / Double(count), middle = Double(index) * step - 90
        func arc(_ r: CGFloat) -> (Angle, Angle) {
            let gap = Double(2.0 / r) * 180 / .pi
            return (.degrees(middle - step / 2 + gap), .degrees(middle + step / 2 - gap))
        }
        let o = arc(outer), i = arc(inner)
        var p = Path()
        p.addArc(center: c, radius: outer, startAngle: o.0, endAngle: o.1, clockwise: false)
        p.addArc(center: c, radius: inner, startAngle: i.1, endAngle: i.0, clockwise: true)
        p.closeSubpath()
        return p
    }
}

struct RingView: View {
    @ObservedObject var state: RingState
    @ObservedObject var settings: SettingsStore

    private var accent: Color { settings.accentColor }

    var body: some View {
        ZStack {
            ForEach(Array(state.slices.enumerated()), id: \.element.id) { i, action in
                let on = state.hovered == i
                Slice(index: i, count: state.slices.count, inner: RingGeometry.inner + 4, outer: RingGeometry.outer + (on ? 7 : 0))
                    .fill(on ? AnyShapeStyle(accent) : AnyShapeStyle(Color(white: 0.07).opacity(0.95)))
                    .overlay {
                        Slice(index: i, count: state.slices.count, inner: RingGeometry.inner + 4, outer: RingGeometry.outer + (on ? 7 : 0))
                            .stroke(Color.white.opacity(on ? 0.35 : 0.1), lineWidth: 1)
                    }
                label(action, on: on).offset(position(i)).transition(.opacity)
            }
            center
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.45), radius: 14, y: 4)
        .scaleEffect(state.visible ? 1 : 0.6)
        .opacity(state.visible ? 1 : 0)
        .animation(.spring(response: 0.2, dampingFraction: 0.75), value: state.hovered)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }

    private func position(_ i: Int) -> CGSize {
        let angle = Double(i) / Double(max(1, state.slices.count)) * 2 * .pi
        let r = Double(RingGeometry.inner + RingGeometry.outer) / 2 + 6
        return CGSize(width: sin(angle) * r, height: -cos(angle) * r)
    }

    private func label(_ action: RingAction, on: Bool) -> some View {
        VStack(spacing: 4) {
            Image(systemName: action.symbol).font(.system(size: 17, weight: .semibold)).frame(height: 20)
            Text(action.title)
                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(on ? Color.black : Color.white.opacity(0.92))
        .frame(width: state.slices.count > 8 ? 54 : 64)
    }

    private var center: some View {
        ZStack {
            Circle().fill(Color.black.opacity(0.95))
            Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            VStack(spacing: 2) {
                Image(systemName: centerSymbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(accent)
                Text(centerText)
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 7)
        }
        .frame(width: RingGeometry.inner * 2 - 4, height: RingGeometry.inner * 2 - 4)
    }

    private var hoveredAction: RingAction? { state.hovered.flatMap { state.slices.indices.contains($0) ? state.slices[$0] : nil } }

    private var centerSymbol: String { hoveredAction == nil ? (state.kind == .starter ? "xmark" : state.kind.symbol) : hoveredAction!.symbol }

    private var centerText: String {
        guard let a = hoveredAction else {
            if state.kind == .starter { return "Fechar" }
            if state.fileCount == 0 { return "" }
            return state.fileCount == 1 ? "1 ficheiro" : "\(state.fileCount) ficheiros"
        }
        // «Converter» diz logo para que formato vai.
        if a.type == "convert", a.value.isEmpty, state.kind != .files, let p = state.preferred { return "→ \(p.uppercased())" }
        return a.title
    }
}
