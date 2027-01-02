import NotchLumeFace
import Combine
import CoreAudio
import Foundation

/// Agrupa os serviços partilhados pela janela do notch e pelas Definições.
@MainActor
final class AppServices {
    let settings = SettingsStore.shared
    let nowPlaying: NowPlayingService
    let audio = AudioOutputManager()
    let shelf = ShelfStore()
    let recorder = ScreenRecorder()
    let beats = BeatDetector()
    let toasts = ToastCenter()
    let usage = AppUsageTracker()
    let parcels = ParcelTracker()
    let focus: FocusTimer
    let notes = NotesStore()
    let battery = BatteryMonitor()
    let bluetooth = BluetoothMonitor()
    let brightness = BrightnessController()
    let calendar = CalendarStore()
    let hud = HUDCenter()
    let stopwatch = Stopwatch()
    let mediaKeys = MediaKeyInterceptor()
    let fullscreen = FullscreenDetector()
    let weather = WeatherStore()
    let downloads = DownloadMonitor()
    let keepAwake = KeepAwake()
    let dnd = DoNotDisturb()
    let appVolume = AppVolumeManager()
    let resources = ResourceMonitor()
    let buds = BudsService()
    let share = ShareService()
    let face = FaceModule.shared
    private(set) lazy var lyrics = LyricsService(nowPlaying: nowPlaying)

    /// Os avisos só aparecem com o notch fechado (aberto, os controlos já estão à vista).
    var canShowHUD: () -> Bool = { true }
    private var cancellables: Set<AnyCancellable> = []

    init() {
        nowPlaying = NowPlayingService(settings: settings)
        focus = FocusTimer(settings: settings)
        wireHUD()
    }

    func start() {
        nowPlaying.start()
        MenuBarHider.shared.onProblem = { [weak self] text in
            self?.toasts.show(.init(symbol: "menubar.rectangle", text: text, detail: "", tint: .orange), seconds: 7)
        }
        MenuBarHider.shared.start()
        RingController.shared.start(services: self)
        buds.isEnabled = { [settings] in settings.moduleBuds }
        buds.canShow = { [weak self] in self?.canShowHUD() ?? true }
        buds.start()
        share.isEnabled = { [settings] in settings.moduleShare }
        share.onReceived = { [weak self] urls in self?.shelf.add(urls) }
        share.start()
        if settings.moduleFace { face.start() } else { face.forgetOldPassword() }
        settings.$moduleFace
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] on in
                DispatchQueue.main.async { if on { self?.face.start() } else { self?.face.stop() } }
            }
            .store(in: &cancellables)
        settings.$moduleShare
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] on in
                DispatchQueue.main.async { if on { self?.share.start() } else { self?.share.stop() } }
            }
            .store(in: &cancellables)
        settings.$moduleBuds
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] on in
                DispatchQueue.main.async { if on { self?.buds.start() } else { self?.buds.stop() } }
            }
            .store(in: &cancellables)
        audio.onSoftwareGain = { [weak self] g in self?.appVolume.setMasterGain(g) }
        audio.start()
        battery.start()
        bluetooth.start()
        calendar.start()
        fullscreen.start()
        dnd.start()
        appVolume.start()
        toasts.greetingEnabled = { [settings] in settings.moduleGreeting }
        toasts.startGreeting()
        if settings.moduleAppUsage { usage.start() }
        // YouTube Music (app web): avisa o que falta ligar quando a página não aceita comandos.
        var lastWebWarning = Date.distantPast
        nowPlaying.onWebControlFailed = { [weak self] message in
            guard Date().timeIntervalSince(lastWebWarning) > 600 else { return }
            lastWebWarning = Date()
            let m = message.lowercased()
            let text = m.contains("javascript")
                ? "Brave: Ver ▸ Programador ▸ Permitir JavaScript de Eventos Apple"
                : (m.contains("-1743") || m.contains("not authori") || m.contains("não autoriz"))
                    ? "Autoriza o NotchLume a controlar o Brave (Privacidade ▸ Automação)"
                    : "YouTube Music não respondeu: \(message)"
            self?.toasts.show(.init(symbol: "exclamationmark.triangle.fill", text: text, detail: "", tint: .orange), seconds: 8)
        }
        parcels.onCodeCopied = { [weak self] _ in
            self?.toasts.show(.init(symbol: "doc.on.clipboard", text: "Código copiado: cola-o no site", detail: "", tint: .white), seconds: 6)
        }
        parcels.onStatusChange = { [weak self] p in
            let (label, symbol, tint) = ParcelTracker.describe(p.status)
            notchLog("encomendas: \(p.name) → \(p.status)")
            self?.toasts.show(.init(symbol: symbol, text: "\(p.name): \(label)", detail: "", tint: tint), seconds: 6)
        }
        settings.$moduleParcels.removeDuplicates()
            .sink { [parcels] on in on ? parcels.start() : parcels.stop() }
            .store(in: &cancellables)
        // Capturas e gravações vão para a prateleira, prontas a arrastar.
        recorder.onSaved = { [weak self] url in self?.shelf.add([url]) }
        downloads.onFinished = { [weak self] url in
            guard let self, self.settings.downloadsToShelf else { return }
            self.shelf.add([url])
        }
        if settings.moduleDownloads { downloads.start() }
        settings.$moduleDownloads.dropFirst().removeDuplicates()
            .sink { [downloads] on in on ? downloads.start() : downloads.stop() }
            .store(in: &cancellables)
        weather.manualCity = settings.weatherCity
        settings.$weatherCity
            .debounce(for: .milliseconds(800), scheduler: DispatchQueue.main)
            .sink { [weather] city in weather.manualCity = city }
            .store(in: &cancellables)
        if settings.moduleWeather && settings.moduleToday { weather.start() }
        settings.$moduleWeather.combineLatest(settings.$moduleToday)
            .dropFirst()
            .sink { [weather] on, today in on && today ? weather.start() : weather.stop() }
            .store(in: &cancellables)
        if settings.hudBrightness || settings.hudKeyboard { brightness.startWatching() }
        // As teclas também são precisas quando a saída não tem volume próprio (volume por software).
        settings.$replaceSystemHUD.combineLatest(audio.$isSoftwareVolume)
            .map { $0 || $1 }
            .removeDuplicates()
            .sink { [mediaKeys] on in mediaKeys.setEnabled(on, prompt: true) }
            .store(in: &cancellables)
        settings.$hudBrightness.combineLatest(settings.$hudKeyboard)
            .dropFirst()
            .sink { [brightness] screen, keyboard in
                screen || keyboard ? brightness.startWatching() : brightness.stopWatching()
            }
            .store(in: &cancellables)
    }

    func stop() {
        MenuBarHider.shared.stop()
        share.stop()
        face.stop()
        nowPlaying.stop()
        notes.saveNow()
    }

    private func wireMediaKeys() {
        // Com o notch aberto, deixa o macOS tratar das teclas (o aviso só aparece com o notch fechado).
        mediaKeys.shouldIntercept = { [weak self] key in
            guard let self else { return false }
            // Volume por software: o macOS não consegue mudar esta saída, por isso as teclas são sempre nossas.
            if self.audio.isSoftwareVolume, key == .volumeUp || key == .volumeDown || key == .mute { return true }
            let ok = self.settings.replaceSystemHUD && self.canShowHUD()
            if !ok { notchLog("teclas: soft=\(self.audio.isSoftwareVolume) substituir=\(self.settings.replaceSystemHUD) podeMostrar=\(self.canShowHUD())") }
            return ok
        }
        mediaKeys.perform = { [weak self] key, fine in
            guard let self else { return }
            let step: Float = fine ? 1.0 / 64 : 1.0 / 16
            switch key {
            case .volumeUp, .volumeDown:
                // Arredonda ao passo, como o macOS faz (16 quadradinhos).
                let target = ((self.audio.volume / step).rounded() + (key == .volumeUp ? 1 : -1)) * step
                self.audio.setVolume(target)
                if key == .volumeUp && self.audio.isMuted { self.audio.setMuted(false) }
                if self.canShowHUD() { self.hud.show(.volume(self.audio.volume, muted: self.audio.isMuted)) }
            case .mute:
                self.audio.setMuted(!self.audio.isMuted)
                if self.canShowHUD() { self.hud.show(.volume(self.audio.volume, muted: self.audio.isMuted)) }
            case .brightnessUp, .brightnessDown:
                let current = self.brightness.brightness
                let target = ((current / step).rounded() + (key == .brightnessUp ? 1 : -1)) * step
                self.brightness.set(target)
                self.hud.show(.brightness(self.brightness.brightness))
            }
        }
    }

    private func wireHUD() {
        wireMediaKeys()
        audio.onVolumeChanged = { [weak self] volume, muted in
            guard let self, self.settings.hudVolume, self.canShowHUD() else { return }
            self.hud.show(.volume(volume, muted: muted))
        }
        brightness.onExternalChange = { [weak self] value in
            guard let self, self.settings.hudBrightness, self.canShowHUD() else { return }
            self.hud.show(.brightness(value))
        }
        brightness.onKeyboardChange = { [weak self] value in
            guard let self, self.settings.hudKeyboard, self.canShowHUD() else { return }
            self.hud.show(.keyboard(value))
        }
        battery.onEvent = { [weak self] battery, low in
            guard let self, self.settings.hudBattery, self.canShowHUD() else { return }
            self.hud.show(.battery(level: battery.level, charging: !low, low: low), duration: 3)
        }
        audio.onDefaultOutputChanged = { [weak self] device in
            self?.appVolume.outputChanged()
            guard let self, self.settings.hudDevices, self.canShowHUD() else { return }
            let isWireless = [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE,
                              kAudioDeviceTransportTypeAirPlay].contains(device.transport)
            guard isWireless else { return }
            // Fones Bluetooth: o módulo dos fones mostra o seu próprio aviso (nome + L/C/R).
            if self.buds.handlesDevice(named: device.name) { return }
            let known = self.bluetooth.device(named: device.name)
            self.hud.show(.device(name: device.name, symbol: device.symbolName, level: known?.level), duration: 3.2)
            // A bateria dos AirPods só aparece no system_profiler uns instantes depois de ligarem.
            for delay in [1.0, 2.5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.bluetooth.refresh {
                        guard let self, let level = self.bluetooth.device(named: device.name)?.level else { return }
                        self.hud.update(.device(name: device.name, symbol: device.symbolName, level: level))
                    }
                }
            }
        }
    }
}
