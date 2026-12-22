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
        var humidity: Int?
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
    /// Previsão dos próximos 7 dias (o primeiro é hoje).
    @Published private(set) var days: [Day] = []

    struct Day: Equatable, Identifiable {
        var date: Date
        var code: Int
        var high: Double
        var low: Double
        var rainChance: Int?
        var humidity: Int?
        var hours: [Hour] = []
        var id: Date { date }
    }

    /// Uma hora da previsão (média dos modelos).
    struct Hour: Equatable, Identifiable {
        var hour: Int
        var temperature: Double
        var rainChance: Int
        var humidity: Int
        var code: Int
        var isDay: Bool
        var id: Int { hour }
    }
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
            .init(name: "current", value: "temperature_2m,weather_code,is_day,apparent_temperature,relative_humidity_2m"),
            .init(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,relative_humidity_2m_mean"),
            .init(name: "timezone", value: "auto"),
            .init(name: "hourly", value: "temperature_2m,precipitation_probability,relative_humidity_2m,weather_code,is_day"),
            .init(name: "models", value: "ecmwf_ifs025,icon_seamless,gfs_seamless"),
            .init(name: "forecast_days", value: "7"),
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
                    high: decoded.current.temperature_2m,
                    low: decoded.current.temperature_2m,
                    rainChance: nil,
                    humidity: decoded.current.relative_humidity_2m,
                    code: decoded.current.weather_code,
                    isDay: decoded.current.is_day == 1,
                    place: self.place,
                    updated: Date())
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX")
                f.dateFormat = "yyyy-MM-dd"
                // Média de vários modelos (ECMWF, ICON, GFS): suaviza o erro de um só.
                let d = decoded.daily
                let hourly = decoded.hourly
                var byDay: [String: [Hour]] = [:]
                if let hr = hourly {
                    for (i, t) in hr.time.enumerated() where t.count >= 13 {
                        let temps = hr.values("temperature_2m", i)
                        guard !temps.isEmpty, let h = Int(t.dropFirst(11).prefix(2)) else { continue }
                        func avg(_ k: String) -> Double { let v = hr.values(k, i); return v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count) }
                        byDay[String(t.prefix(10)), default: []].append(Hour(
                            hour: h, temperature: temps.reduce(0, +) / Double(temps.count),
                            rainChance: Int(avg("precipitation_probability").rounded()),
                            humidity: Int(avg("relative_humidity_2m").rounded()),
                            code: Self.consensus(hr.values("weather_code", i).map { Int($0.rounded()) }) ?? 3,
                            isDay: avg("is_day") >= 0.5))
                    }
                }
                self.days = d.time.enumerated().compactMap { i, t in
                    guard let date = f.date(from: t) else { return nil }
                    let codes = d.values("weather_code", i).map { Int($0.rounded()) }
                    guard let code = Self.consensus(codes) else { return nil }
                    func avg(_ k: String) -> Double? {
                        let v = d.values(k, i); return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
                    }
                    return Day(date: date, code: code,
                               high: avg("temperature_2m_max") ?? 0, low: avg("temperature_2m_min") ?? 0,
                               rainChance: avg("precipitation_probability_max").map { Int($0.rounded()) },
                               humidity: avg("relative_humidity_2m_mean").map { Int($0.rounded()) },
                               hours: byDay[t] ?? [])
                }
                if let today = self.days.first, var r = self.report {
                    r.high = today.high; r.low = today.low; r.rainChance = today.rainChance
                    self.report = r
                }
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

    /// Código mais comum entre os modelos; em empate, o mais severo.
    static func consensus(_ codes: [Int]) -> Int? {
        guard !codes.isEmpty else { return nil }
        let counts = Dictionary(codes.map { ($0, 1) }, uniquingKeysWith: +)
        return counts.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key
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
        let relative_humidity_2m: Int?
    }
    /// Com vários modelos, cada variável vem com o nome do modelo no fim (temperature_2m_max_icon_seamless…).
    struct Series: Decodable {
        let time: [String]
        private let series: [String: [Double?]]
        private struct Key: CodingKey {
            var stringValue: String; var intValue: Int? { nil }
            init?(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            time = try c.decode([String].self, forKey: Key(stringValue: "time")!)
            var all: [String: [Double?]] = [:]
            for k in c.allKeys where k.stringValue != "time" {
                all[k.stringValue] = try? c.decode([Double?].self, forKey: k)
            }
            series = all
        }
        /// Valores do dia i de todos os modelos para a variável (ou sem sufixo, num só modelo).
        func values(_ name: String, _ i: Int) -> [Double] {
            series.filter { $0.key == name || $0.key.hasPrefix(name + "_") }
                .compactMap { $0.value.indices.contains(i) ? $0.value[i] : nil }
        }
    }
    let current: Current
    let daily: Series
    let hourly: Series?
}
