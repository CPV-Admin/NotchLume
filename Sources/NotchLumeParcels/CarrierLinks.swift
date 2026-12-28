import Foundation

/// Onde se segue uma encomenda no site da própria transportadora.
/// Os dados ao vivo continuam a vir do 17TRACK; isto é só para o botão «Localizar».
public enum CarrierLinks {
    public enum Destination: Equatable, Sendable {
        /// Página da transportadora já com a encomenda.
        case direct(URL)
        /// Site da transportadora, onde é preciso colar o código.
        case site(URL)
        /// Transportadora desconhecida: 17TRACK.
        case fallback(URL)

        public var url: URL {
            switch self { case .direct(let u), .site(let u), .fallback(let u): return u }
        }
    }

    /// Links em que se confirmou que a página recebe o código (dezembro de 2026). {c} = código.
    private static let direct: [Int: String] = [
        16101: "https://appserver.ctt.pt/CustomerArea/PublicArea_Detail?ObjectCodeInput={c}&SearchInput={c}",
        100114: "https://www.cttexpress.com/localizador-de-envios/?sc={c}",
        100204: "https://tracking.dpd.pt/track-and-trace?reference={c}",
        190008: "https://www.yuntrack.com/parcelTracking?id={c}",
        100598: "https://www.inpost.pt/seguimento-do-envio/?parcelNumber={c}",
        // A página portuguesa da GLS ignora o código; a internacional preenche-o.
        100316: "https://gls-group.eu/EU/en/parcel-tracking?match={c}",
        100646: "https://gls-group.eu/EU/en/parcel-tracking?match={c}",
        100005: "https://gls-group.eu/EU/en/parcel-tracking?match={c}",
        101109: "https://gls-group.eu/EU/en/parcel-tracking?match={c}",
        100002: "https://www.ups.com/track?loc=pt_PT&tracknum={c}",
        100001: "https://www.dhl.com/pt-pt/home/tracking.html?tracking-id={c}&submit=1",
        100003: "https://www.fedex.com/fedextrack/?trknbr={c}",
        100004: "https://www.tnt.com/express/pt_pt/site/shipping-tools/tracking.html?searchType=con&cons={c}",
        100048: "https://s.correosexpress.com/SeguimientoSinCP/search?request_locale=es_ES&shippingNumber={c}",
        100273: "https://www.chronopost.fr/tracking-no-cms/suivi-page?listeNumerosLT={c}",
        100304: "https://www.mondialrelay.fr/suivi-de-colis?numeroExpedition={c}",
        11031: "https://www.royalmail.com/track-your-item#/tracking-results/{c}",
        101020: "https://vintedgo.com/en/tracking/{c}",
        190271: "https://global.cainiao.com/newDetail.htm?mailNoList={c}",
        190094: "https://track.4px.com/#/result/0/{c}",
        190012: "https://track.yw56.com.cn/en/querydel?nums={c}",
    ]

    /// Páginas de seguimento melhores do que a página inicial, mas onde se tem de colar o código.
    private static let trackingPages: [Int: String] = [
        100363: "https://www.vaspexpresso.pt/pt/geral/track-and-trace/",
        6051: "https://www.laposte.fr/outils/suivre-vos-envois",
        7041: "https://www.dhl.de/de/privatkunden/pakete-empfangen/verfolgen.html",
    ]

    public static func destination(code raw: String, carrierKey: Int?, officialSite: String? = nil) -> Destination {
        let code = raw.uppercased().filter { $0.isLetter || $0.isNumber }
        var key = carrierKey ?? guessedKey(code)
        // Os códigos portugueses da CTT Expresso (XX999999999PT) seguem-se no site dos CTT.
        if key == 100114, matches(code, #"^[A-Z]{2}\d{9}PT$"#) { key = 16101 }
        if let key, let template = direct[key], let url = fill(template, with: trimmed(code, for: key)) { return .direct(url) }
        if let key, let page = trackingPages[key], let url = URL(string: page) { return .site(url) }
        if let url = webURL(officialSite) { return .site(url) }
        return .fallback(fill("https://t.17track.net/pt#nums={c}", with: code) ?? URL(string: "https://t.17track.net/pt")!)
    }

    /// Só aceita endereços da web (a lista das transportadoras vem de fora).
    public static func webURL(_ text: String?) -> URL? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: text), let host = url.host, !host.isEmpty,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    /// Só formatos que não deixam dúvidas sobre a transportadora.
    private static func guessedKey(_ code: String) -> Int? {
        if matches(code, #"^[A-Z]{2}\d{9}PT$"#) { return 16101 }
        if matches(code, #"^1Z[A-Z0-9]{16}$"#) { return 100002 }
        if matches(code, #"^YT\d{16}$"#) { return 190008 }
        return nil
    }

    /// A DPD só encontra a encomenda sem a letra de controlo que vem na etiqueta.
    private static func trimmed(_ code: String, for key: Int) -> String {
        key == 100204 && matches(code, #"^\d{14}[A-Z]$"#) ? String(code.dropLast()) : code
    }

    private static func matches(_ code: String, _ pattern: String) -> Bool {
        code.range(of: pattern, options: .regularExpression) != nil
    }

    private static let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")

    private static func fill(_ template: String, with code: String) -> URL? {
        guard !code.isEmpty, let safe = code.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: template.replacingOccurrences(of: "{c}", with: safe))
    }
}
