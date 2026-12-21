import AppKit
import NotchLumeBuds
import SwiftUI

// MARK: - Imagem dos fones (PNG do modelo, ou SF Symbol)

struct BudsImage: View {
    let profileID: String?
    let kind: BudsKind
    let size: CGFloat
    var symbol: String? = nil
    @EnvironmentObject private var buds: BudsService

    var body: some View {
        Group {
            if symbol == nil, let url = buds.imageURL(profileID: profileID), let img = NSImage(contentsOf: url) {
                Image(nsImage: img).resizable().scaledToFit()
            } else {
                Image(systemName: symbol ?? kind.symbol)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.white)
                    .padding(size * 0.08)
            }
        }
        .frame(width: size, height: size)
        .id(buds.imageRevision)
    }
}

// MARK: - Asas do notch fechado

/// Lado esquerdo: imagem + nome (este lado abre o notch).
struct BudsLeftWing: View {
    let height: CGFloat
    @EnvironmentObject private var buds: BudsService

    var body: some View {
        if let p = buds.presence {
            HStack(spacing: 6) {
                BudsImage(profileID: p.profileID, kind: p.kind, size: height - 12)
                Text(p.name)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 10)
            .transition(.scale.combined(with: .opacity))
        }
    }
}

/// Lado direito: botão Emparelhar/Ligar, "A ligar…", ou L/C/R. O rato aqui não abre o notch.
struct BudsRightWing: View {
    let height: CGFloat
    @EnvironmentObject private var buds: BudsService
    @EnvironmentObject private var vm: NotchViewModel

    var body: some View {
        if let p = buds.presence {
            Group {
                switch p.status {
                case .notPaired: action("Emparelhar", help: "Emparelhar e ligar a este Mac")
                case .paired: action("Ligar", help: "Ligar a este Mac")
                case .connecting(let message):
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini).tint(vm.glowColor)
                        Text(message)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.85))
                    }
                case .failed(let message):
                    Button { buds.connectShown() } label: {
                        Label("Tentar outra vez", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .buttonStyle(PressableStyle())
                    .help(message)
                case .connected:
                    BudsBatteryLine(battery: p.battery, tint: vm.glowColor)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 9)
            .transition(.scale.combined(with: .opacity))
        }
    }

    private func action(_ title: String, help: String) -> some View {
        Button { buds.connectShown() } label: {
            Text(title)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(.black)
                .padding(.horizontal, 11)
                .frame(height: height - 12)
                .background(Capsule().fill(vm.glowColor))
                .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .help(help)
    }
}

/// "L 80%  C 60%  R 75%" (ou só "85%" nos fones de uma peça); o que faltar fica "—".
struct BudsBatteryLine: View {
    let battery: BatteryInfo?
    let tint: Color

    var body: some View {
        HStack(spacing: 7) {
            if let single = battery?.single, battery?.left == nil, battery?.right == nil {
                item(nil, single)
            } else {
                item("L", battery?.left)
                item("C", battery?.caseLevel)
                item("R", battery?.right)
            }
        }
        .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
    }

    private func item(_ label: String?, _ level: BatteryLevel?) -> some View {
        HStack(spacing: 2) {
            if let label { Text(label).foregroundStyle(Color.white.opacity(0.55)) }
            if let level {
                if level.charging {
                    Image(systemName: "bolt.fill").font(.system(size: 8, weight: .heavy)).foregroundStyle(.green)
                }
                Text("\(level.percent)%")
                    .foregroundStyle(level.percent <= 20 ? .orange : tint)
                    .contentTransition(.numericText())
            } else {
                Text("—").foregroundStyle(Color.white.opacity(0.4))
            }
        }
    }
}
