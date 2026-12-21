import SwiftUI

/// Lado esquerdo do notch: o que se passa (este lado abre o notch).
struct ShareLeftWing: View {
    let height: CGFloat
    @EnvironmentObject private var share: ShareService
    @EnvironmentObject private var vm: NotchViewModel

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(vm.glowColor)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 11, weight: .bold, design: .rounded))
                if let subtitle {
                    Text(subtitle).font(.system(size: 9, weight: .medium)).foregroundStyle(Color.white.opacity(0.6))
                }
            }
            .foregroundStyle(.white)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 10)
    }

    private var symbol: String {
        switch share.state {
        case .done: return "checkmark.circle.fill"
        case .failed, .needsPermission: return "exclamationmark.triangle.fill"
        case .incoming: return "arrow.down.circle.fill"
        default: return "iphone.gen3"
        }
    }

    private var title: String {
        switch share.state {
        case .searching: return "A procurar o telemóvel…"
        case .choose: return "Enviar para…"
        case .waiting(let name): return name
        case .incoming(let name, _, _): return name
        case .transferring(let title, _, _): return title
        case .done(let text, _): return text
        case .failed(let text): return text
        case .needsPermission: return "Autoriza a Rede Local"
        case nil: return ""
        }
    }

    private var subtitle: String? {
        switch share.state {
        case .needsPermission: return "Para encontrar o telemóvel"
        case .waiting: return "À espera que aceites no telemóvel"
        case .incoming(_, let summary, let code): return code.map { "Código \($0) · \(summary)" } ?? summary
        case .transferring(_, _, let speed): return speed.isEmpty ? nil : speed
        default: return nil
        }
    }
}

/// Lado direito: botões e progresso (o rato aqui não abre o notch).
struct ShareRightWing: View {
    let height: CGFloat
    @EnvironmentObject private var share: ShareService
    @EnvironmentObject private var vm: NotchViewModel

    var body: some View {
        HStack(spacing: 6) {
            switch share.state {
            case .incoming:
                button("Recusar", prominent: false) { share.answer(false) }
                button("Aceitar", prominent: true) { share.answer(true) }
            case .choose(let phones):
                ForEach(phones.prefix(2)) { p in button(p.name, prominent: true) { share.pick(p) } }
                close
            case .searching, .waiting:
                ProgressView().controlSize(.mini).tint(vm.glowColor)
                close
            case .transferring(_, let fraction, _):
                ProgressView(value: fraction).progressViewStyle(.linear).tint(vm.glowColor).frame(width: 70)
                Text("\(Int(fraction * 100))%")
                    .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                close
            case .done(_, let urls):
                if !urls.isEmpty { button("Abrir", prominent: true) { share.openDone(urls) } }
                close
            case .needsPermission:
                button("Abrir Definições", prominent: true) { share.openLocalNetworkSettings() }
                close
            case .failed:
                close
            case nil:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.trailing, 9)
    }

    private var close: some View {
        Button { share.cancel() } label: {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .heavy))
                .foregroundStyle(Color.white.opacity(0.7))
                .frame(width: height - 12, height: height - 12)
                .background(Circle().fill(Color.white.opacity(0.1)))
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
    }

    private func button(_ title: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(prominent ? Color.black : Color.white)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: height - 12)
                .background(Capsule().fill(prominent ? AnyShapeStyle(vm.glowColor) : AnyShapeStyle(Color.white.opacity(0.14))))
                .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
    }
}
