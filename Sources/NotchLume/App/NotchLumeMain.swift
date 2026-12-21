import AppKit

@main
enum NotchLumeMain {
    @MainActor
    static func main() {
        // Escrever num pipe fechado (ponte perl) não deve terminar a app.
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
