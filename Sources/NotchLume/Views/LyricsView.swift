import SwiftUI

/// Letra da música (ao lado do slider): 5 linhas de cada vez, a atual destacada ao meio; as outras sobem com uma mola.
struct LyricsPanel: View {
    let snap: NowPlayingSnapshot
    @EnvironmentObject private var vm: NotchViewModel
    @EnvironmentObject private var lyrics: LyricsService

    private let lineHeight: CGFloat = 28
    private let visible = 3

    var body: some View {
        content(snap)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func content(_ snap: NowPlayingSnapshot) -> some View {
        switch lyrics.state {
        case .synced(let lines):
            TimelineView(.periodic(from: .now, by: 0.1)) { context in
                SyncedLyrics(lines: lines, index: currentIndex(lines, at: snap.position(at: context.date) + 0.25),
                             tint: vm.glowColor, lineHeight: lineHeight, visible: visible)
                    .equatable()
            }
        case .plain(let lines):
            ScrollView(showsIndicators: false) {
                VStack(spacing: 6) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                        Text(l.isEmpty ? " " : l)
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.7))
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }
            // Sem tempos: dá para rolar, mas fica dentro do espaço da letra.
            .frame(height: CGFloat(visible) * lineHeight + 8)
            .clipped()
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.18),
                                         .init(color: .black, location: 0.82), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
        case .loading, .idle:
            message("À procura da letra…", symbol: "magnifyingglass")
        case .notFound:
            message("Sem letra para esta música", symbol: "text.badge.xmark")
        case .failed:
            message("Sem ligação às letras", symbol: "wifi.exclamationmark")
        }
    }

    /// Linha que está a ser cantada (-1 antes da primeira).
    private func currentIndex(_ lines: [LyricsService.Line], at t: Double) -> Int {
        var lo = 0, hi = lines.count - 1, ans = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if lines[mid].time <= t { ans = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return ans
    }

    private func message(_ text: String, symbol: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 16))
            Text(text).font(.system(size: 10.5, weight: .medium, design: .rounded)).multilineTextAlignment(.center)
        }
        .foregroundStyle(Color.white.opacity(0.45))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Linhas com tempos. Só volta a desenhar quando muda a linha, e só as que estão à volta da atual:
/// a letra inteira (dezenas de linhas com desfoque) pesava ao abrir o notch.
private struct SyncedLyrics: View, Equatable {
    let lines: [LyricsService.Line]
    let index: Int
    let tint: Color
    let lineHeight: CGFloat
    let visible: Int

    /// Folga de linhas escondidas para a mola ter o que mostrar a subir ou a descer.
    private var rows: Range<Int> {
        let first = max(0, index - 3)
        return first..<max(first, min(lines.count, index + 5))
    }

    var body: some View {
        ZStack(alignment: .top) {
            ForEach(rows, id: \.self) { i in
                row(i)
                    // A linha atual fica ao meio (uma por cima, uma por baixo).
                    .offset(y: CGFloat(i - index + 1) * lineHeight)
                    .transition(.opacity)
            }
        }
        .animation(.spring(response: 0.55, dampingFraction: 0.82), value: index)
        .frame(height: CGFloat(visible) * lineHeight, alignment: .top)
        .frame(maxWidth: .infinity)
        .clipped()
        .mask(
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.18),
                                   .init(color: .black, location: 0.82), .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        )
    }

    /// As duas versões da linha (atual e as outras) ficam desenhadas: ao mudar só se mexe na opacidade e na escala.
    /// Animar o tamanho da letra obrigava a redesenhar o texto em cada fotograma.
    private func row(_ i: Int) -> some View {
        let current = i == index
        let text = lines[i].text.isEmpty ? "♪" : lines[i].text
        return ZStack {
            label(text, size: 13.5, weight: .bold)
                .foregroundStyle(.white)
                .blur(radius: 0.3)
                .scaleEffect(current ? 1.2 : 0.96)
                .opacity(current ? 0 : (abs(i - index) == 1 ? 0.55 : 0.2))
            label(text, size: 17, weight: .black)
                .foregroundStyle(tint)
                .shadow(color: tint.opacity(0.55), radius: 8)
                .scaleEffect(current ? 1 : 0.8)
                .opacity(current ? 1 : 0)
        }
        .frame(maxWidth: .infinity)
        .frame(height: lineHeight)
    }

    private func label(_ text: String, size: CGFloat, weight: Font.Weight) -> some View {
        Text(text)
            .font(.system(size: size, weight: weight, design: .rounded))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}
