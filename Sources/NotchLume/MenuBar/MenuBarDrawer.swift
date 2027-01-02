import AppKit
import SwiftUI

/// Um ícone no menu flutuante.
struct DrawerItem: Identifiable {
    let id: String
    let name: String
    let image: NSImage
    let icon: BarIcon
}

@MainActor
final class DrawerState: ObservableObject {
    @Published var items: [DrawerItem] = []
    @Published var visible = false
    /// À espera da app em que se clicou.
    @Published var busy: String?
}

/// Menu flutuante com as apps abertas que têm ícone na barra de menus.
@MainActor
final class MenuBarDrawer {
    let state = DrawerState()
    private var panel: DrawerPanel?
    private var monitor: Any?
    private var place: ((Int) -> NSRect)?
    private var closedAt: TimeInterval = 0
    private(set) var isOpen = false

    var onChoose: ((DrawerItem) -> Void)?
    var onShowAll: (() -> Void)?
    var onSettings: (() -> Void)?

    /// `true` se fechou agora mesmo: o clique na seta que o fechou não o deve voltar a abrir.
    var justClosed: Bool { ProcessInfo.processInfo.systemUptime - closedAt < 0.3 }

    func open(_ items: [DrawerItem], at mouse: NSPoint) {
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
        state.items = items
        state.busy = nil
        let p = panel ?? makePanel()
        panel = p
        place = { count in Self.frame(count, mouse, screen) }
        p.setFrame(Self.frame(items.count, mouse, screen), display: true)
        isOpen = true
        p.orderFrontRegardless()
        p.makeKey()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.78)) { state.visible = true }
        if monitor == nil {
            monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            }
        }
    }

    private static func frame(_ count: Int, _ mouse: NSPoint, _ screen: NSScreen) -> NSRect {
        let size = DrawerView.size(count)
        let f = screen.frame, bar = max(24, f.maxY - screen.visibleFrame.maxY)
        // Aberto pela seta fica debaixo da barra; aberto pelo anel, junto ao rato.
        let top = f.maxY - mouse.y < bar + 12 ? f.maxY - bar - 2 : mouse.y + 30
        let x = min(max(mouse.x - size.width / 2, f.minX + 4), f.maxX - size.width - 4)
        let y = min(max(top - size.height, f.minY + 4), f.maxY - size.height)
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// Troca as apps com o menu aberto, se mudaram.
    func update(_ items: [DrawerItem]) {
        guard isOpen, state.busy == nil, items.map(\.id) != state.items.map(\.id) else { return }
        state.items = items
        if let place { panel?.setFrame(place(items.count), display: true) }
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        closedAt = ProcessInfo.processInfo.systemUptime
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        withAnimation(.easeOut(duration: 0.13)) { state.visible = false }
        let p = panel
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in if self?.isOpen == false { p?.orderOut(nil) } }
    }

    private func makePanel() -> DrawerPanel {
        let p = DrawerPanel()
        p.onEscape = { [weak self] in self?.close() }
        let host = NotchHostingView(rootView: DrawerView(state: state, settings: .shared,
                                                         choose: { [weak self] in self?.onChoose?($0) },
                                                         showAll: { [weak self] in self?.onShowAll?() },
                                                         openSettings: { [weak self] in self?.onSettings?() }))
        host.sizingOptions = []
        p.contentView = host
        return p
    }

    // MARK: Menu da app

    /// Mostra o menu da app debaixo do rato. Só volta quando o menu fecha; devolve a linha escolhida.
    func pick(_ lines: [BarMenuLine]) -> BarMenuLine? {
        let target = MenuTarget()
        let menu = Self.build(lines, target)
        let mouse = NSEvent.mouseLocation
        menu.popUp(positioning: nil, at: NSPoint(x: mouse.x - 12, y: mouse.y - 10), in: nil)
        return target.chosen
    }

    static func build(_ lines: [BarMenuLine], _ target: MenuTarget) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for line in lines {
            if line.title.isEmpty { menu.addItem(.separator()); continue }
            let i = NSMenuItem(title: line.title, action: #selector(MenuTarget.choose(_:)), keyEquivalent: "")
            i.target = target
            i.isEnabled = line.enabled
            i.state = line.checked ? .on : .off
            i.representedObject = line
            if !line.children.isEmpty { i.submenu = build(line.children, target) }
            menu.addItem(i)
        }
        return menu
    }
}

final class MenuTarget: NSObject {
    var chosen: BarMenuLine?
    @objc func choose(_ item: NSMenuItem) { chosen = item.representedObject as? BarMenuLine }
}

private final class DrawerPanel: NSPanel {
    var onEscape: (() -> Void)?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // Por cima do notch e da barra preta, mas por baixo dos menus.
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

struct DrawerView: View {
    @ObservedObject var state: DrawerState
    @ObservedObject var settings: SettingsStore
    let choose: (DrawerItem) -> Void
    let showAll: () -> Void
    let openSettings: () -> Void

    private static let tile = CGSize(width: 76, height: 78)
    private static let margin: CGFloat = 22

    static func columns(_ count: Int) -> Int {
        // Até 5 numa linha; depois reparte para as linhas ficarem parecidas.
        count <= 5 ? max(1, count) : min(6, Int((Double(count) / (count <= 12 ? 2 : 3)).rounded(.up)))
    }

    static func size(_ count: Int) -> CGSize {
        let c = columns(count), rows = max(1, Int((Double(count) / Double(c)).rounded(.up)))
        return CGSize(width: CGFloat(max(3, c)) * tile.width + 20 + margin * 2, height: CGFloat(min(rows, 5)) * tile.height + 58 + margin * 2)
    }

    var body: some View {
        VStack(spacing: 0) {
            if state.items.isEmpty {
                Text("Nenhuma app aberta tem ícone na barra.")
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .frame(maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.tile.width), spacing: 0), count: Self.columns(state.items.count)), spacing: 0) {
                        ForEach(state.items) { item in
                            DrawerTile(item: item, busy: state.busy == item.id, accent: settings.accentColor) { choose(item) }
                                .frame(width: Self.tile.width, height: Self.tile.height)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            Rectangle().fill(Color.white.opacity(0.09)).frame(height: 1).padding(.horizontal, 6)
            HStack {
                footer("Mostrar na barra", "menubar.rectangle", showAll)
                Spacer()
                footer(nil, "gearshape.fill", openSettings).help("Definições").accessibilityLabel("Definições")
            }
            .frame(height: 36)
            .padding(.horizontal, 6)
        }
        .padding(.horizontal, 10)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .background {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color.black.opacity(0.94))
                .overlay {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(LinearGradient(colors: [settings.accentColor.opacity(0.22), .clear], startPoint: .top, endPoint: .center))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(LinearGradient(colors: [settings.accentColor.opacity(0.55), .white.opacity(0.1)], startPoint: .top, endPoint: .bottom), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.5), radius: 12, y: 5)
        }
        .padding(Self.margin)
        .scaleEffect(state.visible ? 1 : 0.86, anchor: .top)
        .opacity(state.visible ? 1 : 0)
        .environment(\.colorScheme, .dark)
    }

    private func footer(_ title: String?, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                if let title { Text(title).font(.system(size: 11, weight: .semibold, design: .rounded)) }
            }
            .foregroundStyle(Color.white.opacity(0.65))
            .frame(minWidth: 22, minHeight: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct DrawerTile: View {
    let item: DrawerItem
    let busy: Bool
    let accent: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(nsImage: item.image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 40, height: 40)
                    .scaleEffect(hovering ? 1.1 : 1)
                    .opacity(busy ? 0.45 : 1)
                    .overlay { if busy { ProgressView().controlSize(.small) } }
                Text(item.name)
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(hovering ? 1 : 0.75))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 68)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(accent.opacity(hovering ? 0.24 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: hovering)
        .help(item.name)
        .accessibilityLabel(item.name)
    }
}
