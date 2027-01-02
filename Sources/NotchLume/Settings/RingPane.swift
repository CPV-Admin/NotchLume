import AppKit
import NotchLumeRing
import SwiftUI
import UniformTypeIdentifiers

/// Recolher os ícones da barra de menus (separador Aparência).
struct MenuBarGroup: View {
    @ObservedObject private var hider = MenuBarHider.shared

    var body: some View {
        SGroup("Ícones da barra de menus") {
            SToggle("Recolher os ícones atrás de uma seta", symbol: "menubar.rectangle",
                    subtitle: MenuBarHider.isSupported ? "Clica na seta da barra para os recolher. Com o botão direito tens mais opções."
                                                       : "Precisa do macOS 27.",
                    isOn: $hider.enabled)
                .disabled(!MenuBarHider.isSupported)
            if let problem = hider.problem { SNote(problem, warning: true) }
            if hider.enabled, MenuBarHider.isSupported {
                SRow(title: hider.isCollapsed ? "Ícones recolhidos" : "Ícones à vista", symbol: hider.isCollapsed ? "eye.slash" : "eye") {
                    SButton(title: hider.isCollapsed ? "Mostrar" : "Recolher") { hider.toggle() }
                }
                SToggle("Abrir as apps num menu flutuante", symbol: "square.grid.3x1.below.line.grid.1x2",
                        subtitle: hider.usesDrawer ? "A seta mostra só as apps abertas. Clica numa para abrir o menu dela." : "A seta volta a mostrar os ícones na barra.",
                        isOn: $hider.usesDrawer)
                SToggle("Recolher também os do macOS", symbol: "wifi", subtitle: "Wi-Fi, bateria, relógio e Centro de Controlo.", isOn: $hider.hideSystem)
                SToggle("Voltar a recolher sozinho", symbol: "timer", isOn: $hider.autoCollapse)
                ForEach(hider.apps) { app in
                    SToggle("Manter à vista: \(app.name)", symbol: "pin",
                            subtitle: app.canStay ? nil : "O macOS só deixa com apps que estejam na pasta Aplicações do Mac.",
                            isOn: Binding(get: { app.canStay && hider.kept.contains(app.id) }, set: { hider.setKept(app.id, $0) }))
                        .disabled(!app.canStay)
                }
                SNote("Se o NotchLume fechar, os ícones voltam todos. Enquanto estão recolhidos, o macOS também não mostra o nome da app que usa o microfone ou a câmara (o ponto colorido continua a aparecer).")
            }
        }
        .onAppear { if hider.enabled { hider.refreshApps() } }
        .onChange(of: hider.enabled) { _, on in if on { hider.refreshApps() } }
    }
}

/// Separador «Anel»: gatilhos, formatos automáticos e as ações de cada anel.
struct RingPane: View {
    @ObservedObject private var store = RingStore.shared
    @State private var kind: RingKind = .image

    private static let macPanes: [(String, String)] = [
        ("Geral", "x-apple.systempreferences:com.apple.systempreferences.GeneralSettings"),
        ("Som", "x-apple.systempreferences:com.apple.Sound-Settings.extension"),
        ("Ecrãs", "x-apple.systempreferences:com.apple.Displays-Settings.extension"),
        ("Bluetooth", "x-apple.systempreferences:com.apple.BluetoothSettings"),
        ("Wi-Fi", "x-apple.systempreferences:com.apple.wifi-settings-extension"),
        ("Bateria", "x-apple.systempreferences:com.apple.Battery-Settings.extension"),
        ("Privacidade", "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SGroup("Anel de ferramentas") {
                SToggle("Anel ao arrastar ficheiros", symbol: "circle.grid.cross",
                        subtitle: "Arrasta um ficheiro, carrega em \(store.trigger.label) e larga numa fatia.", isOn: $store.enabled)
                if store.enabled {
                    SRow(title: "Tecla", symbol: "keyboard") {
                        Picker("Tecla", selection: $store.trigger) { ForEach(RingTrigger.allCases) { Text($0.label).tag($0) } }
                            .labelsHidden().pickerStyle(.menu).controlSize(.small).fixedSize()
                    }
                    SToggle("Anel sem ficheiro: segurar ⌥⌘", symbol: "command", subtitle: "Leva o rato à fatia e larga as teclas.", isOn: $store.starter)
                    SToggle("Pôr o resultado na prateleira", symbol: "tray.full", subtitle: "Fica sempre ao lado do original, que nunca é alterado.", isOn: $store.toShelf)
                }
            }
            if store.enabled {
                SGroup("Conversão automática") {
                    ForEach([RingKind.image, .video, .audio, .pdf, .document]) { k in
                        SRow(title: k.title, symbol: k.symbol) {
                            Picker(k.title, selection: Binding(
                                get: { store.layout.preferredFormat(k) ?? "" },
                                set: { store.layout.preferred[k.rawValue] = $0 })) {
                                ForEach(k.formats, id: \.self) { Text($0.uppercased()).tag($0) }
                            }
                            .labelsHidden().pickerStyle(.menu).controlSize(.small).fixedSize()
                        }
                    }
                    SNote("Larga em «Converter» e vai logo para este formato. Se parares um instante em cima, aparecem os outros.")
                }
                actions
            }
        }
    }

    private var actions: some View {
        SGroup("Ações do anel") {
            SRow(title: "Anel", symbol: "slider.horizontal.3") {
                Picker("Anel", selection: $kind) { ForEach(RingKind.allCases) { Text($0.title).tag($0) } }
                    .labelsHidden().pickerStyle(.menu).controlSize(.small).fixedSize()
            }
            let list = store.actions(kind)
            ForEach(list) { action in
                RingActionRow(kind: kind, action: action, isFirst: action.id == list.first?.id, isLast: action.id == list.last?.id)
            }
            HStack(spacing: 8) {
                Menu {
                    ForEach(RingCatalog.templates.filter { $0.kinds.contains(kind) }, id: \.type) { t in
                        if t.type == "macSettings" {
                            Menu(t.title) {
                                ForEach(Self.macPanes, id: \.1) { pane in Button(pane.0) { store.add(kind, t.type, value: pane.1, title: pane.0) } }
                            }
                        } else if t.type == "convert", kind != .files {
                            Menu(t.title) {
                                Button("Automático") { store.add(kind, t.type) }
                                ForEach(kind.formats, id: \.self) { f in Button(f.uppercased()) { store.add(kind, t.type, value: f) } }
                            }
                        } else {
                            Button(t.title) { t.type == "openApp" ? chooseApp() : store.add(kind, t.type, value: t.type == "resize" ? "1920" : "") }
                        }
                    }
                } label: {
                    Label("Acrescentar ação", systemImage: "plus")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(list.count >= RingLayout.maxActions)
                Spacer()
                SButton(title: "Repor", symbol: "arrow.counterclockwise") { store.layout.rings[kind.rawValue] = RingLayout.standard.actions(kind) }
            }
            .padding(.vertical, 8)
            if list.count >= RingLayout.maxActions { SNote("Cabem \(RingLayout.maxActions) ações em cada anel.") }
        }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = "Escolher"
        let target = kind
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { reply in
            guard reply == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated {
                RingStore.shared.add(target, "openApp", value: url.path, title: url.deletingPathExtension().lastPathComponent)
            }
        }
    }
}

private struct RingActionRow: View {
    let kind: RingKind
    let action: RingAction
    let isFirst: Bool
    let isLast: Bool
    @ObservedObject private var store = RingStore.shared
    @Environment(\.settingsAccent) private var accent

    private var prompt: String? {
        action.type == "openApp" ? nil : RingCatalog.templates.first { $0.type == action.type }?.prompt
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: action.symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(accent).frame(width: 18)
            field("Nome", \.title).frame(maxWidth: prompt == nil ? 220 : 130)
            if let prompt { field(prompt, \.value) }
            Spacer(minLength: 4)
            button("chevron.up", "Subir") { store.move(kind, action.id, by: -1) }.disabled(isFirst).opacity(isFirst ? 0.3 : 1)
            button("chevron.down", "Descer") { store.move(kind, action.id, by: 1) }.disabled(isLast).opacity(isLast ? 0.3 : 1)
            button("xmark", "Tirar do anel") { store.edit(kind) { $0.removeAll { $0.id == action.id } } }
        }
        .padding(.vertical, 5)
        .frame(minHeight: 34)
        .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1) }
    }

    private func field(_ name: String, _ path: WritableKeyPath<RingAction, String>) -> some View {
        TextField(name, text: Binding(get: { action[keyPath: path] }, set: { text in
            var copy = action
            copy[keyPath: path] = text
            store.update(kind, copy)
        }))
        .textFieldStyle(.plain)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.07)))
        .accessibilityLabel("\(name) de \(action.title)")
    }

    private func button(_ symbol: String, _ help: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: symbol).font(.system(size: 9.5, weight: .bold)).foregroundStyle(Color.white.opacity(0.7))
                .frame(width: 22, height: 22).background(Circle().fill(Color.white.opacity(0.08))).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel("\(help): \(action.title)")
    }
}
