import NotchLumeFace
import SwiftUI

/// Lado esquerdo: o que está a ser verificado e o veredicto (✓ / ✗) à vista no notch.
struct FaceLeftWing: View {
    let height: CGFloat
    @EnvironmentObject private var face: FaceModule
    @EnvironmentObject private var vm: NotchViewModel

    var body: some View {
        HStack(spacing: 6) {
            icon
            Text(title)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 10)
        .animation(.spring(response: 0.4, dampingFraction: 0.75), value: face.phase)
    }

    @ViewBuilder private var icon: some View {
        switch face.phase {
        case .success:
            Image(systemName: "checkmark.circle.fill").font(.system(size: 15, weight: .bold))
                .foregroundStyle(.green).symbolEffect(.bounce, value: face.phase)
                .transition(.scale.combined(with: .opacity))
        case .failure:
            Image(systemName: "xmark.octagon.fill").font(.system(size: 15, weight: .bold))
                .foregroundStyle(.red).symbolEffect(.bounce, value: face.phase)
                .transition(.scale.combined(with: .opacity))
        case .notice(_, let symbol):
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(.orange)
        case .prompt:
            Image(systemName: "key.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(.orange)
        default:
            Image(systemName: "faceid").font(.system(size: 14, weight: .semibold))
                .foregroundStyle(vm.glowColor).symbolEffect(.pulse, options: .repeating)
        }
    }

    private var title: String {
        switch face.phase {
        case .verifying(let t, _, _): return t
        case .enrolling: return "Registar rosto"
        case .success(let s): return s
        case .failure(let t, _, _): return t
        case .notice(let t, _): return t
        case .prompt(let t, _, _): return t
        case .idle: return ""
        }
    }
}

/// Lado direito: cancelar / tentar de novo (o rato aqui não abre o notch).
struct FaceRightWing: View {
    let height: CGFloat
    @EnvironmentObject private var face: FaceModule
    @EnvironmentObject private var vm: NotchViewModel

    var body: some View {
        HStack(spacing: 6) {
            switch face.phase {
            case .verifying, .enrolling:
                round("xmark") { face.cancel() }
            case .failure(_, _, let canRetry):
                if canRetry { pill("Tentar de novo") { face.retry() } }
                round("xmark") { face.cancel() }
            case .prompt(_, _, let button):
                pill(button) { face.dismiss(); vm.showFacePanel(tab: .lock) }
                round("xmark") { face.dismiss() }
            default:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.trailing, 9)
    }

    private func round(_ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .heavy))
                .foregroundStyle(Color.white.opacity(0.7))
                .frame(width: height - 12, height: height - 12)
                .background(Circle().fill(Color.white.opacity(0.1)))
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
    }

    private func pill(_ text: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(.black)
                .padding(.horizontal, 9)
                .frame(height: height - 12)
                .background(Capsule().fill(Color.white))
                .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
    }
}

/// Por baixo do notch: círculo da câmara e instruções (durante a verificação) ou o motivo da falha.
struct FaceDropdown: View {
    @EnvironmentObject private var face: FaceModule
    @EnvironmentObject private var vm: NotchViewModel

    static func height(for phase: FaceModule.Phase) -> CGFloat {
        switch phase {
        case .verifying: return 96
        case .enrolling: return 148
        case .failure, .prompt: return 30
        default: return 0
        }
    }

    var body: some View {
        switch face.phase {
        case .verifying(_, let message, _):
            HStack(spacing: 14) {
                FacePreviewCircle(session: face.previewSession)
                    .frame(width: 64, height: 64)
                Text(message)
                    .font(.system(size: 15, weight: .heavy, design: .rounded))
                    .foregroundStyle(LinearGradient(colors: [.white, vm.glowColor], startPoint: .leading, endPoint: .trailing))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                    .animation(.easeInOut(duration: 0.2), value: message)
                    .frame(maxWidth: 190, alignment: .leading)
            }
            .padding(.bottom, 6)
            .transition(.opacity)
        case .enrolling(let message):
            HStack(spacing: 18) {
                FaceEnrollRing(size: 132)
                Text(message)
                    .font(.system(size: 16, weight: .heavy, design: .rounded))
                    .foregroundStyle(LinearGradient(colors: [.white, vm.glowColor], startPoint: .leading, endPoint: .trailing))
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                    .animation(.easeInOut(duration: 0.2), value: message)
                    .frame(width: 230, alignment: .leading)
            }
            .padding(.bottom, 8)
            .transition(.opacity)
        case .failure(_, let message, _), .prompt(_, let message, _):
            Text(message)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.75))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 14)
                .transition(.opacity)
        default:
            EmptyView()
        }
    }
}
