import SwiftUI

/// As próximas músicas, no lugar da capa. Volta a ler a fila sempre que a faixa muda.
struct UpNextView: View {
    let snap: NowPlayingSnapshot
    let browser: String
    @EnvironmentObject private var vm: NotchViewModel
    @State private var result: WebPlayerControl.QueueResult?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("A seguir")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                if case .ok(let q)? = result, q.remaining > 0 {
                    Text("\(q.remaining)")
                        .font(.system(size: 10, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Color.white.opacity(0.45))
                }
            }
            .frame(height: 24)
            list
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: snap.trackKey) { await load() }
    }

    @ViewBuilder
    private var list: some View {
        switch result {
        case nil: message("A ler a fila…")
        case .ok(let q)? where !q.next.isEmpty:
            ScrollView(showsIndicators: false) {
                VStack(spacing: 5) {
                    ForEach(Array(q.next.enumerated()), id: \.offset) { i, item in row(i, item) }
                }
                .padding(.bottom, 10)
            }
            .mask(LinearGradient(stops: [.init(color: .black, location: 0.85), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
        case .ok?: message("Não há mais músicas na fila")
        case .noPage?: message("Não encontrei a janela do YouTube Music")
        case .failed(let why)?:
            message(why.localizedCaseInsensitiveContains("javascript")
                ? "No browser, liga Ver ▸ Programador ▸ Permitir JavaScript a partir de Eventos Apple"
                : why.contains("-1743") ? "Autoriza o NotchLume a controlar o browser em Privacidade ▸ Automação" : "Não consegui ler a fila")
        }
    }

    private func row(_ i: Int, _ item: WebPlayerControl.Queue.Item) -> some View {
        HStack(spacing: 7) {
            Text("\(i + 1)")
                .font(.system(size: 10, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(i == 0 ? vm.glowColor : Color.white.opacity(0.35))
                .frame(width: 15, alignment: .trailing)
            VStack(alignment: .leading, spacing: 0) {
                Text(item.title)
                    .font(.system(size: 11.5, weight: i == 0 ? .bold : .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(i == 0 ? 1 : 0.85))
                Text(item.artist)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.5))
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            Text(item.time)
                .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                .foregroundStyle(Color.white.opacity(0.4))
                .fixedSize()
        }
        .help("\(item.title) — \(item.artist)")
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium, design: .rounded))
            .foregroundStyle(Color.white.opacity(0.5))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Ao mudar de faixa, a página pode demorar um instante a marcar a nova como atual.
    private func load() async {
        for attempt in 0..<4 {
            let r = await WebPlayerControl.upNext(browser: browser)
            if Task.isCancelled { return }
            var settled = true
            if case .ok(let q) = r {
                settled = q.current.localizedCaseInsensitiveContains(snap.title) || snap.title.localizedCaseInsensitiveContains(q.current) && !q.current.isEmpty
            }
            if settled || attempt == 3 {
                withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { result = r }
                return
            }
            try? await Task.sleep(for: .milliseconds(600))
            if Task.isCancelled { return }
        }
    }
}
