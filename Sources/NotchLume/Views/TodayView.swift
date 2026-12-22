import AppKit
import Charts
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
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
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
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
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
            TimelineView(.periodic(from: .now, by: 0.1)) { ctx in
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
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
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


/// Gráfico por horas de um dia: temperatura em cima; chuva (barras) e humidade (linha) em baixo.
private struct HourlyView: View {
    let day: WeatherStore.Day
    let place: String?
    let accent: Color
    let onBack: () -> Void
    @State private var hover: Int?
    private let rain = Color(red: 0.45, green: 0.75, blue: 1)
    private let ticks = [0, 3, 6, 9, 12, 15, 18, 21]

    private var title: String {
        let d = day.date.formatted(.dateTime.weekday(.wide).day().month(.abbreviated).locale(ptPT))
        return d.prefix(1).uppercased() + d.dropFirst() + (place.map { " · \($0)" } ?? "")
    }
    private var nowHour: Int? {
        Calendar.current.isDateInToday(day.date) ? Calendar.current.component(.hour, from: Date()) : nil
    }
    private var shown: WeatherStore.Hour? {
        day.hours.first { $0.hour == (hover ?? nowHour ?? 12) }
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
                if let h = shown {
                    HStack(spacing: 8) {
                        Text(String(format: "%02dh", h.hour)).foregroundStyle(accent)
                        Text("\(Int(h.temperature.rounded()))°").bold()
                        Label("\(h.rainChance)%", systemImage: "umbrella.fill").foregroundStyle(rain)
                        Label("\(h.humidity)%", systemImage: "humidity.fill").foregroundStyle(Color.white.opacity(0.6))
                    }
                    .labelStyle(TightLabelStyle())
                    .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                }
            }
            if day.hours.isEmpty {
                Text("Sem dados por hora para este dia.")
                    .font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.5))
                    .frame(maxWidth: .infinity, minHeight: 90)
            } else {
                temperatureChart.frame(height: 64)
                rainChart.frame(height: 52)
            }
        }
    }

    private func axisLabel(_ t: String) -> some View {
        Text(t).font(.system(size: 9, weight: .medium).monospacedDigit()).foregroundStyle(Color.white.opacity(0.4))
            .padding(.leading, 2)
    }

    private func xAxis(labels: Bool) -> some AxisContent {
        AxisMarks(values: ticks) { v in
            AxisGridLine().foregroundStyle(Color.white.opacity(0.06))
            if labels, let h = v.as(Int.self) {
                AxisValueLabel { Text("\(h)h").font(.system(size: 9)).foregroundStyle(Color.white.opacity(0.4)) }
            }
        }
    }

    private var temperatureChart: some View {
        let lo = (day.hours.map(\.temperature).min() ?? 0).rounded(.down) - 1
        let hi = (day.hours.map(\.temperature).max() ?? 0).rounded(.up) + 1
        return Chart {
            ForEach(day.hours) { h in
                AreaMark(x: .value("Hora", h.hour), yStart: .value("Base", lo), yEnd: .value("°C", h.temperature))
                    .foregroundStyle(LinearGradient(colors: [accent.opacity(0.35), accent.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.catmullRom)
                LineMark(x: .value("Hora", h.hour), y: .value("°C", h.temperature))
                    .foregroundStyle(accent).lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                    .interpolationMethod(.catmullRom)
            }
            if let n = hover ?? nowHour {
                RuleMark(x: .value("Hora", n)).foregroundStyle(Color.white.opacity(0.35))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .chartXScale(domain: 0...23)
        .chartYScale(domain: lo...hi)
        .chartXAxis { xAxis(labels: false) }
        .chartYAxis(.hidden)
        .overlay(alignment: .topLeading) { axisLabel("\(Int(hi))°") }
        .overlay(alignment: .bottomLeading) { axisLabel("\(Int(lo))°") }
        .chartXSelection(value: $hover)
    }

    private var rainChart: some View {
        Chart {
            ForEach(day.hours) { h in
                BarMark(x: .value("Hora", h.hour), y: .value("Chuva", h.rainChance), width: .fixed(7))
                    .foregroundStyle(rain.opacity(0.75)).cornerRadius(2)
                LineMark(x: .value("Hora", h.hour), y: .value("Humidade", h.humidity), series: .value("Série", "Humidade"))
                    .foregroundStyle(Color.white.opacity(0.55)).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .interpolationMethod(.catmullRom)
            }
            if let n = hover ?? nowHour {
                RuleMark(x: .value("Hora", n)).foregroundStyle(Color.white.opacity(0.35))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .chartXScale(domain: 0...23)
        .chartYScale(domain: 0...100)
        .chartXAxis { xAxis(labels: true) }
        .chartYAxis(.hidden)
        .chartXSelection(value: $hover)
    }
}
