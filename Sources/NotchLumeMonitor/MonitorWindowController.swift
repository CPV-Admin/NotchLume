import AppKit
import SwiftUI

/// Janela do Monitor do Sistema. A amostragem só corre enquanto a janela está realmente à vista:
/// fechar, minimizar ou ficar toda tapada pára o ciclo.
@MainActor
public final class MonitorWindowController: NSObject, NSWindowDelegate {
    public static let shared = MonitorWindowController(store: MonitorStore.shared)

    private var window: NSWindow?
    private let store: MonitorStore
    private var observers: [NSObjectProtocol] = []

    public init(store: MonitorStore) {
        self.store = store
        super.init()
    }

    /// Abre (ou traz para a frente) a janela.
    public func show() {
        if window == nil { window = makeWindow() }
        NSApp.activate(ignoringOtherApps: true)     // a app não tem ícone no Dock: sem isto a pesquisa não recebe teclado
        window?.makeKeyAndOrderFront(nil)
        refreshVisibility()
    }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: MonitorView(store: store))
        let w = NSWindow(contentViewController: hosting)
        w.title = "Monitor do Sistema"
        w.appearance = NSAppearance(named: .darkAqua)
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden        // o título já está na barra de ferramentas da janela
        w.isReleasedWhenClosed = false
        w.backgroundColor = .black
        w.setContentSize(NSSize(width: 1120, height: 720))
        w.contentMinSize = NSSize(width: 1020, height: 640)
        w.center()
        w.setFrameAutosaveName("NotchLumeMonitorSistema")
        w.delegate = self
        let nc = NotificationCenter.default
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification] {
            observers.append(nc.addObserver(forName: name, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshVisibility() }
            })
        }
        return w
    }

    private func refreshVisibility() {
        guard let w = window else { store.setWindowVisible(false); return }
        store.setWindowVisible(w.isVisible && !w.isMiniaturized && w.occlusionState.contains(.visible))
    }

    public func windowWillClose(_ notification: Notification) {
        store.setWindowVisible(false)
    }
}
