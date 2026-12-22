import AppKit
import ScreenCaptureKit
import SwiftUI

/// Capturas e gravações de ecrã a partir do notch.
/// - Captura de zona: a seleção normal do macOS (screencapture -i).
/// - Gravação (ecrã inteiro ou zona): ScreenCaptureKit, com som do sistema; para-se a clicar no notch.
/// Enquanto grava há sempre um rebordo vermelho à volta do que está a ser gravado.
@MainActor
final class ScreenRecorder: NSObject, ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var startedAt: Date?

    /// Chamado com o ficheiro guardado (captura ou gravação).
    var onSaved: ((URL) -> Void)?

    private var stream: SCStream?
    private var output: AnyObject?
    private var fileURL: URL?
    private var border: RecordingBorderWindow?
    private var selector: RegionSelectorWindow?

    // MARK: Onde guardar

    /// A mesma pasta que o macOS usa para as capturas (Secretária por omissão).
    private static var saveFolder: URL {
        if let path = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location") {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
    }

    private static func fileURL(_ prefix: String, ext: String) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "pt_PT")
        f.dateFormat = "yyyy-MM-dd 'às' HH.mm.ss"
        return saveFolder.appendingPathComponent("\(prefix) \(f.string(from: Date())).\(ext)")
    }

    /// Ecrã do último notch aberto: é lá que se grava.
    var displayID: CGDirectDisplayID?

    /// O ecrã do notch usado (ou o do Mac, ou o principal).
    private var targetScreen: NSScreen {
        NSScreen.screens.first { $0.displayID == displayID } ?? NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    // MARK: Captura de zona

    func screenshotRegion() {
        let url = Self.fileURL("Captura de ecrã", ext: "png")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-i", "-x", url.path] // -i: escolher zona/janela, -x: sem som
            try? p.run()
            p.waitUntilExit()
            DispatchQueue.main.async {
                if FileManager.default.fileExists(atPath: url.path) {
                    notchLog("captura: \(url.lastPathComponent)")
                    self?.onSaved?(url)
                } else {
                    notchLog("captura: cancelada")
                }
            }
        }
    }

    // MARK: Gravação

    func recordScreen() {
        guard !isRecording else { return }
        let screen = targetScreen
        Task { await start(screen: screen, rect: nil) }
    }

    func recordRegion() {
        guard !isRecording, selector == nil else { return }
        let screen = targetScreen
        let sel = RegionSelectorWindow(screen: screen) { [weak self] rect in
            guard let self else { return }
            self.selector?.orderOut(nil)
            self.selector = nil
            guard let rect else { notchLog("gravação: zona cancelada"); return }
            Task { await self.start(screen: screen, rect: rect) }
        }
        selector = sel
        NSApp.activate(ignoringOtherApps: true)
        sel.makeKeyAndOrderFront(nil)
    }

    func stop() {
        guard isRecording, let stream else { return }
        Task {
            try? await stream.stopCapture()
            await MainActor.run { self.finish() }
        }
    }

    private func finish() {
        border?.orderOut(nil)
        border = nil
        stream = nil
        output = nil
        isRecording = false
        startedAt = nil
        if let url = fileURL {
            // O ficheiro só fica completo uns instantes depois de parar.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                if FileManager.default.fileExists(atPath: url.path) {
                    notchLog("gravação: guardada \(url.lastPathComponent)")
                    self?.onSaved?(url)
                } else {
                    notchLog("gravação: ficheiro não apareceu")
                }
            }
        }
        fileURL = nil
    }

    /// `rect` em coordenadas globais do AppKit (nil = ecrã inteiro).
    private func start(screen: NSScreen, rect: NSRect?) async {
        guard #available(macOS 15.0, *) else {
            notchLog("gravação: precisa do macOS 15")
            return
        }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            notchLog("gravação: sem autorização de gravação de ecrã (\(error.localizedDescription))")
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            notchLog("gravação: ecrã não encontrado")
            return
        }

        // Rebordo vermelho primeiro, para o poder excluir do vídeo.
        let area = rect ?? screen.frame
        let b = RecordingBorderWindow(frame: area, fullScreen: rect == nil)
        b.orderFrontRegardless()
        border = b
        // Dá tempo ao rebordo de aparecer na lista de janelas.
        try? await Task.sleep(nanoseconds: 120_000_000)
        let fresh = (try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)) ?? content
        let excluded = fresh.windows.filter { $0.windowID == CGWindowID(b.windowNumber) }
        let filter = SCContentFilter(display: display, excludingWindows: excluded)

        let scale = screen.backingScaleFactor
        let config = SCStreamConfiguration()
        if let rect {
            let local = CGRect(x: rect.minX - screen.frame.minX, y: screen.frame.maxY - rect.maxY,
                               width: rect.width, height: rect.height)
            config.sourceRect = local
            config.width = Int((local.width * scale).rounded(.down)) & ~1
            config.height = Int((local.height * scale).rounded(.down)) & ~1
        } else {
            config.width = Int(screen.frame.width * scale)
            config.height = Int(screen.frame.height * scale)
        }
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.showsCursor = true
        config.queueDepth = 6
        config.capturesAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        config.excludesCurrentProcessAudio = true

        let url = Self.fileURL("Gravação de ecrã", ext: "mov")
        let recConfig = SCRecordingOutputConfiguration()
        recConfig.outputURL = url
        recConfig.outputFileType = .mov
        recConfig.videoCodecType = .hevc
        let rec = SCRecordingOutput(configuration: recConfig, delegate: self)

        let s = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try s.addRecordingOutput(rec)
            try await s.startCapture()
        } catch {
            notchLog("gravação: não começou (\(error.localizedDescription))")
            b.orderOut(nil)
            border = nil
            return
        }
        stream = s
        output = rec
        fileURL = url
        startedAt = Date()
        isRecording = true
        notchLog("gravação: a gravar \(rect == nil ? "ecrã inteiro" : "zona \(Int(area.width))×\(Int(area.height))")")
    }
}

extension ScreenRecorder: SCStreamDelegate {
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            notchLog("gravação: parou (\(error.localizedDescription))")
            self.finish()
        }
    }
}

@available(macOS 15.0, *)
extension ScreenRecorder: SCRecordingOutputDelegate {
    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        Task { @MainActor in notchLog("gravação: erro a escrever (\(error.localizedDescription))") }
    }
}

// MARK: Rebordo vermelho

/// Moldura vermelha à volta do que está a ser gravado (não aparece no vídeo).
final class RecordingBorderWindow: NSWindow {
    init(frame: NSRect, fullScreen: Bool) {
        let pad: CGFloat = fullScreen ? 0 : 4
        super.init(contentRect: frame.insetBy(dx: -pad, dy: -pad), styleMask: .borderless, backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isReleasedWhenClosed = false
        contentView = NSHostingView(rootView: RecordingBorder(fullScreen: fullScreen))
    }
}

private struct RecordingBorder: View {
    let fullScreen: Bool
    @State private var pulse = false

    var body: some View {
        RoundedRectangle(cornerRadius: fullScreen ? 12 : 6, style: .continuous)
            .strokeBorder(Color.red.opacity(pulse ? 0.95 : 0.6), lineWidth: fullScreen ? 4 : 3)
            .shadow(color: .red.opacity(0.6), radius: 6)
            .onAppear {
                withAnimation(.easeInOut(duration: 1).repeatForever(autoreverses: true)) { pulse = true }
            }
    }
}

// MARK: Escolher zona

/// Ecrã escurecido: arrasta para escolher a zona, clica para o ecrã inteiro, Esc cancela.
final class RegionSelectorWindow: NSWindow {
    private let done: (NSRect?) -> Void

    init(screen: NSScreen, done: @escaping (NSRect?) -> Void) {
        self.done = done
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        level = .screenSaver
        hasShadow = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = RegionSelectorView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.onDone = { [weak self] local in
            guard let self else { return }
            guard let local else { self.done(nil); return }
            self.done(NSRect(x: local.minX + self.frame.minX, y: local.minY + self.frame.minY,
                             width: local.width, height: local.height))
        }
        contentView = view
        makeFirstResponder(view)
    }

    override var canBecomeKey: Bool { true }
}

private final class RegionSelectorView: NSView {
    var onDone: ((NSRect?) -> Void)?
    private var start: NSPoint?
    private var current: NSPoint?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    private var selection: NSRect? {
        guard let start, let current else { return nil }
        return NSRect(x: min(start.x, current.x), y: min(start.y, current.y),
                      width: abs(start.x - current.x), height: abs(start.y - current.y)).integral
    }

    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
        current = start
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        current = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        current = convert(event.locationInWindow, from: nil)
        if let r = selection, r.width >= 40, r.height >= 40 {
            onDone?(r)
        } else {
            onDone?(bounds) // um clique: ecrã inteiro
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onDone?(nil) } // Esc
        else if event.keyCode == 36 || event.keyCode == 49 { onDone?(bounds) } // Enter/Espaço: ecrã inteiro
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(rect: bounds)
        if let r = selection { path.append(NSBezierPath(rect: r).reversed) }
        NSColor.black.withAlphaComponent(0.4).setFill()
        path.fill()

        if let r = selection {
            NSColor.systemRed.setStroke()
            let b = NSBezierPath(rect: r.insetBy(dx: -1, dy: -1))
            b.lineWidth = 2
            b.stroke()
            let label = "\(Int(r.width)) × \(Int(r.height))" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: NSColor.white,
            ]
            let size = label.size(withAttributes: attrs)
            let p = NSPoint(x: r.midX - size.width / 2, y: max(r.minY - size.height - 8, 8))
            NSColor.black.withAlphaComponent(0.7).setFill()
            NSBezierPath(roundedRect: NSRect(x: p.x - 6, y: p.y - 3, width: size.width + 12, height: size.height + 6),
                         xRadius: 6, yRadius: 6).fill()
            label.draw(at: p, withAttributes: attrs)
        } else {
            let hint = "Arrasta para escolher a zona a gravar  ·  clica para o ecrã inteiro  ·  Esc cancela" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
                .foregroundColor: NSColor.white,
            ]
            let size = hint.size(withAttributes: attrs)
            let p = NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2)
            NSColor.black.withAlphaComponent(0.6).setFill()
            NSBezierPath(roundedRect: NSRect(x: p.x - 16, y: p.y - 10, width: size.width + 32, height: size.height + 20),
                         xRadius: 14, yRadius: 14).fill()
            hint.draw(at: p, withAttributes: attrs)
        }
    }
}
