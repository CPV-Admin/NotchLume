import AppKit
import Foundation
import NotchLumeParcels
import SwiftUI

/// Encomendas a caminho: guarda os códigos de seguimento, adivinha a transportadora
/// e, com uma chave do 17TRACK, vai buscar o estado e avisa no notch quando muda.
@MainActor
final class ParcelTracker: ObservableObject {
    struct Parcel: Codable, Identifiable, Equatable {
        var code: String
        var name: String
        var status: String = ""      // NotFound, InfoReceived, InTransit, OutForDelivery, AvailableForPickup, Delivered, …
        var lastEvent: String = ""
        var updated: Date?
        /// Histórico completo, do mais recente para o mais antigo.
        var events: [Event]?
        var registered: Bool?
        /// Entrega prevista (de / até), quando a transportadora a dá.
        var etaFrom: Date?
        /// Código numérico da transportadora no 17TRACK (escolhido ou detetado).
        var carrierKey: Int?
        var providerName: String?
        var etaTo: Date?
        var id: String { code }
    }

    struct Event: Codable, Equatable, Hashable {
        var time: Date?
        var text: String
        var location: String
    }

    @Published private(set) var parcels: [Parcel] = []
    @Published private(set) var refreshing = false

    /// Transportadoras mais comuns (códigos do 17TRACK). nil = deteção automática.
    static let carriers: [(name: String, key: Int)] = [
        ("CTT", 16101), ("CTT Expresso", 100114), ("DPD Portugal", 100204), ("GLS Portugal", 100316),
        ("InPost Portugal", 100598), ("Vasp Expresso", 100363), ("Delnext", 100212), ("Paack", 100364),
        ("SEUR", 100438), ("Nacex", 100436), ("MRW", 100175), ("Correos", 19181), ("Correos Express", 100048),
        ("DHL Express", 100001), ("DHL Paket", 7041), ("UPS", 100002), ("FedEx", 100003), ("TNT", 100004),
        ("Chronopost", 100273), ("Colissimo", 6051), ("PostNL", 14041), ("Royal Mail", 11031), ("USPS", 21051),
        ("Mondial Relay", 100304), ("Vinted Go", 101020), ("Packlink", 100168), ("Asendia", 100029),
        ("DHL Parcel (ES)", 100392), ("Zeleris", 100144), ("TIPSA", 100185), ("Ontime", 100694), ("Spring GDS", 100213),
        ("YunExpress", 190008), ("Cainiao", 190271), ("China Post", 3011), ("4PX", 190094),
        ("Yanwen", 190012), ("Sunyou", 190072), ("YDH", 190200),
    ]

    static func carrierName(_ key: Int?) -> String? {
        guard let key else { return nil }
        return carriers.first { $0.key == key }?.name ?? allCarrierNames[key]
    }

    // MARK: Lista completa (3600+), descarregada uma vez e guardada em cache

    struct CarrierInfo: Identifiable, Hashable {
        let key: Int
        let name: String
        let country: String
        var id: Int { key }
    }

    @Published private(set) var allCarriers: [CarrierInfo] = []
    private static var allCarrierNames: [Int: String] = [:]
    /// Site oficial de cada transportadora, da mesma lista.
    private static var allCarrierSites: [Int: String] = [:]

    private static var carriersCache: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("NotchLume", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("17track-carriers.json")
    }

    func loadAllCarriers() {
        Task { await fetchAllCarriers() }
    }

    private func fetchAllCarriers() async {
        guard allCarriers.isEmpty else { return }
        let cache = Self.carriersCache
        var data = try? Data(contentsOf: cache)
        let age = (try? cache.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { Date().timeIntervalSince($0) } ?? .infinity
        if data == nil || age > 30 * 86400,
           let url = URL(string: "https://res.17track.net/asset/carrier/info/apicarrier.all.json"),
           let (fresh, _) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 8)) {
            data = fresh
            try? fresh.write(to: cache)
        }
        guard let data, let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return }
        let parsed = list.compactMap { d -> CarrierInfo? in
            guard let key = (d["key"] as? NSNumber)?.intValue, let name = d["_name"] as? String else { return nil }
            return CarrierInfo(key: key, name: name, country: d["_country_iso"] as? String ?? "")
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        Self.allCarrierNames = Dictionary(parsed.map { ($0.key, $0.name) }, uniquingKeysWith: { a, _ in a })
        Self.allCarrierSites = Dictionary(list.compactMap { d in
            guard let key = (d["key"] as? NSNumber)?.intValue, let site = d["_url"] as? String else { return nil }
            return (key, site)
        }, uniquingKeysWith: { a, _ in a })
        allCarriers = parsed
        notchLog("encomendas: \(parsed.count) transportadoras na lista")
    }

    /// Nome a mostrar: o que o 17TRACK detetou/escolheste, ou o palpite pelo formato do código.
    static func carrierLabel(_ p: Parcel) -> String {
        carrierName(p.carrierKey) ?? p.providerName ?? carrier(for: p.code)
    }

    // A edição pública não reutiliza preferências nem códigos de outras edições.
    private let key = "notchlume.public.parcels"
    private let credentials = ParcelCredentials()
    private var timer: Timer?
    private var token: String?
    private var refreshTask: Task<Void, Never>?
    @Published private(set) var hasKey = false
    @Published private(set) var updatingKey = false
    @Published private(set) var trackingError: String?
    var onStatusChange: ((Parcel) -> Void)?
    /// O site da transportadora não aceita o código no link: ficou copiado para colar.
    var onCodeCopied: ((Parcel) -> Void)?

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let list = try? JSONDecoder().decode([Parcel].self, from: data) {
            parcels = list
        }
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        guard !updatingKey else { return }
        updatingKey = true
        Task {
            do {
                let value = try await credentials.read()
                updatingKey = false
                guard timer != nil else { return }
                token = value
                hasKey = value != nil
                trackingError = nil
                refresh()
            } catch {
                updatingKey = false
                trackingError = "Não foi possível ler a chave no Porta-chaves."
            }
        }
    }

    private func cancelRefresh() {
        refreshTask?.cancel()
        refreshTask = nil
        refreshing = false
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        cancelRefresh()
        token = nil
        hasKey = false
    }

    func setKey(_ value: String?) async -> Bool {
        guard !updatingKey, timer != nil else { return false }
        updatingKey = true
        do {
            try await credentials.store(value)
        } catch {
            updatingKey = false
            trackingError = "Não foi possível alterar a chave no Porta-chaves."
            return false
        }
        updatingKey = false
        cancelRefresh()
        trackingError = nil
        if token != value {
            for i in parcels.indices { parcels[i].registered = nil }
            save()
        }
        token = timer == nil ? nil : value
        hasKey = token != nil
        refresh()
        return true
    }

    func add(code input: String, name: String, carrier: Int? = nil) {
        var raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        // Extrai apenas o código de seguimento dos links reconhecidos.
        if raw.lowercased().hasPrefix("http"), let comps = URLComponents(string: raw) {
            let q = Dictionary((comps.queryItems ?? []).compactMap { i in i.value.map { (i.name.lowercased(), $0) } },
                               uniquingKeysWith: { a, _ in a })
            guard let number = q["exp"] ?? q["numeroexpedition"] ?? q["parcelnumber"] ?? q["nums"] ?? q["objectcodeinput"] else { return }
            raw = number
        }
        let code = raw.uppercased().filter { $0.isLetter || $0.isNumber }
        guard code.count >= 6, !parcels.contains(where: { $0.code == code }) else { return }
        let label = name.trimmingCharacters(in: .whitespaces)
        var parcel = Parcel(code: code, name: label.isEmpty ? (Self.carrierName(carrier) ?? Self.carrier(for: code)) : label)
        parcel.carrierKey = carrier
        parcels.insert(parcel, at: 0)
        save()
        notchLog("encomendas: +\(Self.carrier(for: code))")
        lastRefresh = .distantPast
        refresh()
    }

    func remove(_ p: Parcel) {
        parcels.removeAll { $0.code == p.code }
        save()
    }

    private func destination(for p: Parcel) -> CarrierLinks.Destination {
        return CarrierLinks.destination(code: p.code, carrierKey: p.carrierKey, officialSite: p.carrierKey.flatMap { Self.allCarrierSites[$0] })
    }

    /// Texto do botão «Localizar», conforme o sítio que vai abrir.
    func openHelp(_ p: Parcel) -> String {
        if case .fallback = destination(for: p), p.carrierKey == nil { return "Localizar no 17TRACK" }
        return "Localizar no site da transportadora (\(Self.carrierLabel(p)))"
    }

    /// Abre a encomenda no site da transportadora; só vai ao 17TRACK quando não se sabe qual é.
    func open(_ p: Parcel) {
        if case .fallback = destination(for: p), p.carrierKey != nil, allCarriers.isEmpty {
            // Transportadora menos comum: o site oficial vem na lista completa.
            Task {
                await fetchAllCarriers()
                go(to: destination(for: p), p)
            }
        } else {
            go(to: destination(for: p), p)
        }
    }

    private func go(to destination: CarrierLinks.Destination, _ p: Parcel) {
        if case .site = destination {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(p.code, forType: .string)
            onCodeCopied?(p)
        }
        NSWorkspace.shared.open(destination.url)
    }

    private func save() {
        if let data = try? JSONEncoder().encode(parcels) { UserDefaults.standard.set(data, forKey: key) }
    }

    /// Transportadora mais provável pelo formato do código.
    static func carrier(for code: String) -> String {
        let c = code.uppercased()
        if c.range(of: #"^[A-Z]{2}\d{9}PT$"#, options: .regularExpression) != nil { return "CTT" }
        if c.hasPrefix("1Z") { return "UPS" }
        if c.hasPrefix("TBA") { return "Amazon" }
        if c.range(of: #"^[A-Z]{2}\d{9}[A-Z]{2}$"#, options: .regularExpression) != nil { return "Correio internacional" }
        if c.range(of: #"^\d{10}$"#, options: .regularExpression) != nil { return "DHL" }
        if c.range(of: #"^\d{12}$|^\d{15}$"#, options: .regularExpression) != nil { return "FedEx" }
        if c.hasPrefix("YT") { return "YunExpress" }
        if c.hasPrefix("LP") || c.hasPrefix("UB") { return "AliExpress" }
        return "Encomenda"
    }

    static func describe(_ status: String) -> (String, String, Color) {
        switch status {
        case "InfoReceived": return ("Registada", "doc.text", .white.opacity(0.6))
        case "InTransit": return ("A caminho", "shippingbox.fill", Color(red: 0.45, green: 0.7, blue: 1))
        case "OutForDelivery": return ("Saiu para entrega", "box.truck.fill", Color(red: 1, green: 0.75, blue: 0.3))
        case "AvailableForPickup": return ("Pronta a levantar", "building.2.fill", Color(red: 1, green: 0.75, blue: 0.3))
        case "Delivered": return ("Entregue", "checkmark.seal.fill", Color(red: 0.4, green: 0.85, blue: 0.55))
        case "DeliveryFailure", "Exception": return ("Problema na entrega", "exclamationmark.triangle.fill", Color(red: 1, green: 0.4, blue: 0.4))
        case "Expired": return ("Sem novidades há muito", "clock", .white.opacity(0.5))
        case "NotFound": return ("Ainda sem informação", "questionmark.circle", .white.opacity(0.5))
        case "": return ("Sem dados", "shippingbox", .white.opacity(0.5))
        default: return ("Sem dados", "shippingbox", .white.opacity(0.5))
        }
    }

    // MARK: 17TRACK

    private var lastRefresh = Date.distantPast

    /// Ao abrir o separador: atualiza se a última consulta tiver mais de 5 minutos.
    func refreshIfStale() {
        if Date().timeIntervalSince(lastRefresh) > 300 { refresh() }
    }

    func refresh() {
        let pending = parcels.filter { $0.status != "Delivered" }.map(\.code)
        guard let token, !pending.isEmpty, !refreshing, !updatingKey else { return }
        refreshing = true
        lastRefresh = Date()
        refreshTask = Task {
            defer {
                if !Task.isCancelled {
                    refreshing = false
                    refreshTask = nil
                }
            }
            await refresh17Track(pending, token: token)
        }
    }

    private func refresh17Track(_ pending: [String], token: String) async {
        do {
            // Códigos ainda não registados no 17TRACK (ex.: adicionados antes de haver chave).
            let unregistered = parcels.filter { pending.contains($0.code) && $0.registered != true }.map(\.code)
            if !unregistered.isEmpty {
                await register(unregistered, token: token)
                guard !Task.isCancelled, trackingError == nil else { return }
                // O 17TRACK demora uns segundos a ir buscar os dados da transportadora.
                try? await Task.sleep(for: .seconds(4))
            }
            guard !Task.isCancelled, let json = await call("gettrackinfo", token: token, codes: pending),
                  let data = json["data"] as? [String: Any],
                  let accepted = data["accepted"] as? [[String: Any]] else { return }
            for r in (data["rejected"] as? [[String: Any]]) ?? [] {
                let code = ((r["error"] as? [String: Any])?["code"] as? NSNumber)?.intValue
                if code == -18019902, let n = r["number"] as? String, let i = parcels.firstIndex(where: { $0.code == n }) {
                    parcels[i].registered = false   // não registado: volta a registar na próxima consulta
                }
            }
            for item in accepted {
                guard let code = item["number"] as? String,
                      let i = parcels.firstIndex(where: { $0.code == code }),
                      let info = item["track_info"] as? [String: Any] else { continue }
                let status = ((info["latest_status"] as? [String: Any])?["status"] as? String) ?? ""
                let event = ((info["latest_event"] as? [String: Any])?["description"] as? String) ?? ""
                if let detected = (item["carrier"] as? NSNumber)?.intValue, detected > 0 {
                    parcels[i].carrierKey = detected
                }
                let old = parcels[i].status
                parcels[i].status = status
                parcels[i].lastEvent = event
                let providers = (info["tracking"] as? [String: Any])?["providers"] as? [[String: Any]] ?? []
                let iso = ISO8601DateFormatter()
                let events: [Event] = providers.flatMap { ($0["events"] as? [[String: Any]]) ?? [] }.map { e in
                    let t = (e["time_iso"] as? String).flatMap { iso.date(from: $0) }
                        ?? (e["time_utc"] as? String).flatMap { iso.date(from: $0) }
                    let loc = (e["location"] as? String) ?? ""
                    // Tradução para português, quando a transportadora a dá.
                    let pt = (e["description_translation"] as? [String: Any])?["description"] as? String
                    return Event(time: t, text: pt.flatMap { $0.isEmpty ? nil : $0 } ?? (e["description"] as? String) ?? "", location: loc)
                }
                .filter { !$0.text.isEmpty }
                .sorted { ($0.time ?? .distantPast) > ($1.time ?? .distantPast) }
                if !events.isEmpty { parcels[i].events = events }
                if let name = (providers.first?["provider"] as? [String: Any])?["name"] as? String, !name.isEmpty {
                    parcels[i].providerName = name
                }
                if let eta = (info["time_metrics"] as? [String: Any])?["estimated_delivery_date"] as? [String: Any] {
                    parcels[i].etaFrom = (eta["from"] as? String).flatMap { iso.date(from: $0) }
                    parcels[i].etaTo = (eta["to"] as? String).flatMap { iso.date(from: $0) }
                }
                parcels[i].updated = Date()
                if !old.isEmpty, old != status { onStatusChange?(parcels[i]) }
            }
            save()
            notchLog("encomendas: \(accepted.count) atualizadas")
        }
    }

    /// Regista os códigos e marca como registados só os que o 17TRACK aceitou
    /// (ou que já lá estavam). Os recusados ficam com o motivo, para se escolher a transportadora.
    @discardableResult
    private func register(_ codes: [String], token: String, carrier: Int? = nil) async -> Set<String> {
        let json = await call("register", token: token, codes: codes, carrier: carrier)
        guard !Task.isCancelled, self.token == token, let data = json?["data"] as? [String: Any] else { return [] }
        var ok = Set(((data["accepted"] as? [[String: Any]]) ?? []).compactMap { $0["number"] as? String })
        for r in (data["rejected"] as? [[String: Any]]) ?? [] {
            guard let n = r["number"] as? String, let i = parcels.firstIndex(where: { $0.code == n }) else { continue }
            let err = r["error"] as? [String: Any]
            let code = (err?["code"] as? NSNumber)?.intValue ?? 0
            // -18019901: já registado → conta como registado.
            if code == -18019901 { ok.insert(n); continue }
            parcels[i].lastEvent = code == -18019903
                ? "Transportadora não reconhecida: escolhe-a no menu 🚚"
                : "Recusado pelo 17TRACK (\(code))"
        }
        for n in ok { if let i = parcels.firstIndex(where: { $0.code == n }) { parcels[i].registered = true } }
        for n in codes where !ok.contains(n) { if let i = parcels.firstIndex(where: { $0.code == n }) { parcels[i].registered = false } }
        save()
        return ok
    }

    /// Muda a transportadora (o 17TRACK deixa mudar até 5 vezes por código).
    func setCarrier(_ p: Parcel, to newKey: Int?) {
        guard let i = parcels.firstIndex(where: { $0.code == p.code }) else { return }
        let old = parcels[i].carrierKey
        guard old != newKey else { return }
        parcels[i].carrierKey = newKey
        parcels[i].events = nil
        parcels[i].status = ""
        parcels[i].lastEvent = ""
        parcels[i].providerName = nil
        save()
        notchLog("encomendas: transportadora \(Self.carrierName(old) ?? "auto") → \(Self.carrierName(newKey) ?? "auto")")
        guard let token, let newKey else { lastRefresh = .distantPast; refresh(); return }
        let code = p.code
        let registered = parcels[i].registered == true
        Task {
            if registered, let old {
                _ = await post("changecarrier", token: token, body: [["number": code, "carrier_old": old, "carrier_new": newKey]])
            } else {
                await register([code], token: token, carrier: newKey)
            }
            try? await Task.sleep(for: .seconds(4))
            lastRefresh = .distantPast
            refresh()
        }
    }

    private func call(_ endpoint: String, token: String, codes: [String], carrier: Int? = nil) async -> [String: Any]? {
        // No registo pede os eventos em português (sem tradução paga: cai na língua da transportadora).
        let body: [[String: Any]] = codes.map { code in
            var item: [String: Any] = ["number": code]
            if endpoint == "register" {
                item["lang"] = "pt"
                item["translation_mode"] = "UseDefaultLang"
            }
            if let carrier = carrier ?? parcels.first(where: { $0.code == code })?.carrierKey,
               endpoint == "register" || endpoint == "gettrackinfo" {
                item["carrier"] = carrier
            }
            return item
        }
        return await post(endpoint, token: token, body: body)
    }

    private func post(_ endpoint: String, token: String, body: [[String: Any]]) async -> [String: Any]? {
        guard !Task.isCancelled, token == self.token,
              let url = URL(string: "https://api.17track.net/track/v2.4/\(endpoint)") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(token, forHTTPHeaderField: "17token")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        req.timeoutInterval = 15
        do {
            let (data, response) = try await URLSession.shared.data(for: req, delegate: ParcelRedirectPolicy())
            guard !Task.isCancelled, token == self.token else { return nil }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let code = json["code"] as? Int, code == 0 else {
                trackingError = "O 17TRACK recusou o pedido. Verifica a chave e a quota da conta."
                return nil
            }
            trackingError = nil
            return json
        } catch {
            guard !Task.isCancelled, token == self.token else { return nil }
            trackingError = "Não foi possível consultar o 17TRACK. Tenta novamente mais tarde."
            return nil
        }
    }
}

/// Não reencaminhar o cabeçalho 17token para outro endereço.
private final class ParcelRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
