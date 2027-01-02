import AppKit
import SwiftUI

// Blocos visuais das Definições: o mesmo desenho no notch e na janela de reserva.
// Fundo preto, separadores discretos, interruptores nativos e a cor de destaque da app.

private struct SettingsAccentKey: EnvironmentKey {
    static let defaultValue = Color(red: 0.55, green: 0.48, blue: 1)
}

private struct OpenFacePanelKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    /// Abre o painel do FaceNotch no notch (vazio na janela de reserva).
    var openFacePanel: (() -> Void)? {
        get { self[OpenFacePanelKey.self] }
        set { self[OpenFacePanelKey.self] = newValue }
    }

    /// Cor de destaque das Definições (a do notch, que acompanha a capa da música).
    var settingsAccent: Color {
        get { self[SettingsAccentKey.self] }
        set { self[SettingsAccentKey.self] = newValue }
    }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, appearance, modules, ring, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: return "Geral"
        case .appearance: return "Aparência"
        case .modules: return "Módulos"
        case .ring: return "Anel"
        case .about: return "Sobre"
        }
    }
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "paintpalette"
        case .modules: return "square.grid.2x2"
        case .ring: return "circle.grid.cross"
        case .about: return "info.circle"
        }
    }
}

/// Grupo de linhas com título pequeno e separadores finos entre elas.
struct SGroup<Content: View>: View {
    let title: String?
    @ViewBuilder var content: () -> Content

    init(_ title: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title {
                Text(title.uppercased())
                    .font(.system(size: 9.5, weight: .heavy, design: .rounded))
                    .tracking(1.2)
                    .foregroundStyle(Color.white.opacity(0.4))
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0) { content() }
                // Cada linha desenha o separador no topo; isto esconde o da primeira.
                .mask(Rectangle().padding(.top, 1))
        }
    }
}

/// Uma linha: ícone opcional, título e o controlo à direita.
struct SRow<Trailing: View>: View {
    let title: String
    var symbol: String? = nil
    var subtitle: String? = nil
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.settingsAccent) private var accent
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        HStack(spacing: 10) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 18)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.white.opacity(0.45))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.vertical, 7)
        .frame(minHeight: 38)
        .opacity(enabled ? 1 : 0.4)
        .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1) }
        .accessibilityElement(children: .contain)
    }
}

struct SToggle: View {
    let title: String
    var symbol: String? = nil
    var subtitle: String? = nil
    @Binding var isOn: Bool
    @Environment(\.settingsAccent) private var accent
    @Environment(\.isEnabled) private var enabled

    init(_ title: String, symbol: String? = nil, subtitle: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.symbol = symbol
        self.subtitle = subtitle
        self._isOn = isOn
    }

    var body: some View {
        SRow(title: title, symbol: symbol, subtitle: subtitle) {
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(AccentSwitchStyle())
        }
        .contentShape(Rectangle())
        .onTapGesture { if enabled { isOn.toggle() } }
    }
}

struct SSlider: View {
    let title: String
    var symbol: String? = nil
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: (Double) -> String

    var body: some View {
        SRow(title: title, symbol: symbol) {
            HStack(spacing: 8) {
                AccentSlider(value: $value, range: range)
                    .frame(width: 150)
                    .accessibilityLabel(title)
                    .accessibilityValue(format(value))
                Text(format(value))
                    .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.6))
                    .frame(width: 50, alignment: .trailing)
            }
        }
    }
}

/// Interruptor com a cor de destaque. Desenhado à mão porque o interruptor do sistema fica
/// cinzento quando o painel do notch não é a janela ativa.
struct AccentSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        SwitchBody(isOn: configuration.$isOn)
            .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }

    private struct SwitchBody: View {
        @Binding var isOn: Bool
        @Environment(\.settingsAccent) private var accent
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(isOn ? accent : Color.white.opacity(0.2))
                    .frame(width: 34, height: 20)
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
                    .frame(width: 16, height: 16)
                    .padding(2)
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.75), value: isOn)
            .contentShape(Capsule())
            .onTapGesture { if enabled { isOn.toggle() } }
        }
    }
}

/// Cursor com a cor de destaque (também desenhado à mão, pelo mesmo motivo).
struct AccentSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    @Environment(\.settingsAccent) private var accent
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        GeometryReader { g in
            let knob: CGFloat = 14
            let span = max(1, g.size.width - knob)
            let fraction = CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.16)).frame(height: 4)
                Capsule().fill(accent).frame(width: knob / 2 + span * fraction, height: 4)
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    .frame(width: knob, height: knob)
                    .offset(x: span * fraction)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard enabled else { return }
                let f = min(1, max(0, (drag.location.x - knob / 2) / span))
                value = range.lowerBound + Double(f) * (range.upperBound - range.lowerBound)
            })
        }
        .frame(height: 22)
        .accessibilityElement()
        .accessibilityAdjustableAction { direction in
            let step = (range.upperBound - range.lowerBound) / 20
            switch direction {
            case .increment: value = min(range.upperBound, value + step)
            case .decrement: value = max(range.lowerBound, value - step)
            @unknown default: break
            }
        }
    }
}

struct SStepper: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let unit: String
    var symbol: String? = nil

    var body: some View {
        SRow(title: title, symbol: symbol) {
            HStack(spacing: 8) {
                Text("\(Int(value)) \(unit)")
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.75))
                Stepper(title, value: $value, in: range, step: step)
                    .labelsHidden()
                    .controlSize(.small)
            }
        }
    }
}

/// Botão em cápsula (a cor de destaque quando é a ação principal).
struct SButton: View {
    let title: String
    var symbol: String? = nil
    var prominent = false
    var destructive = false
    let action: () -> Void
    @Environment(\.settingsAccent) private var accent

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 10.5, weight: .bold)) }
                Text(title).font(.system(size: 11.5, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(destructive ? Color(red: 1, green: 0.45, blue: 0.45) : (prominent ? Color.black : Color.white.opacity(0.9)))
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background(Capsule().fill(prominent && !destructive ? AnyShapeStyle(accent) : AnyShapeStyle(Color.white.opacity(0.1))))
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
    }
}

/// Nota explicativa pequena por baixo de um grupo.
struct SNote: View {
    let text: String
    var warning = false

    init(_ text: String, warning: Bool = false) {
        self.text = text
        self.warning = warning
    }

    var body: some View {
        Text(text)
            .font(.system(size: 10.5))
            .foregroundStyle(warning ? Color.orange : Color.white.opacity(0.45))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 5)
    }
}

/// Seletor de separadores em cápsula, com o destaque a deslizar entre eles.
protocol SettingsTabItem: CaseIterable, Hashable, Identifiable where AllCases: RandomAccessCollection {
    var title: String { get }
    var symbol: String { get }
}
extension SettingsTab: SettingsTabItem {}

struct SettingsTabBar<Tab: SettingsTabItem>: View {
    @Binding var selection: Tab
    @Environment(\.settingsAccent) private var accent
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(Tab.allCases.enumerated()), id: \.element) { index, tab in
                let on = selection == tab
                Button {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) { selection = tab }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tab.symbol).font(.system(size: 10.5, weight: .semibold))
                        Text(tab.title).font(.system(size: 12, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(on ? accent : Color.white.opacity(0.7))
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background {
                        if on {
                            Capsule().fill(Color.white.opacity(0.14)).matchedGeometryEffect(id: "pill", in: pill)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(on ? [.isSelected, .isButton] : .isButton)
            }
        }
        .padding(3)
        .background(Capsule().fill(Color.white.opacity(0.06)).overlay(Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 1)))
        .fixedSize()
    }
}
