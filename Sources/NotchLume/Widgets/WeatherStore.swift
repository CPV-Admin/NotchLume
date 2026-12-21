import AppKit
import CoreLocation
import SwiftUI

/// Meteorologia: localização do macOS (arredondada a ~1 km) + Open-Meteo (gratuito, sem conta).
@MainActor
final class WeatherStore: NSObject, ObservableObject {
    enum Access { case unknown, granted, denied }

    struct Report: Equatable {
        var temperature: Double
        var feelsLike: Double
        var high: Double
        var low: Double
        var rainChance: Int?
        var code: Int
        var isDay: Bool
        var place: String?
        var updated: Date
    }

    @Published private(set) var access: Access = .unknown
    /// Os Serviços de Localização do macOS estão ligados?
    @Published private(set) var servicesEnabled = true
    /// Cidade escrita nas Definições: se existir, não usa localização nenhuma.
    var manualCity: String = "" {
        didSet {
            guard manualCity != oldValue else { return }
            cityCoordinate = nil
            report = nil
            if started { refresh(force: true) }
        }
    }
    private var cityCoordinate: (lat: Double, lon: Double, name: String)?
    var usesManualCity: Bool { !manualCity.trimmingCharacters(in: .whitespaces).isEmpty }
    /// Pode mostrar o tempo (cidade escrita ou localização autorizada).
    var isReady: Bool { usesManualCity || access == .granted }
    @Published private(set) var report: Report?
    @Published private(set) var failed = false

    private let manager = CLLocationManager()
    private var lastLocation: CLLocation?
    private var place: String?
    private var timer: Timer?
    private var loading = false
    private var started = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        access = Self.access(for: manager.authorizationStatus)
        servicesEnabled = CLLocationManager.locationServicesEnabled()
        notchLog("tempo: autorização=\(manager.authorizationStatus.rawValue) serviços=\(CLLocationManager.locationServicesEnabled())")
    }

    private static func access(for status: CLAuthorizationStatus) -> Access {
        switch status {
        case .authorizedAlways, .authorizedWhenInUse: return .granted
        case .notDetermined: return .unknown
        default: return .denied
        }
    }

    func start() {
        guard !started else { return }
        started = true
        let t = Timer(timeInterval: 30 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh(force: true) }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        refresh(force: true)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        started = false
    }

    /// Pede a autorização de localização (o macOS mostra o pedido; aprovas tu).
    func requestAccess() {
        NSApp.activate(ignoringOtherApps: true)
        manager.requestWhenInUseAuthorization()
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Atualiza se os dados tiverem mais de 15 min (ou sempre, com force).
    func refresh(force: Bool = false) {
        if !force, let report, Date().timeIntervalSince(report.updated) < 15 * 60 { return }
        if usesManualCity {
            refreshCity()
            return
        }
        guard access == .granted else { return }
        manager.requestLocation()
    }

    /// Procura a cidade no geocodificador do Open-Meteo (só o nome sai do Mac) e vai buscar o tempo.
    private func refreshCity() {
        if let c = cityCoordinate {
            place = c.name
            fetch(lat: c.lat, lon: c.lon)
            return
        }
        let name = manualCity.trimmingCharacters(in: .whitespaces)
        var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        components.queryItems = [.init(name: "name", value: name), .init(name: "count", value: "1"),
                                 .init(name: "language", value: "pt"), .init(name: "format", value: "json")]
        Task {
            struct Geo: Decodable {
                struct R: Decodable { let latitude: Double; let longitude: Double; let name: String }
                let results: [R]?
            }
            guard let url = components.url,
                  let (data, _) = try? await URLSession.shared.data(from: url),
                  let first = (try? JSONDecoder().decode(Geo.self, from: data))?.results?.first,
                  name == self.manualCity.trimmingCharacters(in: .whitespaces) else {
                self.failed = true
                notchLog("tempo: cidade não encontrada")
                return
            }
            self.cityCoordinate = (first.latitude, first.longitude, first.name)
            self.place = first.name
            self.fetch(lat: first.latitude, lon: first.longitude)
        }
    }

    private func fetch(for location: CLLocation) {
        // Arredonda a 2 casas decimais (~1 km): é só isto que sai do Mac.
        fetch(lat: (location.coordinate.latitude * 100).rounded() / 100,
              lon: (location.coordinate.longitude * 100).rounded() / 100)
    }

    private func fetch(lat: Double, lon: Double) {
        guard !loading else { return }
        loading = true
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            .init(name: "latitude", value: String(lat)),
            .init(name: "longitude", value: String(lon)),
            .init(name: "current", value: "temperature_2m,weather_code,is_day,apparent_temperature"),
            .init(name: "daily", value: "temperature_2m_max,temperature_2m_min,precipitation_probability_max"),
            .init(name: "timezone", value: "auto"),
            .init(name: "forecast_days", value: "1"),
        ]
        let url = components.url!
        Task {
            defer { self.loading = false }
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                let decoded = try JSONDecoder().decode(OpenMeteo.self, from: data)
                self.report = Report(
                    temperature: decoded.current.temperature_2m,
                    feelsLike: decoded.current.apparent_temperature,
                    high: decoded.daily.temperature_2m_max.first ?? decoded.current.temperature_2m,
                    low: decoded.daily.temperature_2m_min.first ?? decoded.current.temperature_2m,
                    rainChance: decoded.daily.precipitation_probability_max.first ?? nil,
                    code: decoded.current.weather_code,
                    isDay: decoded.current.is_day == 1,
                    place: self.place,
                    updated: Date())
                self.failed = false
            } catch {
                self.failed = self.report == nil
                notchLog("tempo: erro ao obter o tempo: \(error.localizedDescription)")
            }
        }
    }

    private func lookUpPlace(for location: CLLocation) {
        if let last = lastLocation, last.distance(from: location) < 3000, place != nil { return }
        CLGeocoder().reverseGeocodeLocation(location, preferredLocale: Locale(identifier: "pt_PT")) { [weak self] marks, _ in
            let name = marks?.first.flatMap { $0.locality ?? $0.subAdministrativeArea ?? $0.administrativeArea }
            DispatchQueue.main.async {
                guard let self else { return }
                self.place = name
                self.report?.place = name
            }
        }
    }

    // MARK: Códigos WMO

    var symbol: String { report.map { Self.symbol(code: $0.code, isDay: $0.isDay) } ?? "cloud" }
    var summary: String { report.map { Self.summary(code: $0.code) } ?? "" }

    static func symbol(code: Int, isDay: Bool) -> String {
        switch code {
        case 0: return isDay ? "sun.max.fill" : "moon.stars.fill"
        case 1, 2: return isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3: return "cloud.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51, 53, 55, 56, 57: return "cloud.drizzle.fill"
        case 61, 63, 66: return "cloud.rain.fill"
        case 65, 67, 80, 81, 82: return "cloud.heavyrain.fill"
        case 71, 73, 75, 77, 85, 86: return "cloud.snow.fill"
        case 95, 96, 99: return "cloud.bolt.rain.fill"
        default: return "cloud.fill"
        }
    }

    static func summary(code: Int) -> String {
        switch code {
        case 0: return "Céu limpo"
        case 1: return "Pouco nublado"
        case 2: return "Parcialmente nublado"
        case 3: return "Nublado"
        case 45, 48: return "Nevoeiro"
        case 51, 53, 55: return "Chuvisco"
        case 56, 57: return "Chuvisco gelado"
        case 61: return "Chuva fraca"
        case 63: return "Chuva"
        case 65: return "Chuva forte"
        case 66, 67: return "Chuva gelada"
        case 71, 73, 75, 77: return "Neve"
        case 80, 81: return "Aguaceiros"
        case 82: return "Aguaceiros fortes"
        case 85, 86: return "Aguaceiros de neve"
        case 95: return "Trovoada"
        case 96, 99: return "Trovoada com granizo"
        default: return "—"
        }
    }

    /// Cores do ícone em paleta (sol amarelo, nuvem branca, chuva azul…).
    static func paletteColors(code: Int, isDay: Bool) -> (Color, Color) {
        let sun = Color(red: 1, green: 0.8, blue: 0.25)
        let moon = Color(red: 0.85, green: 0.88, blue: 1)
        let rain = Color(red: 0.45, green: 0.75, blue: 1)
        switch code {
        case 0: return (isDay ? sun : moon, isDay ? sun : moon)
        case 1, 2: return (.white, isDay ? sun : moon)
        case 51...67, 80...82: return (.white, rain)
        case 95...99: return (.white, sun)
        default: return (.white, .white)
        }
    }
}

extension WeatherStore: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            notchLog("tempo: autorização mudou para \(status.rawValue)")
            self.access = Self.access(for: status)
            self.servicesEnabled = CLLocationManager.locationServicesEnabled()
            if self.access == .granted && !self.usesManualCity { self.refresh(force: true) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        Task { @MainActor in
            self.lookUpPlace(for: location)
            self.lastLocation = location
            self.fetch(for: location)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let message = error.localizedDescription
        Task { @MainActor in
            notchLog("tempo: erro de localização: \(message)")
            // Sem localização agora: tenta com a última conhecida.
            if let last = self.lastLocation ?? manager.location { self.fetch(for: last) } else if self.report == nil { self.failed = true }
        }
    }
}

private struct OpenMeteo: Decodable {
    struct Current: Decodable {
        let temperature_2m: Double
        let apparent_temperature: Double
        let weather_code: Int
        let is_day: Int
    }
    struct Daily: Decodable {
        let temperature_2m_max: [Double]
        let temperature_2m_min: [Double]
        let precipitation_probability_max: [Int?]
    }
    let current: Current
    let daily: Daily
}
