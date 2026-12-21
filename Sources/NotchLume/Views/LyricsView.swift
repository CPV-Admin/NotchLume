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
                synced(lines, index: currentIndex(lines, at: snap.position(at: context.date) + 0.25))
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

    private func synced(_ lines: [LyricsService.Line], index: Int) -> some View {
        let total = CGFloat(visible) * lineHeight
        return ZStack(alignment: .top) {
            VStack(spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                    let d = abs(i - index)
                    let current = i == index
                    Text(line.text.isEmpty ? "♪" : line.text)
                        .font(.system(size: current ? 17 : 13.5, weight: current ? .black : .bold, design: .rounded))
                        .foregroundStyle(current ? vm.glowColor : Color.white.opacity(d == 1 ? 0.55 : 0.2))
                        .shadow(color: current ? vm.glowColor.opacity(0.55) : .clear, radius: 8)
                        .blur(radius: current ? 0 : CGFloat(min(d, 3)) * 0.3)
                        .scaleEffect(current ? 1 : 0.96)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(maxWidth: .infinity)
                        .frame(height: lineHeight)
                }
            }
            // A linha atual fica ao meio (uma por cima, uma por baixo).
            .offset(y: CGFloat(1 - index) * lineHeight)
            .animation(.spring(response: 0.55, dampingFraction: 0.82), value: index)
        }
        .frame(height: total, alignment: .top)
        .frame(maxWidth: .infinity)
        .clipped()
        .mask(
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.18),
                                   .init(color: .black, location: 0.82), .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        )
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
