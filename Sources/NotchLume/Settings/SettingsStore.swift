import AppKit
import SwiftUI

enum MediaSourcePreference: String, CaseIterable, Identifiable {
    case automatic, mediaRemote, appleScript
    var id: String { rawValue }
    var label: String {
        switch self {
        case .automatic: return "Automático"
        case .mediaRemote: return "Todas as apps (MediaRemote)"
        case .appleScript: return "Só Música e Spotify (AppleScript)"
        }
    }
}

/// Preferências persistidas em UserDefaults. Cada propriedade grava-se sozinha ao mudar.
@MainActor
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()
    private let defaults = UserDefaults.standard

    // Gatilhos
    @Published var hoverToOpen: Bool { didSet { save(hoverToOpen, "hoverToOpen") } }
    @Published var hoverDelay: Double { didSet { save(hoverDelay, "hoverDelay") } }
    @Published var clickToOpen: Bool { didSet { save(clickToOpen, "clickToOpen") } }
    @Published var collapseDelay: Double { didSet { save(collapseDelay, "collapseDelay") } }
    @Published var openOnFileDrag: Bool { didSet { save(openOnFileDrag, "openOnFileDrag") } }
    @Published var haptics: Bool { didSet { save(haptics, "haptics") } }

    // Aparência
    @Published var expandedWidth: Double { didSet { save(expandedWidth, "expandedWidth") } }
    @Published var expandedHeight: Double { didSet { save(expandedHeight, "expandedHeight") } }
    @Published var accentHex: String { didSet { save(accentHex, "accentHex") } }
    @Published var useArtworkColor: Bool { didSet { save(useArtworkColor, "useArtworkColor") } }
    @Published var glowIntensity: Double { didSet { save(glowIntensity, "glowIntensity") } }
    @Published var showLiveActivity: Bool { didSet { save(showLiveActivity, "showLiveActivity") } }
    /// Em ecrã inteiro (sem barra de menus), mostra sempre a bateria à volta do notch.
    @Published var fullscreenBattery: Bool { didSet { save(fullscreenBattery, "fullscreenBattery") } }
    @Published var fullscreenControls: Bool { didSet { save(fullscreenControls, "fullscreenControls") } }
    /// Monitores externos com notch (UUID). `nil` = ainda não escolheu.
    @Published var extraDisplays: [String]? { didSet { defaults.set(extraDisplays, forKey: "notchlume.extraDisplays") } }
    /// Sem escolha feita, o maior monitor externo tem notch.
    let extraDisplayAuto: Bool
    /// Barra preta no topo dos monitores com notch desenhado.
    @Published var displayBar: Bool { didSet { save(displayBar, "displayBar") } }
    /// A barra preta tapa os menus e os ícones do macOS até o rato lá chegar.
    @Published var displayBarHidesItems: Bool { didSet { save(displayBarHidesItems, "displayBarHidesItems") } }
    @Published var externalFullscreen: ExternalFullscreenMode { didSet { save(externalFullscreen.rawValue, "externalFullscreen") } }
    @Published var moduleDownloads: Bool { didSet { save(moduleDownloads, "moduleDownloads") } }
    @Published var notchProximity: Bool { didSet { save(notchProximity, "notchProximity") } }
    @Published var realVisualizer: Bool { didSet { save(realVisualizer, "realVisualizer") } }
    @Published var downloadsToShelf: Bool { didSet { save(downloadsToShelf, "downloadsToShelf") } }

    // Módulos
    @Published var moduleMusic: Bool { didSet { save(moduleMusic, "moduleMusic") } }
    @Published var moduleAudioOutput: Bool { didSet { save(moduleAudioOutput, "moduleAudioOutput") } }
    @Published var moduleShelf: Bool { didSet { save(moduleShelf, "moduleShelf") } }
    @Published var moduleFocus: Bool { didSet { save(moduleFocus, "moduleFocus") } }
    @Published var moduleNotes: Bool { didSet { save(moduleNotes, "moduleNotes") } }
    @Published var moduleToday: Bool { didSet { save(moduleToday, "moduleToday") } }
    @Published var moduleMixer: Bool { didSet { save(moduleMixer, "moduleMixer") } }
    @Published var moduleSystem: Bool { didSet { save(moduleSystem, "moduleSystem") } }
    @Published var moduleLyrics: Bool { didSet { save(moduleLyrics, "moduleLyrics") } }
    @Published var moduleBeatGlow: Bool { didSet { save(moduleBeatGlow, "moduleBeatGlow") } }
    @Published var moduleGreeting: Bool { didSet { save(moduleGreeting, "moduleGreeting") } }
    @Published var moduleAppUsage: Bool { didSet { save(moduleAppUsage, "moduleAppUsage") } }
    @Published var moduleParcels: Bool { didSet { save(moduleParcels, "moduleParcels") } }
    @Published var moduleBuds: Bool { didSet { save(moduleBuds, "moduleBuds") } }
    @Published var moduleShare: Bool { didSet { save(moduleShare, "moduleShare") } }
    /// Reconhecimento facial (antiga FaceNotch). Desligado por omissão: só arranca quando o ativas.
    @Published var moduleFace: Bool { didSet { save(moduleFace, "moduleFace") } }
    @Published var moduleMirror: Bool { didSet { save(moduleMirror, "moduleMirror") } }
    @Published var moduleWeather: Bool { didSet { save(moduleWeather, "moduleWeather") } }
    /// Cidade escrita à mão para o tempo (vazio = localização automática).
    @Published var weatherCity: String { didSet { save(weatherCity, "weatherCity") } }

    // Avisos rápidos no notch fechado
    @Published var hudVolume: Bool { didSet { save(hudVolume, "hudVolume") } }
    @Published var hudBrightness: Bool { didSet { save(hudBrightness, "hudBrightness") } }
    @Published var hudKeyboard: Bool { didSet { save(hudKeyboard, "hudKeyboard") } }
    @Published var hudBattery: Bool { didSet { save(hudBattery, "hudBattery") } }
    @Published var hudDevices: Bool { didSet { save(hudDevices, "hudDevices") } }
    /// Apanha as teclas de volume/brilho para o aviso do macOS não aparecer (precisa de Acessibilidade).
    @Published var replaceSystemHUD: Bool { didSet { save(replaceSystemHUD, "replaceSystemHUD") } }

    // Música e foco
    @Published var mediaSource: MediaSourcePreference { didSet { save(mediaSource.rawValue, "mediaSource") } }
    @Published var focusMinutes: Double { didSet { save(focusMinutes, "focusMinutes") } }
    @Published var breakMinutes: Double { didSet { save(breakMinutes, "breakMinutes") } }
    @Published var focusSound: Bool { didSet { save(focusSound, "focusSound") } }
    /// "pomodoro" ou "cronometro" (separador Foco).
    @Published var focusMode: String { didSet { save(focusMode, "focusMode") } }

    static let defaultAccentHex = "#8C7BFF"

    private init() {
        let d = UserDefaults.standard
        d.register(defaults: [
            "notchlume.hoverToOpen": true,
            "notchlume.hoverDelay": 0.18,
            "notchlume.clickToOpen": true,
            "notchlume.collapseDelay": 0.35,
            "notchlume.openOnFileDrag": true,
            "notchlume.haptics": true,
            "notchlume.expandedWidth": 600.0,
            "notchlume.expandedHeight": 210.0,
            "notchlume.accentHex": SettingsStore.defaultAccentHex,
            "notchlume.useArtworkColor": true,
            "notchlume.glowIntensity": 0.65,
            "notchlume.showLiveActivity": true,
            "notchlume.fullscreenBattery": true,
            "notchlume.fullscreenControls": true,
            "notchlume.extraDisplayAuto": false,
            "notchlume.displayBar": true,
            "notchlume.displayBarHidesItems": true,
            "notchlume.externalFullscreen": ExternalFullscreenMode.notch.rawValue,
            "notchlume.moduleDownloads": true,
            "notchlume.notchProximity": true,
            "notchlume.realVisualizer": true,
            "notchlume.downloadsToShelf": true,
            "notchlume.moduleMusic": true,
            "notchlume.moduleAudioOutput": true,
            "notchlume.moduleShelf": true,
            "notchlume.moduleFocus": true,
            "notchlume.moduleNotes": true,
            "notchlume.moduleToday": true,
            "notchlume.moduleMixer": true,
            "notchlume.moduleSystem": true,
            "notchlume.moduleLyrics": true,
            "notchlume.moduleBeatGlow": true,
            "notchlume.moduleGreeting": true,
            "notchlume.moduleAppUsage": true,
            "notchlume.moduleParcels": true,
            "notchlume.moduleBuds": true,
            "notchlume.moduleShare": true,
            "notchlume.moduleFace": false,
            "notchlume.moduleMirror": true,
            "notchlume.moduleWeather": true,
            "notchlume.weatherCity": "",
            "notchlume.hudVolume": true,
            "notchlume.hudBrightness": true,
            "notchlume.hudBattery": true,
            "notchlume.hudKeyboard": true,
            "notchlume.hudDevices": true,
            "notchlume.replaceSystemHUD": false,
            "notchlume.mediaSource": MediaSourcePreference.automatic.rawValue,
            "notchlume.focusMinutes": 25.0,
            "notchlume.breakMinutes": 5.0,
            "notchlume.focusSound": true,
            "notchlume.focusMode": "pomodoro",
        ])
        hoverToOpen = d.bool(forKey: "notchlume.hoverToOpen")
        hoverDelay = d.double(forKey: "notchlume.hoverDelay")
        clickToOpen = d.bool(forKey: "notchlume.clickToOpen")
        collapseDelay = d.double(forKey: "notchlume.collapseDelay")
        openOnFileDrag = d.bool(forKey: "notchlume.openOnFileDrag")
        haptics = d.bool(forKey: "notchlume.haptics")
        expandedWidth = d.double(forKey: "notchlume.expandedWidth")
        expandedHeight = d.double(forKey: "notchlume.expandedHeight")
        accentHex = d.string(forKey: "notchlume.accentHex") ?? SettingsStore.defaultAccentHex
        useArtworkColor = d.bool(forKey: "notchlume.useArtworkColor")
        glowIntensity = d.double(forKey: "notchlume.glowIntensity")
        showLiveActivity = d.bool(forKey: "notchlume.showLiveActivity")
        fullscreenBattery = d.bool(forKey: "notchlume.fullscreenBattery")
        fullscreenControls = d.bool(forKey: "notchlume.fullscreenControls")
        extraDisplays = d.stringArray(forKey: "notchlume.extraDisplays")
        extraDisplayAuto = d.bool(forKey: "notchlume.extraDisplayAuto")
        displayBar = d.bool(forKey: "notchlume.displayBar")
        displayBarHidesItems = d.bool(forKey: "notchlume.displayBarHidesItems")
        externalFullscreen = ExternalFullscreenMode(rawValue: d.string(forKey: "notchlume.externalFullscreen") ?? "") ?? .notch
        moduleDownloads = d.bool(forKey: "notchlume.moduleDownloads")
        notchProximity = d.bool(forKey: "notchlume.notchProximity")
        realVisualizer = d.bool(forKey: "notchlume.realVisualizer")
        downloadsToShelf = d.bool(forKey: "notchlume.downloadsToShelf")
        moduleMusic = d.bool(forKey: "notchlume.moduleMusic")
        moduleAudioOutput = d.bool(forKey: "notchlume.moduleAudioOutput")
        moduleShelf = d.bool(forKey: "notchlume.moduleShelf")
        moduleFocus = d.bool(forKey: "notchlume.moduleFocus")
        moduleNotes = d.bool(forKey: "notchlume.moduleNotes")
        moduleToday = d.bool(forKey: "notchlume.moduleToday")
        moduleMixer = d.bool(forKey: "notchlume.moduleMixer")
        moduleSystem = d.bool(forKey: "notchlume.moduleSystem")
        moduleLyrics = d.bool(forKey: "notchlume.moduleLyrics")
        moduleBeatGlow = d.bool(forKey: "notchlume.moduleBeatGlow")
        moduleGreeting = d.bool(forKey: "notchlume.moduleGreeting")
        moduleAppUsage = d.bool(forKey: "notchlume.moduleAppUsage")
        moduleParcels = d.bool(forKey: "notchlume.moduleParcels")
        moduleBuds = d.bool(forKey: "notchlume.moduleBuds")
        moduleShare = d.bool(forKey: "notchlume.moduleShare")
        moduleFace = d.bool(forKey: "notchlume.moduleFace")
        moduleMirror = d.bool(forKey: "notchlume.moduleMirror")
        moduleWeather = d.bool(forKey: "notchlume.moduleWeather")
        weatherCity = d.string(forKey: "notchlume.weatherCity") ?? ""
        hudVolume = d.bool(forKey: "notchlume.hudVolume")
        hudBrightness = d.bool(forKey: "notchlume.hudBrightness")
        hudBattery = d.bool(forKey: "notchlume.hudBattery")
        hudKeyboard = d.bool(forKey: "notchlume.hudKeyboard")
        hudDevices = d.bool(forKey: "notchlume.hudDevices")
        replaceSystemHUD = d.bool(forKey: "notchlume.replaceSystemHUD")
        mediaSource = MediaSourcePreference(rawValue: d.string(forKey: "notchlume.mediaSource") ?? "") ?? .automatic
        focusMinutes = d.double(forKey: "notchlume.focusMinutes")
        breakMinutes = d.double(forKey: "notchlume.breakMinutes")
        focusSound = d.bool(forKey: "notchlume.focusSound")
        focusMode = d.string(forKey: "notchlume.focusMode") ?? "pomodoro"
    }

    private func save(_ value: Any, _ key: String) {
        defaults.set(value, forKey: "notchlume." + key)
    }

    var accentColor: Color {
        get { Color(hex: accentHex) ?? Color(hex: SettingsStore.defaultAccentHex)! }
        set { accentHex = newValue.hexString }
    }

    func resetAppearance() {
        expandedWidth = 600
        expandedHeight = 210
        accentHex = SettingsStore.defaultAccentHex
        useArtworkColor = true
        glowIntensity = 0.65
        showLiveActivity = true
    }
}
