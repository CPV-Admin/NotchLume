import AppKit
import SwiftUI

// MARK: - Prateleira

struct ShelfView: View {
    @EnvironmentObject private var vm: NotchViewModel
    @EnvironmentObject private var shelf: ShelfStore
    @EnvironmentObject private var share: ShareService
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        content
            // Começa já a procurar o telemóvel, para o envio ser imediato.
            .onAppear { if settings.moduleShare { share.browse() } }
    }

    @ViewBuilder
    private var content: some View {
        if shelf.items.isEmpty {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), style: StrokeStyle(lineWidth: 1.2, dash: [6, 5]))
                .overlay(
                    VStack(spacing: 6) {
                        Image(systemName: "tray.and.arrow.down")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(vm.glowColor)
                        Text("Arrasta ficheiros para aqui")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                        Text("Ficam guardados para os levares para outra app ou enviares por AirDrop.")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.5))
                    }
                    .multilineTextAlignment(.center)
                    .padding()
                )
                .foregroundStyle(.white)
        } else {
            HStack(spacing: 12) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(shelf.items) { item in
                            ShelfTile(item: item, selected: shelf.selection.contains(item.id), tint: vm.glowColor)
                                .transition(.scale(scale: 0.6).combined(with: .opacity))
                        }
                    }
                    .padding(.vertical, 4)
                }
                VStack(spacing: 6) {
                    CapsuleButton(title: "AirDrop", symbol: "dot.radiowaves.up.forward", tint: vm.glowColor, prominent: true, stretch: true) {
                        vm.forceCollapse()
                        shelf.airDrop()
                    }
                    if settings.moduleShare {
                        CapsuleButton(title: "Telemóvel", symbol: "iphone.gen3", stretch: true) {
                            let urls = shelf.actionTargets
                            vm.forceCollapse()
                            share.send(urls)
                        }
                    }
                    CapsuleButton(title: "Finder", symbol: "folder", stretch: true) { shelf.revealInFinder() }
                    CapsuleButton(title: "Limpar", symbol: "xmark", stretch: true) {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { shelf.clear() }
                    }
                    Text(shelf.selection.isEmpty ? "\(shelf.items.count) itens" : "\(shelf.selection.count) selecionados")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.45))
                }
                .frame(width: 118)
            }
        }
    }
}


private struct ShelfTile: View {
    let item: ShelfItem
    let selected: Bool
    let tint: Color
    @EnvironmentObject private var shelf: ShelfStore
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 4) {
            Image(nsImage: item.icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 46, height: 46)
                .shadow(color: .black.opacity(0.4), radius: 3, y: 2)
            Text(item.name)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.85))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(height: 26, alignment: .top)
        }
        .padding(6)
        .frame(width: 82)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(selected ? tint.opacity(0.28) : Color.white.opacity(hovering ? 0.08 : 0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(selected ? tint.opacity(0.8) : Color.clear, lineWidth: 1)
        )
        .overlay(alignment: .topTrailing) {
            if hovering {
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { shelf.remove(item) }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Color.black, Color.white.opacity(0.85))
                }
                .buttonStyle(PressableStyle())
                .offset(x: 4, y: -4)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .scaleEffect(hovering ? 1.04 : 1)
        .onHover { h in withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { hovering = h } }
        .onTapGesture(count: 2) { shelf.open(item) }
        .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { shelf.toggleSelection(item) } }
        .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
        .contextMenu {
            Button("Abrir") { shelf.open(item) }
            Button("Mostrar no Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            Button("Copiar caminho") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.url.path, forType: .string)
            }
            Divider()
            Button("Remover da prateleira") { shelf.remove(item) }
        }
        .help(item.url.path)
    }
}

// MARK: - Foco

/// Separador Foco: Pomodoro ou cronómetro, com um seletor no canto.
struct FocusView: View {
    @EnvironmentObject private var vm: NotchViewModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var stopwatch: Stopwatch
    @EnvironmentObject private var focus: FocusTimer
    @Namespace private var modeNamespace

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if settings.focusMode == "cronometro" {
                    StopwatchView().transition(.move(edge: .trailing).combined(with: .opacity))
                } else {
                    PomodoroView().transition(.move(edge: .leading).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 2) {
                modeButton("pomodoro", symbol: "timer", help: "Pomodoro", active: focus.isRunning)
                modeButton("cronometro", symbol: "stopwatch", help: "Cronómetro", active: stopwatch.isRunning)
            }
            .padding(2)
            .background(Capsule().fill(Color.white.opacity(0.06)))
        }
    }

    private func modeButton(_ mode: String, symbol: String, help: String, active: Bool) -> some View {
        let selected = settings.focusMode == mode
        return Button {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { settings.focusMode = mode }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(selected ? vm.glowColor : Color.white.opacity(0.5))
                .frame(width: 28, height: 20)
                .background {
                    if selected {
                        Capsule().fill(Color.white.opacity(0.12)).matchedGeometryEffect(id: "mode", in: modeNamespace)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    // Pontinho quando o outro modo está a contar em segundo plano.
                    if active && !selected { Circle().fill(vm.glowColor).frame(width: 5, height: 5).offset(x: -3, y: 2) }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .help(help)
    }
}

struct StopwatchView: View {
    @EnvironmentObject private var vm: NotchViewModel
    @EnvironmentObject private var stopwatch: Stopwatch

    var body: some View {
        HStack(alignment: .center, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !stopwatch.isRunning)) { context in
                    Text(Stopwatch.format(stopwatch.elapsed(at: context.date)))
                        .font(.system(size: 44, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                        .shadow(color: vm.glowColor.opacity(stopwatch.isRunning ? 0.5 : 0), radius: 10)
                }
                HStack(spacing: 6) {
                    CapsuleButton(title: stopwatch.isRunning ? "Pausa" : (stopwatch.hasTime ? "Continuar" : "Começar"),
                                  symbol: stopwatch.isRunning ? "pause.fill" : "play.fill",
                                  tint: vm.glowColor, prominent: true) { stopwatch.toggle() }
                    CapsuleButton(title: "Volta", symbol: "flag.fill") {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { stopwatch.lap() }
                    }
                    .disabled(!stopwatch.isRunning)
                    .opacity(stopwatch.isRunning ? 1 : 0.4)
                    GlyphButton(symbol: "arrow.counterclockwise", size: 12, help: "Zerar") {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { stopwatch.reset() }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("VOLTAS")
                    .font(.system(size: 9, weight: .heavy, design: .rounded))
                    .tracking(1.2)
                    .foregroundStyle(Color.white.opacity(0.4))
                if stopwatch.laps.isEmpty {
                    Text("Carrega em Volta para marcar tempos.")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.4))
                } else {
                    ForEach(Array(stopwatch.laps.prefix(4).enumerated()), id: \.offset) { index, total in
                        let number = stopwatch.laps.count - index
                        let previous = index + 1 < stopwatch.laps.count ? stopwatch.laps[index + 1] : 0
                        HStack {
                            Text("\(number)").foregroundStyle(Color.white.opacity(0.4)).frame(width: 18, alignment: .leading)
                            Text("+" + Stopwatch.format(total - previous)).foregroundStyle(vm.glowColor)
                            Spacer()
                            Text(Stopwatch.format(total)).foregroundStyle(Color.white.opacity(0.7))
                        }
                        .font(.system(size: 11, weight: .medium, design: .rounded).monospacedDigit())
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 26)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct PomodoroView: View {
    @EnvironmentObject private var vm: NotchViewModel
    @EnvironmentObject private var focus: FocusTimer
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        let ring = min(124, max(80, vm.expandedSize.height - vm.headerHeight - 34))
        HStack(spacing: 22) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.08), lineWidth: 8)
                Circle()
                    .trim(from: 0, to: max(0.001, focus.progress))
                    .stroke(
                        AngularGradient(colors: [vm.glowColor.opacity(0.5), vm.glowColor], center: .center),
                        style: StrokeStyle(lineWidth: 8, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .shadow(color: vm.glowColor.opacity(0.6), radius: focus.isRunning ? 8 : 0)
                    .animation(.linear(duration: 0.25), value: focus.progress)
                VStack(spacing: 0) {
                    Text(focus.remainingText)
                        .font(.system(size: ring * 0.22, weight: .bold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText(countsDown: true))
                        .animation(.snappy, value: focus.remainingText)
                    Text(focus.phase.label.uppercased())
                        .font(.system(size: 9, weight: .heavy, design: .rounded))
                        .tracking(1.5)
                        .foregroundStyle(vm.glowColor)
                }
            }
            .frame(width: ring, height: ring)

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(focus.phase == .focus ? "Tempo de concentração" : "Pausa merecida")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                    Text(sessionsText)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.5))
                }
                HStack(spacing: 6) {
                    CapsuleButton(title: focus.isRunning ? "Pausa" : "Começar",
                                  symbol: focus.isRunning ? "pause.fill" : "play.fill",
                                  tint: vm.glowColor, prominent: true) { focus.toggle() }
                    GlyphButton(symbol: "arrow.counterclockwise", size: 12, help: "Recomeçar") { focus.reset() }
                    GlyphButton(symbol: "forward.end.fill", size: 12, help: "Saltar fase") { focus.skip() }
                }
                HStack(spacing: 5) {
                    ForEach([15.0, 25.0, 50.0], id: \.self) { minutes in
                        let chosen = settings.focusMinutes == minutes
                        Button {
                            settings.focusMinutes = minutes
                            focus.reset()
                        } label: {
                            Text("\(Int(minutes)) min")
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .foregroundStyle(chosen ? Color.black : Color.white.opacity(0.7))
                                .background(Capsule().fill(chosen ? AnyShapeStyle(vm.glowColor) : AnyShapeStyle(Color.white.opacity(0.08))))
                        }
                        .buttonStyle(PressableStyle())
                    }
                }
            }
            .foregroundStyle(.white)
            Spacer(minLength: 0)
        }
    }

    private var sessionsText: String {
        switch focus.completedFocusSessions {
        case 0: return "Ainda nenhuma sessão concluída"
        case 1: return "1 sessão concluída"
        default: return "\(focus.completedFocusSessions) sessões concluídas"
        }
    }
}

// MARK: - Notas

struct NotesView: View {
    @EnvironmentObject private var vm: NotchViewModel
    @EnvironmentObject private var notes: NotesStore

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $notes.text)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .foregroundStyle(.white)
                    .tint(vm.glowColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                if notes.text.isEmpty {
                    Text("Escreve aqui uma nota rápida…")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.white.opacity(0.3))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .allowsHitTesting(false)
                }
            }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.07)))

            HStack(spacing: 6) {
                Text(notes.wordCount == 1 ? "1 palavra" : "\(notes.wordCount) palavras")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.4))
                Spacer()
                GlyphButton(symbol: "doc.on.doc", size: 10, help: "Copiar tudo") { notes.copyAll() }
                GlyphButton(symbol: "trash", size: 10, help: "Apagar a nota") { notes.text = "" }
            }
        }
    }
}
