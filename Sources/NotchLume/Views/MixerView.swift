import SwiftUI

/// Separador Volume: volume geral + volume de cada app que está a tocar som.
struct MixerView: View {
    @EnvironmentObject private var vm: NotchViewModel
    @EnvironmentObject private var mixer: AppVolumeManager
    @EnvironmentObject private var audio: AudioOutputManager

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            volumeContent
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .onAppear { mixer.setVisible(true) }
        .onDisappear { mixer.setVisible(false) }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "slider.vertical.3").font(.system(size: 10, weight: .bold))
            Text("VOLUME POR APP").font(.system(size: 10, weight: .heavy, design: .rounded)).tracking(1.5)
            Spacer()
            if let name = audio.defaultDevice?.name {
                Label(name, systemImage: audio.defaultDevice?.symbolName ?? "speaker.wave.2")
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(Color.white.opacity(0.45))
    }

    @ViewBuilder
    private var volumeContent: some View {
            // Volume geral do Mac
            AppVolumeRow(icon: nil, symbol: audio.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                         name: "Geral", playing: true,
                         value: Binding(get: { audio.isMuted ? 0 : audio.volume }, set: { audio.setVolume($0) }),
                         muted: audio.isMuted, tint: vm.glowColor,
                         onMute: { audio.setMuted(!audio.isMuted) }, onReset: nil)

            Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)

            if mixer.apps.isEmpty {
                VStack(spacing: 4) {
                    Image(systemName: "speaker.zzz").font(.system(size: 18)).foregroundStyle(Color.white.opacity(0.3))
                    Text("Nenhuma app a tocar som").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.white.opacity(0.5))
                    Text("Quando uma app tocar som, aparece aqui.").font(.system(size: 10)).foregroundStyle(Color.white.opacity(0.35))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 18), GridItem(.flexible(), spacing: 18)], spacing: 8) {
                        ForEach(mixer.apps) { app in
                            AppVolumeRow(icon: app.icon, symbol: nil, name: app.name, playing: app.isPlaying,
                                         value: Binding(get: { mixer.isMuted(app) ? 0 : mixer.volume(for: app) },
                                                        set: { v in
                                                            if mixer.isMuted(app) { mixer.toggleMute(app) }
                                                            mixer.setVolume(v, for: app)
                                                        }),
                                         muted: mixer.isMuted(app), tint: vm.glowColor,
                                         onMute: { mixer.toggleMute(app) },
                                         onReset: mixer.volume(for: app) < 0.995 || mixer.isMuted(app) ? { mixer.reset(app) } : nil)
                        }
                    }
                }
            }
            if let failed = mixer.failed {
                Text(failed).font(.system(size: 9)).foregroundStyle(Color.orange.opacity(0.9)).lineLimit(2)
            }
    }
}

private struct AppVolumeRow: View {
    let icon: NSImage?
    let symbol: String?
    let name: String
    let playing: Bool
    @Binding var value: Float
    let muted: Bool
    let tint: Color
    let onMute: () -> Void
    let onReset: (() -> Void)?
    @State private var dragging = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onMute) {
                ZStack(alignment: .bottomTrailing) {
                    if let icon {
                        Image(nsImage: icon).resizable().frame(width: 22, height: 22)
                            .saturation(muted ? 0 : 1).opacity(muted ? 0.5 : 1)
                    } else if let symbol {
                        Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(tint).frame(width: 22, height: 22)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    if muted && icon != nil {
                        Image(systemName: "speaker.slash.fill").font(.system(size: 7, weight: .bold))
                            .foregroundStyle(.white).padding(2).background(Circle().fill(Color.red))
                            .offset(x: 3, y: 3)
                    }
                }
            }
            .buttonStyle(PressableStyle())
            .help(muted ? "Repor o som de \(name)" : "Silenciar \(name)")

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(name).font(.system(size: 10, weight: .semibold)).lineLimit(1)
                        .foregroundStyle(Color.white.opacity(playing ? 0.9 : 0.45))
                    if playing && icon != nil {
                        Circle().fill(Color.green).frame(width: 4, height: 4)
                    }
                    Spacer(minLength: 2)
                    Text(muted ? "Sil." : "\(Int((value * 100).rounded()))%")
                        .font(.system(size: 9, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(muted ? Color.red.opacity(0.8) : tint)
                    if let onReset {
                        Button(action: onReset) {
                            Image(systemName: "arrow.uturn.backward").font(.system(size: 8, weight: .bold))
                                .foregroundStyle(Color.white.opacity(0.5))
                        }
                        .buttonStyle(PressableStyle())
                        .help("Repor 100 %")
                    }
                }
                GeometryReader { geo in
                    let w = geo.size.width
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.12))
                        Capsule()
                            .fill(LinearGradient(colors: [tint.opacity(0.7), tint], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(5, w * CGFloat(value)))
                    }
                    .frame(height: dragging || hovering ? 7 : 5)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            dragging = true
                            value = Float(min(1, max(0, g.location.x / max(1, w))))
                        }
                        .onEnded { _ in dragging = false })
                    .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
                }
                .frame(height: 10)
            }
        }
        .frame(height: 30)
    }
}
