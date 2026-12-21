import Combine
import Foundation

/// Letras sincronizadas do LRCLIB (lrclib.net, grátis e sem conta).
/// Só envia o título, o artista, o álbum e a duração da música que está a tocar.
@MainActor
final class LyricsService: ObservableObject {
    struct Line: Equatable {
        let time: Double
        let text: String
    }

    enum State: Equatable {
        case idle
        case loading
        case synced([Line])
        case plain([String])
        case notFound
        case failed
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var trackKey: String?

    private let nowPlaying: NowPlayingService
    private var cache: [String: State] = [:]
    private var task: Task<Void, Never>?
    private var cancellable: AnyCancellable?
    var enabled = true { didSet { if enabled { update() } } }

    init(nowPlaying: NowPlayingService) {
        self.nowPlaying = nowPlaying
        cancellable = nowPlaying.$sources
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.update() }
    }

    private func key(_ s: NowPlayingSnapshot) -> String {
        "\(s.title.lowercased())|\(s.artist.lowercased())"
    }

    private func update() {
        guard enabled, let s = nowPlaying.snapshot, !s.title.isEmpty else { return }
        let k = key(s)
        guard k != trackKey else { return }
        trackKey = k
        task?.cancel()
        if let cached = cache[k] {
            state = cached
            return
        }
        state = .loading
        let title = s.title, artist = s.artist, album = s.album, duration = s.duration
        var ytBrowser: String?
        if case .youTubeMusic(let b)? = WebPlayerControl.target(for: s) { ytBrowser = b }
        let browser = ytBrowser
        task = Task { [weak self] in
            // Espera um pouco: ao saltar várias músicas seguidas só pede a última.
            try? await Task.sleep(nanoseconds: 400_000_000)
            if Task.isCancelled { return }
            var result = await Self.fetch(title: title, artist: artist, album: album, duration: duration)
            // Última tentativa: a letra que o YouTube Music mostra na própria página.
            if result == .notFound, let browser, let yt = await WebPlayerControl.youTubeMusicLyrics(browser: browser, title: Self.cleaned(title), artist: artist),
               yt.title.isEmpty || yt.title.lowercased().contains(Self.cleaned(title).lowercased()) || Self.cleaned(title).lowercased().contains(yt.title.lowercased()) {
                let lines = yt.text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
                result = duration > 30 ? Self.estimated(lines, duration: duration, intro: Self.intro(for: k)) : .plain(lines)
            }
            if Task.isCancelled { return }
            if case .synced(let l) = result { result = .synced(Self.wrapped(l)) }
            guard let self else { return }
            if result != .failed { self.cache[k] = result }
            if self.trackKey == k { self.state = result }
            notchLog("letra: \(title) [\(artist) / \(album) / \(Int(duration))s] — \(Self.describe(result))")
        }
    }

    /// Quebra as linhas compridas em duas ou três partes equilibradas (cada uma com o seu tempo,
    /// repartido pelo tamanho), para caberem na largura do notch sem serem cortadas.
    static func wrapped(_ lines: [Line], maxChars: Int = 34) -> [Line] {
        var out: [Line] = []
        for (i, line) in lines.enumerated() {
            let words = line.text.split(separator: " ").map(String.init)
            guard line.text.count > maxChars, words.count > 1 else { out.append(line); continue }
            let parts = Int((Double(line.text.count) / Double(maxChars)).rounded(.up))
            let target = Double(line.text.count) / Double(parts)
            var chunks: [String] = [], cur = ""
            for w in words {
                let next = cur.isEmpty ? w : cur + " " + w
                if !cur.isEmpty, Double(next.count) > target + 3, chunks.count < parts - 1 {
                    chunks.append(cur); cur = w
                } else { cur = next }
            }
            if !cur.isEmpty { chunks.append(cur) }
            let end = i + 1 < lines.count ? lines[i + 1].time : line.time + 6
            let span = min(max(end - line.time, 1), 8)
            let total = Double(chunks.reduce(0) { $0 + $1.count })
            var done = 0.0
            for c in chunks {
                out.append(Line(time: line.time + span * done / total, text: c))
                done += Double(c.count)
            }
        }
        return out
    }

    /// Segundos de introdução por música ("título|artista" em minúsculas), em
    /// ~/Library/Application Support/NotchLume/intros.json, ex.: {"gucci & chanel|pursy": 25}.
    static func intro(for key: String) -> Double? {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NotchLume/intros.json")
        guard let d = try? Data(contentsOf: url),
              let m = (try? JSONSerialization.jsonObject(with: d)) as? [String: Double] else { return nil }
        return m[key]
    }

    /// Letra sem tempos → tempos estimados: reparte a duração pelas linhas, pesando o tamanho de cada uma
    /// e dando uma pausa extra entre estrofes. Deixa ~6 % no início e ~4 % no fim (intro/outro).
    static func estimated(_ raw: [String], duration: Double, intro: Double? = nil) -> State {
        var items: [(text: String, weight: Double)] = []
        var gap = 0.0
        for l in raw {
            if l.isEmpty { gap = 14; continue }
            items.append((l, Double(max(l.count, 10)) + gap))
            gap = 0
        }
        guard items.count >= 3 else { return .plain(raw) }
        let total = items.reduce(0) { $0 + $1.weight }
        let start = intro ?? duration * 0.06, span = max(duration * 0.96 - start, 10)
        var t = start, out: [Line] = []
        for it in items {
            out.append(Line(time: t, text: it.text))
            t += span * it.weight / total
        }
        return .synced(out)
    }

    private static func describe(_ s: State) -> String {
        switch s {
        case .synced(let l): return "\(l.count) linhas sincronizadas"
        case .plain(let l): return "\(l.count) linhas sem tempos"
        case .notFound: return "não encontrada"
        case .failed: return "erro"
        default: return "—"
        }
    }

    // MARK: Rede

    private static func cleaned(_ title: String) -> String {
        // "Música (feat. X) - Remastered 2011" → "Música"
        var t = title
        for sep in [" (feat", " [feat", " (with", " - Remaster", " - remaster", " (Remaster", " - Live", " (Official", " [Official"] {
            if let r = t.range(of: sep) { t = String(t[..<r.lowerBound]) }
        }
        return t.trimmingCharacters(in: .whitespaces)
    }

    private static func fetch(title: String, artist: String, album: String, duration: Double) async -> State {
        let session = URLSession.shared
        func request(_ path: String, _ items: [URLQueryItem]) async -> Any? {
            var c = URLComponents(string: "https://lrclib.net/api/\(path)")!
            // O URLComponents deixa "&", "+" e "=" por escapar nos valores ("Gucci & Chanel" ficava só "Gucci").
            let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            c.percentEncodedQuery = items.map {
                ($0.name.addingPercentEncoding(withAllowedCharacters: safe) ?? "") + "="
                    + (($0.value ?? "").addingPercentEncoding(withAllowedCharacters: safe) ?? "")
            }.joined(separator: "&")
            var r = URLRequest(url: c.url!)
            r.timeoutInterval = 8
            r.setValue("NotchLume/1.0", forHTTPHeaderField: "User-Agent")
            guard let (data, resp) = try? await session.data(for: r),
                  let http = resp as? HTTPURLResponse else { return nil }
            if http.statusCode == 404 { return NSNull() }
            guard http.statusCode == 200 else { return nil }
            return try? JSONSerialization.jsonObject(with: data)
        }

        let name = cleaned(title)
        var items = [URLQueryItem(name: "track_name", value: name), URLQueryItem(name: "artist_name", value: artist)]
        if !album.isEmpty { items.append(URLQueryItem(name: "album_name", value: album)) }
        if duration > 0 { items.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded())))) }

        var failed = false
        // 1) Correspondência exata.
        let exact = await request("get", items)
        if exact == nil { failed = true }
        if let o = exact as? [String: Any], let s = parse(o) { return s }

        // 2) Procura, e escolhe a de duração mais próxima que tenha tempos.
        let found = await request("search", [URLQueryItem(name: "track_name", value: name),
                                             URLQueryItem(name: "artist_name", value: artist)])
        if found == nil { failed = true }
        if let list = found as? [[String: Any]], !list.isEmpty {
            let sorted = list.sorted { a, b in
                let sa = (a["syncedLyrics"] as? String)?.isEmpty == false, sb = (b["syncedLyrics"] as? String)?.isEmpty == false
                if sa != sb { return sa }
                let da = abs(((a["duration"] as? NSNumber)?.doubleValue ?? 0) - duration)
                let db = abs(((b["duration"] as? NSNumber)?.doubleValue ?? 0) - duration)
                return da < db
            }
            for o in sorted { if let s = parse(o) { return s } }
        }

        // 3) Pesquisa livre com o primeiro artista (os títulos/artistas das plataformas nem sempre batem certo).
        let first = artist.components(separatedBy: CharacterSet(charactersIn: ",&;")).first?
            .replacingOccurrences(of: " feat.", with: "").trimmingCharacters(in: .whitespaces) ?? artist
        let loose = await request("search", [URLQueryItem(name: "q", value: "\(name) \(first)")])
        if loose == nil { failed = true }
        if let list = loose as? [[String: Any]] {
            let wanted = name.lowercased()
            let close = list.filter { (($0["trackName"] as? String) ?? "").lowercased().contains(wanted) }
            let ranked = close.sorted {
                abs((($0["duration"] as? NSNumber)?.doubleValue ?? 0) - duration) < abs((($1["duration"] as? NSNumber)?.doubleValue ?? 0) - duration)
            }
            for o in ranked where duration <= 0 || abs(((o["duration"] as? NSNumber)?.doubleValue ?? 0) - duration) < 6 {
                if let s = parse(o) { return s }
            }
        }

        // 4) Segunda fonte: NetEase Cloud Music (sem conta nem chave), só se o LRCLIB não tiver.
        if let n = await netease(title: name, artist: first, duration: duration) { return n }
        return failed ? .failed : .notFound
    }

    /// Procura a faixa no NetEase e devolve a letra sincronizada, se existir e a duração bater certo.
    private static func netease(title: String, artist: String, duration: Double) async -> State? {
        func post(_ url: String, _ body: String?) async -> [String: Any]? {
            var r = URLRequest(url: URL(string: url)!)
            r.timeoutInterval = 8
            r.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            r.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
            if let body { r.httpMethod = "POST"; r.httpBody = body.data(using: .utf8) }
            guard let (data, resp) = try? await URLSession.shared.data(for: r),
                  (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let q = "\(title) \(artist)".addingPercentEncoding(withAllowedCharacters: safe) ?? ""
        guard let res = await post("https://music.163.com/api/search/get", "s=\(q)&type=1&limit=8&offset=0"),
              let songs = (res["result"] as? [String: Any])?["songs"] as? [[String: Any]] else { return nil }
        let wanted = title.lowercased()
        for song in songs {
            guard let id = song["id"] as? Int,
                  ((song["name"] as? String) ?? "").lowercased().contains(wanted) else { continue }
            let secs = ((song["duration"] as? NSNumber)?.doubleValue ?? 0) / 1000
            if duration > 0, abs(secs - duration) > 6 { continue }
            guard let l = await post("https://music.163.com/api/song/lyric?id=\(id)&lv=1&kv=1&tv=-1", nil),
                  let text = (l["lrc"] as? [String: Any])?["lyric"] as? String else { continue }
            let lines = parseLRC(text).filter { !$0.text.isEmpty }
            if lines.count >= 5 { return .synced(lines) }
        }
        return nil
    }

    private static func parse(_ o: [String: Any]) -> State? {
        if (o["instrumental"] as? Bool) == true { return .plain(["♪ Instrumental ♪"]) }
        if let synced = o["syncedLyrics"] as? String, !synced.isEmpty {
            let lines = parseLRC(synced)
            if !lines.isEmpty { return .synced(lines) }
        }
        if let plain = o["plainLyrics"] as? String, !plain.isEmpty {
            return .plain(plain.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) })
        }
        return nil
    }

    /// "[01:23.45] texto" (pode ter várias marcas de tempo por linha).
    static func parseLRC(_ text: String) -> [Line] {
        var out: [Line] = []
        let regex = try! NSRegularExpression(pattern: #"\[(\d+):(\d+(?:[.:]\d+)?)\]"#)
        for raw in text.components(separatedBy: .newlines) {
            let ns = raw as NSString
            let matches = regex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
            guard let last = matches.last else { continue }
            let body = ns.substring(from: last.range.location + last.range.length).trimmingCharacters(in: .whitespaces)
            for m in matches {
                let min = Double(ns.substring(with: m.range(at: 1))) ?? 0
                let sec = Double(ns.substring(with: m.range(at: 2)).replacingOccurrences(of: ":", with: ".")) ?? 0
                out.append(Line(time: min * 60 + sec, text: body))
            }
        }
        return out.sorted { $0.time < $1.time }
    }
}
