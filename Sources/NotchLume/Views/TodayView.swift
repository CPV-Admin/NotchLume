import AppKit
import SwiftUI

private let ptPT = Locale(identifier: "pt_PT")

/// Separador "Hoje": relógio, próximos eventos, bateria (Mac e Bluetooth), volume e brilho.
struct TodayView: View {
    @EnvironmentObject private var vm: NotchViewModel
    @EnvironmentObject private var weather: WeatherStore

    var body: some View {
        Group {
            if vm.showForecast {
                ForecastView(accent: vm.glowColor, onBack: { withAnimation(NotchViewModel.panelSpring) { vm.showForecast = false } })
                    .transition(.opacity)
            } else {
                todayBody.transition(.opacity)
            }
        }
        .foregroundStyle(.white)
        .onChange(of: weather.isReady) { _, ready in if !ready { vm.showForecast = false } }
    }

    private var todayBody: some View {
        HStack(alignment: .top, spacing: 16) {
            ClockColumn()
                .frame(width: 118, alignment: .leading)
            Divider().overlay(Color.white.opacity(0.08))
            EventsColumn()
                .frame(maxWidth: .infinity, alignment: .leading)
            Divider().overlay(Color.white.opacity(0.08))
            StatusColumn()
                .frame(width: 172)
        }
        .foregroundStyle(.white)
    }
}

private struct ClockColumn: View {
    @EnvironmentObject private var vm: NotchViewModel
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        TimelineView(.everyMinute) { context in
            VStack(alignment: .leading, spacing: 2) {
                Text(context.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(ptPT))
                    .font(.system(size: 38, weight: .bold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText())
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                Text(Self.weekday(context.date))
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(vm.glowColor)
                Text(context.date.formatted(.dateTime.day().month(.wide).locale(ptPT)))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.5))
                Spacer(minLength: 0)
                if settings.moduleWeather {
                    WeatherBlock()
                } else {
                    Text(greeting(for: context.date))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.4))
                        .lineLimit(2)
                }
            }
        }
    }

    /// "Quinta-feira" (só a primeira letra em maiúscula, como se escreve em português).
    private static func weekday(_ date: Date) -> String {
        let s = date.formatted(.dateTime.weekday(.wide).locale(ptPT))
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    private func greeting(for date: Date) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 5..<12: return "Bom dia ☀️"
        case 12..<20: return "Boa tarde"
        default: return "Boa noite 🌙"
        }
    }
}

/// Tempo agora: ícone, temperatura, máx./mín., descrição e localidade.
private struct WeatherBlock: View {
    @EnvironmentObject private var weather: WeatherStore
    @EnvironmentObject private var vm: NotchViewModel

    var body: some View {
        if !weather.isReady {
            if weather.access == .unknown && weather.servicesEnabled {
                smallButton("Ver o tempo", symbol: "location.fill") { weather.requestAccess() }
            } else {
                // Sem localização: escolhe-se a cidade nas Definições.
                smallButton("Escolher cidade", symbol: "building.2") { vm.openSettings?() }
            }
        } else {
            if let r = weather.report {
                let colors = WeatherStore.paletteColors(code: r.code, isDay: r.isDay)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Image(systemName: weather.symbol)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(colors.0, colors.1)
                            .font(.system(size: 18))
                        Text("\(Int(r.temperature.rounded()))°")
                            .font(.system(size: 20, weight: .bold, design: .rounded).monospacedDigit())
                        Text("\(Int(r.high.rounded()))° / \(Int(r.low.rounded()))°")
                            .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(Color.white.opacity(0.5))
                            .padding(.top, 4)
                    }
                    Text(weather.summary)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.7))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if let place = r.place {
                            Label(place, systemImage: "location.fill")
                                .labelStyle(TightLabelStyle())
                                .lineLimit(1)
                        }
                        if let rain = r.rainChance, rain >= 20 {
                            Label("\(rain)%", systemImage: "umbrella.fill")
                                .labelStyle(TightLabelStyle())
                                .foregroundStyle(Color(red: 0.45, green: 0.75, blue: 1))
                        }
                    }
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.45))
                }
                .help("Sensação de \(Int(r.feelsLike.rounded()))°\(r.humidity.map { " · humidade \($0)%" } ?? "") · clica para ver 7 dias")
                .contentShape(Rectangle())
                .onTapGesture {
                    weather.refresh()
                    withAnimation(NotchViewModel.panelSpring) { vm.showForecast = true }
                }
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Mostra a previsão dos próximos 7 dias")
            } else if weather.failed {
                Label("Sem dados do tempo", systemImage: "wifi.exclamationmark")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.45))
                    .onTapGesture { weather.refresh(force: true) }
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }

    private func smallButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.white.opacity(0.1)))
                .foregroundStyle(vm.glowColor)
        }
        .buttonStyle(PressableStyle())
    }
}

private struct EventsColumn: View {
    @EnvironmentObject private var vm: NotchViewModel
    @EnvironmentObject private var calendar: CalendarStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: "Próximos eventos", symbol: "calendar")
            switch calendar.access {
            case .unknown:
                prompt(text: "Mostra aqui as próximas reuniões e entra nas videochamadas com um clique.",
                       button: "Ligar o calendário") { calendar.requestAccess() }
            case .denied:
                prompt(text: "Sem acesso ao calendário. Ativa o NotchLume em Privacidade › Calendários.",
                       button: "Abrir Definições") { calendar.openPrivacySettings() }
            case .granted:
                if calendar.events.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Nada marcado até amanhã 🎉")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                        Text("Bom momento para te concentrares.")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.45))
                    }
                    .padding(.top, 4)
                } else {
                    TimelineView(.everyMinute) { context in
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(calendar.events.prefix(3)) { event in
                                EventRow(event: event, now: context.date)
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func prompt(text: String, button: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.55))
                .fixedSize(horizontal: false, vertical: true)
            CapsuleButton(title: button, symbol: "calendar.badge.plus", tint: vm.glowColor, prominent: true, action: action)
        }
    }
}

private struct EventRow: View {
    let event: UpcomingEvent
    let now: Date
    @EnvironmentObject private var calendar: CalendarStore
    @EnvironmentObject private var vm: NotchViewModel
    @State private var hovering = false

    var body: some View {
        let ongoing = event.start <= now && event.end > now
        Button { calendar.open(event) } label: {
            HStack(spacing: 8) {
                Capsule().fill(event.color).frame(width: 3, height: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(event.title)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                    Text(timeText(ongoing: ongoing))
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(ongoing ? AnyShapeStyle(vm.glowColor) : AnyShapeStyle(Color.white.opacity(0.5)))
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if event.url != nil {
                    Image(systemName: "video.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(event.color)
                        .help("Entrar na chamada")
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(hovering ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
        .help(event.location ?? event.title)
    }

    private func timeText(ongoing: Bool) -> String {
        let cal = Calendar.current
        let hm: (Date) -> String = { $0.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(ptPT)) }
        if event.isAllDay {
            return cal.isDateInToday(event.start) || event.start < now ? "Hoje · todo o dia" : "Amanhã · todo o dia"
        }
        if ongoing {
            let left = Int(event.end.timeIntervalSince(now) / 60)
            return "A decorrer · acaba em \(Self.duration(left))"
        }
        let minutes = Int(event.start.timeIntervalSince(now) / 60)
        let range = "\(hm(event.start))–\(hm(event.end))"
        if minutes < 60 { return "Daqui a \(Self.duration(max(1, minutes))) · \(range)" }
        return (cal.isDateInToday(event.start) ? "Hoje " : "Amanhã ") + range
    }

    private static func duration(_ minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60) h \(String(format: "%02d", minutes % 60))" : "\(minutes) min"
    }
}

private struct StatusColumn: View {
    @EnvironmentObject private var vm: NotchViewModel
    @EnvironmentObject private var battery: BatteryMonitor
    @EnvironmentObject private var bluetooth: BluetoothMonitor
    @EnvironmentObject private var audio: AudioOutputManager
    @EnvironmentObject private var brightness: BrightnessController
    @EnvironmentObject private var settings: SettingsStore
    @AppStorage("notchlume.batteryIcons") private var iconsData: Data = Data()

    private var macTint: Color {
        battery.isLowPowerMode || battery.isCharging || battery.isPluggedIn ? battery.tint : vm.glowColor
    }

    /// Acessórios Bluetooth com bateria.
    private var otherBatteries: [OtherBattery] {
        let icons = (try? JSONDecoder().decode([String: String].self, from: iconsData)) ?? [:]
        let list = bluetooth.devices.compactMap { d -> OtherBattery? in
            guard let level = d.level else { return nil }
            return OtherBattery(name: d.name, symbol: icons[d.name] ?? d.symbol, level: level, charging: false)
        }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            let others = otherBatteries
            if !others.isEmpty || battery.hasBattery {
                // Mac, acessórios e telemóvel: sempre em círculos.
                HStack(alignment: .top, spacing: 4) {
                    if battery.hasBattery {
                        BatteryRing(symbol: "laptopcomputer", name: "Mac", level: battery.level,
                                    charging: battery.isCharging, tint: macTint, customizable: false)
                    }
                    ForEach(others.prefix(battery.hasBattery ? 3 : 4)) { b in
                        BatteryRing(symbol: b.symbol, name: b.name, level: b.level, charging: b.charging,
                                    tint: b.level <= 20 ? .orange : vm.glowColor, customizable: true)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            Spacer(minLength: 6)
            // Temporizadores: Pomodoro e cronómetro, compactos.
            if settings.moduleFocus {
                MiniTimers()
                Spacer(minLength: 6)
            }
            if audio.canSetVolume {
                MiniSlider(value: Binding(get: { audio.isMuted ? 0 : audio.volume }, set: { audio.setVolume($0) }),
                           symbol: volumeSymbol, tint: vm.glowColor, help: audio.isMuted ? "Ligar o som" : "Silenciar") {
                    audio.setMuted(!audio.isMuted)
                }
            }
            if brightness.available {
                MiniSlider(value: Binding(get: { brightness.brightness }, set: { brightness.set($0) }),
                           symbol: "sun.max.fill", tint: vm.glowColor, help: "Brilho", tap: nil)
            }
            if brightness.keyboardAvailable {
                MiniSlider(value: Binding(get: { brightness.keyboardBrightness }, set: { brightness.setKeyboard($0) }),
                           symbol: "light.max", tint: vm.glowColor, help: "Brilho do teclado", tap: nil)
            }
        }
    }

    private var volumeSymbol: String {
        if audio.isMuted || audio.volume == 0 { return "speaker.slash.fill" }
        return audio.volume < 0.33 ? "speaker.wave.1.fill" : (audio.volume < 0.66 ? "speaker.wave.2.fill" : "speaker.wave.3.fill")
    }
}

private struct SectionLabel: View {
    let text: String
    let symbol: String

    var body: some View {
        Label(text.uppercased(), systemImage: symbol)
            .font(.system(size: 9, weight: .heavy, design: .rounded))
            .tracking(1.2)
            .foregroundStyle(Color.white.opacity(0.4))
            .labelStyle(TightLabelStyle())
    }
}

private struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.icon; configuration.title }
    }
}

private struct BatteryRow: View {
    let symbol: String
    let name: String
    let level: Int
    let detail: String?
    let tint: Color

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 18)
                .foregroundStyle(Color.white.opacity(0.8))
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(name).font(.system(size: 10, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 2)
                    Text("\(level)%").font(.system(size: 10, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(tint)
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.1))
                        Capsule().fill(tint).frame(width: geo.size.width * CGFloat(min(100, max(0, level))) / 100)
                    }
                }
                .frame(height: 3)
            }
        }
        .help(detail.map { "\(name): \($0)" } ?? name)
    }
}

/// Controlo deslizante compacto com ícone (clicar no ícone faz a ação, ex.: silenciar).
struct MiniSlider: View {
    @Binding var value: Float
    let symbol: String
    let tint: Color
    var help: String = ""
    var tap: (() -> Void)?
    @State private var dragging = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 7) {
            Button { tap?() } label: {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 18, height: 16)
                    .foregroundStyle(Color.white.opacity(0.8))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(PressableStyle())
            .disabled(tap == nil)
            .help(help)

            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule()
                        .fill(LinearGradient(colors: [tint.opacity(0.7), tint], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(6, w * CGFloat(value)))
                        .shadow(color: tint.opacity(dragging ? 0.6 : 0.25), radius: dragging ? 6 : 2)
                }
                .frame(height: dragging || hovering ? 8 : 6)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        dragging = true
                        value = Float(min(1, max(0, g.location.x / max(1, w))))
                    }
                    .onEnded { _ in dragging = false })
            }
            .frame(height: 16)
            .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: dragging)
        }
    }
}


/// Pomodoro e cronómetro numa linha cada, para o separador Hoje.
private struct MiniTimers: View {
    @EnvironmentObject private var vm: NotchViewModel
    @EnvironmentObject private var focus: FocusTimer
    @EnvironmentObject private var stopwatch: Stopwatch

    var body: some View {
        VStack(spacing: 5) {
            // Parados não há nada para atualizar: carregar em «Começar» acerta o ritmo.
            TimelineView(.periodic(from: .now, by: focus.isRunning ? 0.5 : 3600)) { _ in
                row(icon: AnyView(
                        ZStack {
                            Circle().stroke(Color.white.opacity(0.15), lineWidth: 2)
                            Circle().trim(from: 0, to: focus.progress)
                                .stroke(vm.glowColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }.frame(width: 14, height: 14)),
                    label: focus.phase.label,
                    time: Stopwatch.format(focus.remaining, hundredths: false),
                    running: focus.isRunning,
                    toggle: { focus.toggle() }, reset: { focus.reset() })
            }
            TimelineView(.periodic(from: .now, by: stopwatch.isRunning ? 0.2 : 3600)) { ctx in
                row(icon: AnyView(Image(systemName: "stopwatch").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(stopwatch.isRunning ? vm.glowColor : Color.white.opacity(0.6))),
                    label: "Cronómetro",
                    time: Stopwatch.format(stopwatch.elapsed(at: ctx.date), hundredths: false),
                    running: stopwatch.isRunning,
                    toggle: { stopwatch.toggle() }, reset: { stopwatch.reset() })
            }
        }
    }

    private func row(icon: AnyView, label: String, time: String, running: Bool,
                     toggle: @escaping () -> Void, reset: @escaping () -> Void) -> some View {
        HStack(spacing: 5) {
            icon.frame(width: 16)
            Text(label).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.white.opacity(0.7))
                .lineLimit(1).minimumScaleFactor(0.75)
                .layoutPriority(1)
            Spacer(minLength: 2)
            Text(time)
                .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(running ? vm.glowColor : .white)
            GlyphButton(symbol: running ? "pause.fill" : "play.fill", size: 8, tint: vm.glowColor,
                        help: running ? "Pausa" : "Começar", action: toggle)
            GlyphButton(symbol: "arrow.counterclockwise", size: 8, help: "Repor", action: reset)
        }
    }
}


private struct OtherBattery: Identifiable {
    let name: String
    let symbol: String
    let level: Int
    let charging: Bool
    var id: String { name }
}

/// Bateria em círculo, com o ícone ao meio; o ícone muda-se com o botão direito (exceto no Mac).
private struct BatteryRing: View {
    let symbol: String
    let name: String
    let level: Int
    let charging: Bool
    let tint: Color
    let customizable: Bool
    @AppStorage("notchlume.batteryIcons") private var iconsData: Data = Data()

    static let choices: [(String, String)] = [
        ("Telemóvel", "iphone.gen3"), ("Tablet", "ipad"), ("Auscultadores", "headphones"),
        ("AirPods", "airpodspro"), ("Auriculares", "earbuds"), ("Rato", "computermouse.fill"),
        ("Teclado", "keyboard.fill"), ("Comando", "gamecontroller.fill"), ("Coluna", "hifispeaker.fill"),
        ("Relógio", "applewatch"), ("Caneta", "applepencil"), ("Trackpad", "rectangle.and.hand.point.up.left.fill"),
    ]

    var body: some View {
        VStack(spacing: 1) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.12), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: CGFloat(level) / 100)
                    .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                if charging {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 7, weight: .heavy))
                        .foregroundStyle(.black)
                        .padding(2)
                        .background(Circle().fill(tint))
                        .offset(x: 10, y: -10)
                }
            }
            .frame(width: 26, height: 26)
            Text("\(level)%")
                .font(.system(size: 10, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(level <= 20 ? .orange : .white)
            Text(name)
                .font(.system(size: 8, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.5))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(maxWidth: .infinity)
        .help(customizable ? "\(name) — botão direito para mudar o ícone" : name)
        .contextMenu {
            if customizable {
                ForEach(Self.choices, id: \.1) { c in
                    Button { setIcon(c.1) } label: { Label(c.0, systemImage: c.1) }
                }
                Divider()
                Button("Ícone automático") { setIcon(nil) }
            }
        }
    }

    private func setIcon(_ s: String?) {
        var icons = (try? JSONDecoder().decode([String: String].self, from: iconsData)) ?? [:]
        icons[name] = s
        iconsData = (try? JSONEncoder().encode(icons)) ?? Data()
    }
}


/// Previsão de 7 dias: ícone, máx./mín., probabilidade de chuva e humidade.
private struct ForecastView: View {
    @EnvironmentObject private var weather: WeatherStore
    let accent: Color
    let onBack: () -> Void
    @State private var selected: Date?
    private let rain = Color(red: 0.45, green: 0.75, blue: 1)

    var body: some View {
        if let day = weather.days.first(where: { $0.id == selected }) {
            HourlyView(day: day, place: weather.report?.place, accent: accent,
                       onBack: { withAnimation(NotchViewModel.panelSpring) { selected = nil } })
                .transition(.opacity)
        } else {
            week
        }
    }

    private var week: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button(action: onBack) {
                    Label("Voltar", systemImage: "chevron.left")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Capsule().fill(Color.white.opacity(0.1)))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                Text("Próximos 7 dias" + (weather.report?.place.map { " · \($0)" } ?? ""))
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.75))
                    .lineLimit(1)
                Spacer()
                if let h = weather.report?.humidity {
                    Label("Agora \(h)%", systemImage: "humidity.fill")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.5))
                }
            }
            if weather.days.isEmpty {
                Text("A carregar a previsão…")
                    .font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.5))
                    .frame(maxWidth: .infinity, minHeight: 90)
            } else {
                HStack(spacing: 6) {
                    ForEach(Array(weather.days.prefix(7).enumerated()), id: \.element.id) { i, d in
                        Button { withAnimation(NotchViewModel.panelSpring) { selected = d.id } } label: { column(d, today: i == 0) }
                            .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func column(_ d: WeatherStore.Day, today: Bool) -> some View {
        let colors = WeatherStore.paletteColors(code: d.code, isDay: true)
        return VStack(spacing: 4) {
            Text(today ? "Hoje" : Self.weekday(d.date))
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(today ? accent : Color.white.opacity(0.7))
            Image(systemName: WeatherStore.symbol(code: d.code, isDay: true))
                .symbolRenderingMode(.palette)
                .foregroundStyle(colors.0, colors.1)
                .font(.system(size: 20))
                .frame(height: 24)
            Text("\(Int(d.high.rounded()))°")
                .font(.system(size: 14, weight: .bold, design: .rounded).monospacedDigit())
            Text("\(Int(d.low.rounded()))°")
                .font(.system(size: 11, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(Color.white.opacity(0.5))
            Label("\(d.rainChance ?? 0)%", systemImage: "umbrella.fill")
                .labelStyle(TightLabelStyle())
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle((d.rainChance ?? 0) >= 20 ? rain : Color.white.opacity(0.4))
            Label("\(d.humidity ?? 0)%", systemImage: "humidity.fill")
                .labelStyle(TightLabelStyle())
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(Color.white.opacity(0.5))
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(today ? 0.1 : 0.05)))
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .ignore)
        .accessibilityHint("Mostra o gráfico por horas")
        .accessibilityLabel("\(today ? "Hoje" : Self.weekday(d.date)), \(WeatherStore.summary(code: d.code)), máxima \(Int(d.high.rounded())) graus, mínima \(Int(d.low.rounded())), chuva \(d.rainChance ?? 0) por cento, humidade \(d.humidity ?? 0) por cento")
    }

    private static func weekday(_ date: Date) -> String {
        let s = date.formatted(.dateTime.weekday(.abbreviated).locale(ptPT))
        return s.prefix(1).uppercased() + s.dropFirst().replacingOccurrences(of: ".", with: "")
    }
}


/// Por horas, como no Google: hora, estado do tempo, gráfico de pontos da temperatura, chuva e humidade.
private struct HourlyView: View {
    let day: WeatherStore.Day
    let place: String?
    let accent: Color
    let onBack: () -> Void
    private let rain = Color(red: 0.45, green: 0.75, blue: 1)
    private let colW: CGFloat = 46
    private let chartH: CGFloat = 50

    private var title: String {
        let d = day.date.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(ptPT))
        return d.prefix(1).uppercased() + d.dropFirst() + (place.map { " · \($0)" } ?? "")
    }
    private var nowHour: Int? {
        Calendar.current.isDateInToday(day.date) ? Calendar.current.component(.hour, from: Date()) : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button(action: onBack) {
                    Label("Voltar", systemImage: "chevron.left")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Capsule().fill(Color.white.opacity(0.1)))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                Text(title)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.75)).lineLimit(1)
                Spacer()
                Text("↔ desliza para ver as 24 h")
                    .font(.system(size: 9, weight: .medium)).foregroundStyle(Color.white.opacity(0.35))
            }
            if day.hours.isEmpty {
                Text("Sem dados por hora para este dia.")
                    .font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.5))
                    .frame(maxWidth: .infinity, minHeight: 90)
            } else {
                HStack(alignment: .top, spacing: 0) {
                    legend
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            VStack(spacing: 2) {
                                HStack(spacing: 0) { ForEach(day.hours) { hourHeader($0) } }
                                HStack(spacing: 0) { ForEach(day.hours) { icon($0) } }
                                TemperatureDots(hours: day.hours, colW: colW, accent: accent, nowHour: nowHour)
                                    .frame(width: colW * CGFloat(day.hours.count), height: chartH)
                                HStack(spacing: 0) { ForEach(day.hours) { value("\($0.rainChance)%", rain, $0.rainChance >= 20, $0.id) } }
                                HStack(spacing: 0) { ForEach(day.hours) { value("\($0.humidity)%", Color.white.opacity(0.6), false, $0.id) } }
                            }
                        }
                        .onAppear {
                            if let n = nowHour, n > 1 { proxy.scrollTo(n - 1, anchor: .leading) }
                        }
                    }
                }
            }
        }
    }

    /// Coluna fixa à esquerda: o que cada linha significa.
    private var legend: some View {
        VStack(spacing: 2) {
            Color.clear.frame(height: 16)
            Color.clear.frame(height: 22)
            VStack { Image(systemName: "thermometer.medium") }
                .frame(height: chartH)
            Image(systemName: "umbrella.fill").foregroundStyle(rain).frame(height: 14)
            Image(systemName: "humidity.fill").foregroundStyle(Color.white.opacity(0.6)).frame(height: 14)
        }
        .font(.system(size: 10))
        .foregroundStyle(Color.white.opacity(0.5))
        .frame(width: 22)
    }

    private func hourHeader(_ h: WeatherStore.Hour) -> some View {
        let now = h.hour == nowHour
        return Text(now ? "Agora" : String(format: "%02dh", h.hour))
            .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
            .foregroundStyle(now ? accent : Color.white.opacity(0.85))
            .frame(width: colW, height: 16)
            .id(h.hour)
    }

    private func icon(_ h: WeatherStore.Hour) -> some View {
        let c = WeatherStore.paletteColors(code: h.code, isDay: h.isDay)
        return Image(systemName: WeatherStore.symbol(code: h.code, isDay: h.isDay))
            .symbolRenderingMode(.palette).foregroundStyle(c.0, c.1)
            .font(.system(size: 16))
            .frame(width: colW, height: 22)
            .help(WeatherStore.summary(code: h.code))
    }

    private func value(_ t: String, _ color: Color, _ strong: Bool, _ id: Int) -> some View {
        Text(t).font(.system(size: 10, weight: strong ? .bold : .medium).monospacedDigit())
            .foregroundStyle(strong ? color : color.opacity(color == rain ? 0.45 : 1))
            .frame(width: colW, height: 14)
    }
}

/// Linha com um ponto por hora e a temperatura escrita por cima de cada ponto.
private struct TemperatureDots: View {
    let hours: [WeatherStore.Hour]
    let colW: CGFloat
    let accent: Color
    let nowHour: Int?

    var body: some View {
        Canvas { ctx, size in
            let temps = hours.map(\.temperature)
            guard let lo = temps.min(), let hi = temps.max() else { return }
            let span = max(hi - lo, 1)
            let top: CGFloat = 16, bottom: CGFloat = 6
            func point(_ i: Int) -> CGPoint {
                CGPoint(x: (CGFloat(i) + 0.5) * colW,
                        y: top + (size.height - top - bottom) * CGFloat(1 - (temps[i] - lo) / span))
            }
            var line = Path()
            for i in hours.indices { i == 0 ? line.move(to: point(i)) : line.addLine(to: point(i)) }
            ctx.stroke(line, with: .color(accent.opacity(0.7)), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            for i in hours.indices {
                let p = point(i)
                let now = hours[i].hour == nowHour
                let r: CGFloat = now ? 4 : 2.8
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                         with: .color(now ? .white : accent))
                ctx.draw(Text("\(Int(temps[i].rounded()))°")
                            .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(Color.white.opacity(now ? 1 : 0.85)),
                         at: CGPoint(x: p.x, y: p.y - 9))
            }
        }
    }
}
