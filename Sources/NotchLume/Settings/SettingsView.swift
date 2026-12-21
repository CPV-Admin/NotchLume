import AppKit
import SwiftUI

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    private let services: AppServices

    init(services: AppServices) {
        self.services = services
    }

    func show() {
        if window == nil {
            let view = SettingsView()
                .environmentObject(services.settings)
                .environmentObject(services.nowPlaying)
                .environmentObject(services.audio)
                .environmentObject(services.mediaKeys)
                .environmentObject(services.parcels)
            let hosting = NSHostingController(rootView: view)
            let w = NSWindow(contentViewController: hosting)
            w.title = "Definições do NotchLume"
            w.appearance = NSAppearance(named: .darkAqua)
            w.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 620, height: 640))
            w.backgroundColor = .black
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

/// Janela de reserva (menu de contexto, URL notchlume://definicoes): o mesmo painel do notch.
struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @State private var tab: SettingsTab = .general

    var body: some View {
        SettingsPanel(tab: $tab, accent: settings.accentColor, onBack: nil)
            .padding(.horizontal, 24)
            .padding(.top, 38)
            .padding(.bottom, 18)
            .frame(width: 620, height: 640)
            .background(Color.black)
    }
}
