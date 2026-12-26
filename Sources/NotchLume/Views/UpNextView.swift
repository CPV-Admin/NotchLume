import SwiftUI

/// As próximas músicas, no lugar da capa. Volta a ler a fila sempre que a faixa muda.
struct UpNextView: View {
    let snap: NowPlayingSnapshot
    let browser: String
    @EnvironmentObject private var vm: NotchViewModel
    /// Linha em que carregaste, até a música mudar.
    @State private var starting: Int?
    @State private var hovered: Int?
    @State private var result: WebPlayerControl.QueueResult?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("A seguir")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                if case .ok(let q)? = result, let note = note(q) {
                    Label(note.text, systemImage: note.symbol)
                        .labelStyle(TightLabel())
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(note.on ? vm.glowColor : Color.white.opacity(0.45))
                        .lineLimit(1)
                }
            }
            .frame(height: 24)
            list
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: snap.trackKey) {
            await load()
            // A repetição, o aleatório e a fila também mudam na própria página.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.5))
                if Task.isCancelled { return }
                let r = await WebPlayerControl.upNext(browser: browser)
                if !Task.isCancelled, r != result { withAnimation(.easeOut(duration: 0.2)) { result = r } }
            }
        }
    }

    @ViewBuilder
    private var list: some View {
        switch result {
        case nil: message("A ler a fila…")
        case .ok(let q)? where !q.next.isEmpty:
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 1) {
                    ForEach(Array(q.next.enumerated()), id: \.offset) { i, item in
                        if let title = divider(q.next, i) { separator(title.text, symbol: title.symbol) }
                        Button { play(item, at: i) } label: { row(i, item) }
                            .buttonStyle(PressableStyle())
                            .disabled(starting != nil)
                            .onHover { h in if h { hovered = i } else if hovered == i { hovered = nil } }
                            .help("Tocar \(item.title) — \(item.artist)")
                    }
                }
                .padding(.bottom, 10)
            }
            // Fila nova: volta ao princípio.
            .id(q.current)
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
            Group {
                if starting == i {
                    ProgressView().controlSize(.mini)
                } else if hovered == i {
                    Image(systemName: "play.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(vm.glowColor)
                } else {
                    Text("\(i + 1)")
                        .font(.system(size: 10, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(i == 0 ? vm.glowColor : Color.white.opacity(0.35))
                        .opacity(item.part == .suggested ? 0 : 1)
                }
            }
            .frame(width: 16)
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
        .opacity(item.part == .suggested && hovered != i ? 0.6 : 1)
        .padding(.vertical, 2)
        .padding(.trailing, 4)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(hovered == i ? 0.08 : 0)))
        .contentShape(Rectangle())
    }

    /// Ao lado de «A seguir»: a repetição ligada, ou quantas faltam da playlist.
    private func note(_ q: WebPlayerControl.Queue) -> (text: String, symbol: String, on: Bool)? {
        switch q.repeat {
        case "ALL": return ("A repetir", "repeat", true)
        case "ONE": return ("A repetir esta música", "repeat.1", true)
        default:
            let left = q.next.filter { $0.part == .playlist }.count
            return left > 0 ? ("\(left) da playlist", "music.note.list", false) : nil
        }
    }

    /// Título a pôr antes da linha `i`, onde a playlist acaba.
    private func divider(_ items: [WebPlayerControl.Queue.Item], _ i: Int) -> (text: String, symbol: String)? {
        guard items[i].part != .playlist, i == 0 || items[i - 1].part != items[i].part else { return nil }
        return items[i].part == .again ? ("Volta ao início da playlist", "repeat") : ("Fim da playlist · Sugestões", "sparkles")
    }

    private func separator(_ text: String, symbol: String) -> some View {
        HStack(spacing: 6) {
            line
            Label(text, systemImage: symbol)
                .labelStyle(TightLabel())
                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                .foregroundStyle(vm.glowColor)
                .fixedSize()
            line
        }
        .padding(.vertical, 5)
    }

    private var line: some View { Rectangle().fill(Color.white.opacity(0.15)).frame(height: 1) }

    private func play(_ item: WebPlayerControl.Queue.Item, at index: Int) {
        starting = index
        Task {
            if await WebPlayerControl.play(item, at: index, browser: browser) {
                // A lista volta a ler-se quando a faixa muda; isto é só para não ficar à espera para sempre.
                try? await Task.sleep(for: .seconds(4))
            } else {
                await load()
            }
            starting = nil
        }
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
                withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { result = r; starting = nil }
                return
            }
            try? await Task.sleep(for: .milliseconds(600))
            if Task.isCancelled { return }
        }
    }
}

private struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) { configuration.icon; configuration.title }
    }
}
