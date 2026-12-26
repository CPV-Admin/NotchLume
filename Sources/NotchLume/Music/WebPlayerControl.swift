import AppKit

/// Controla o YouTube Music (app web do Brave/Chrome/Edge) carregando nos botões da própria página.
///
/// Porquê: o macOS vê a app web como fonte própria, mas o browser entrega os comandos do sistema
/// (play/pausa, faixas) à sessão de media ativa dele, que pode ser um vídeo noutro separador.
/// Pela página não há confusão possível. Precisa de "Permitir JavaScript a partir de Eventos Apple"
/// no browser (Ver ▸ Programador) e da autorização de Automação do macOS.
enum WebPlayerControl {
    private static let queue = DispatchQueue(label: "notchlume.webplayer")

    private static let browsers: [(prefix: String, app: String)] = [
        ("com.brave.Browser", "Brave Browser"),
        ("com.google.Chrome", "Google Chrome"),
        ("com.microsoft.edgemac", "Microsoft Edge"),
        ("com.vivaldi.Vivaldi", "Vivaldi"),
    ]

    enum Target {
        /// App web do YouTube Music.
        case youTubeMusic(browser: String)
        /// Vídeo/áudio num separador normal do browser (encontrado pelo título).
        case tab(browser: String, title: String)
    }

    static func target(for source: NowPlayingSnapshot?) -> Target? {
        guard let source, let bundle = source.bundleID else { return nil }
        if (source.displayName ?? "").localizedCaseInsensitiveContains("YouTube Music"),
           let b = browsers.first(where: { bundle.hasPrefix($0.prefix + ".app.") || bundle == $0.prefix }) {
            return .youTubeMusic(browser: b.app)
        }
        if let b = browsers.first(where: { bundle == $0.prefix }) {
            return .tab(browser: b.app, title: source.title)
        }
        return nil
    }

    /// JavaScript para um separador normal: mexe no vídeo/áudio da página.
    private static func tabJS(_ command: MediaCommand) -> String {
        let media = "var m=[...document.querySelectorAll('video,audio')].find(x=>x.currentSrc&&x.readyState>0);"
        switch command {
        case .togglePlayPause: return media + "if(m){m.paused?m.play():m.pause();'ok'}else{'sem media'}"
        case .next: return "var b=document.querySelector('.ytp-next-button');if(b&&b.offsetParent){b.click();'ok'}else{'sem botão'}"
        case .previous: return media + "if(m){m.currentTime=0;'ok'}else{'sem media'}"
        case .seek(let s): return media + String(format: "if(m){m.currentTime=%.2f;'ok'}else{'sem media'}", s)
        case .shuffle, .repeatMode: return "'sem botão'"
        }
    }

    /// Envia o comando à página. `done(true)` se a página o recebeu.
    static func send(_ command: MediaCommand, to target: Target, done: @escaping @MainActor (Bool, String) -> Void) {
        queue.async {
            var ok = false, message = "sem separador"
            do {
                switch target {
                case .youTubeMusic(let browser):
                    if let r = try runInYouTubeMusic(browser, musicJS(command)) { message = r }
                case .tab(let browser, let title):
                    if let r = try runInTab(browser, title: title, tabJS(command)) { message = r }
                }
                ok = message == "ok"
            } catch { message = error.localizedDescription }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(ok, message) } }
        }
    }

    private static func runInYouTubeMusic(_ browser: String, _ js: String) throws -> String? {
        for page in try pages(browser) where page.url.contains("music.youtube.com") { return try page.run(js) }
        return nil
    }

    /// Procura o separador pelo título da faixa (o YouTube põe "Título - YouTube"); se não houver,
    /// tenta os separadores com vídeo/áudio. O YouTube Music nunca é tocado aqui.
    private static func runInTab(_ browser: String, title: String, _ js: String) throws -> String? {
        let others = try pages(browser).filter { !$0.url.contains("music.youtube.com") }
        let key = String(title.prefix(40))
        if !key.isEmpty, let page = others.first(where: { $0.title.localizedCaseInsensitiveContains(key) }) { return try page.run(js) }
        for page in others where (try? page.run(js)) == "ok" { return "ok" }
        return nil
    }

    private static func pages(_ browser: String) throws -> [BrowserPage] {
        guard let bundle = browsers.first(where: { $0.app == browser })?.prefix else { return [] }
        return try BrowserPage.all(bundleID: bundle)
    }

    // MARK: Próximas músicas

    struct Queue: Decodable, Equatable, Sendable {
        enum Part: String, Codable, Sendable { case playlist, again, suggested }
        struct Item: Codable, Equatable, Sendable { var title: String; var artist: String; var time: String; var part: Part }
        /// Título da faixa que a página tem como atual.
        var current: String
        /// NONE, ALL ou ONE.
        var `repeat`: String
        var next: [Item]
    }

    enum QueueResult: Equatable, Sendable { case ok(Queue), noPage, failed(String) }

    /// A fila que o YouTube Music tem, já pela ordem em que vai tocar (com o aleatório incluído).
    static func upNext(browser: String) async -> QueueResult {
        await withCheckedContinuation { cont in
            queue.async {
                do {
                    guard let out = try runInYouTubeMusic(browser, queueJS) else { return cont.resume(returning: .noPage) }
                    guard let q = try? JSONDecoder().decode(Queue.self, from: Data(out.utf8)) else { return cont.resume(returning: .failed("")) }
                    cont.resume(returning: .ok(q))
                } catch {
                    notchLog("fila: \(error.localizedDescription)")
                    cont.resume(returning: .failed(error.localizedDescription))
                }
            }
        }
    }

    /// Põe a tocar uma música da fila (`index` conta a partir da que vem a seguir), carregando no botão dela na página.
    /// Se a fila mudou entretanto, procura-a pelo nome; nunca toca outra no lugar dela.
    static func play(_ item: Queue.Item, at index: Int, browser: String) async -> Bool {
        guard let data = try? JSONEncoder().encode([item.title, item.artist]), let wanted = String(data: data, encoding: .utf8) else { return false }
        let js = playJS.replacingOccurrences(of: "__INDEX__", with: "\(index)").replacingOccurrences(of: "__WANTED__", with: wanted)
        return await withCheckedContinuation { cont in
            queue.async {
                let out = (try? runInYouTubeMusic(browser, js)) ?? nil
                notchLog("fila: tocar a \(index + 1).ª — \(out ?? "sem resposta")")
                cont.resume(returning: out == "ok")
            }
        }
    }

    /// Cada linha da fila pode trazer duas versões da mesma faixa (música e vídeo): conta uma só vez,
    /// com a versão que estiver à vista.
    private static let rowsJS = #"""
var q=document.querySelector('ytmusic-player-queue');
var rows=[],seen=new Map();
if(q)q.querySelectorAll('ytmusic-player-queue-item').forEach(function(e){
var r=e.closest('ytmusic-playlist-panel-video-wrapper-renderer')||e;
if(!seen.has(r)){seen.set(r,[]);rows.push(seen.get(r));}seen.get(r).push(e);});
function sel(l){return l.find(function(e){return e.hasAttribute('selected')});}
function txt(e,s){var x=e.querySelector(s);return x?x.textContent.replace(/\s+/g,' ').trim():'';}
function pick(l){return sel(l)||l.find(function(e){return getComputedStyle(e.parentElement).display!=='none'})||l[0];}
function item(l){var e=pick(l);return{title:txt(e,'.song-title'),artist:txt(e,'.byline'),time:txt(e,'.duration')};}
var bar=document.querySelector('ytmusic-player-bar'),repeat=(bar&&bar.getAttribute('repeat-mode'))||'NONE';
function auto(l){return !!l[0].closest('#automix-contents');}
function shown(l){var c=l[0].closest('#automix-contents');return !c||getComputedStyle(c).display!=='none';}
var at=rows.findIndex(function(l){return !!sel(l)}),up=[];
function add(list,part){list.forEach(function(l){up.push({row:l,part:part})});}
if(at>=0){
var rest=rows.slice(at+1).filter(shown);
add(rest.filter(function(l){return !auto(l)}).slice(0,200),'playlist');
if(repeat==='ALL'&&!auto(rows[at]))add(rows.slice(0,at+1).slice(0,200),'again');
else add(rest.filter(auto).slice(0,30),'suggested');
}
"""#

    /// `up` são as próximas pela ordem em que vão tocar: o resto da playlist e, a seguir, a playlist outra vez
    /// (a repetir tudo) ou as sugestões do YouTube Music, que só tocam quando ela acaba.
    private static let queueJS = "(function(){" + rowsJS + #"""

return JSON.stringify({current:at<0?'':item(rows[at]).title,repeat:repeat,next:up.map(function(u){var i=item(u.row);i.part=u.part;return i;})});
})()
"""#

    private static let playJS = "(function(){" + rowsJS + #"""

if(at<0)return 'sem fila';
var want=__WANTED__;
function same(u){var i=u&&item(u.row);return !!i&&i.title===want[0]&&i.artist===want[1];}
var u=same(up[__INDEX__])?up[__INDEX__]:up.find(same);if(!u)return 'a fila mudou';
var b=pick(u.row).querySelector('#play-button');if(!b)return 'sem botão';
b.click();return 'ok';
})()
"""#

    /// Letra que o próprio YouTube Music mostra para a faixa aberta (pedida pela sessão da página).
    /// Devolve o título da faixa na página e o texto, para confirmar que é a música certa.
    static func youTubeMusicLyrics(browser: String, title: String, artist: String) async -> (title: String, text: String)? {
        func quoted(_ v: String) -> String {
            (try? JSONSerialization.data(withJSONObject: [v], options: []))
                .flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
        }
        let js = lyricsJS
            .replacingOccurrences(of: "__TITLE__", with: quoted(title))
            .replacingOccurrences(of: "__ARTIST__", with: quoted(artist.components(separatedBy: CharacterSet(charactersIn: ",&")).first?.trimmingCharacters(in: .whitespaces) ?? artist))
        return await withCheckedContinuation { cont in
            queue.async {
                guard let out = try? runInYouTubeMusic(browser, js), let data = out.data(using: .utf8),
                      let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      let text = o["lyrics"] as? String, !text.isEmpty else { return cont.resume(returning: nil) }
                cont.resume(returning: ((o["title"] as? String) ?? "", text))
            }
        }
    }

    private static let lyricsJS = #"""
(function(){try{
var h=document.documentElement.innerHTML;var km=h.match(/"INNERTUBE_API_KEY":"([^"]+)"/),vm=h.match(/"INNERTUBE_CLIENT_VERSION":"([^"]+)"/);
var key=km&&km[1],ctx=vm&&{client:{clientName:'WEB_REMIX',clientVersion:vm[1],hl:'pt'}};
var q=__TITLE__+' '+__ARTIST__;
function post(p,b){var x=new XMLHttpRequest();x.open('POST','/youtubei/v1/'+p+'?key='+key+'&prettyPrint=false',false);x.setRequestHeader('Content-Type','application/json');x.send(JSON.stringify(b));return JSON.parse(x.responseText);}
var sr=post('search',{context:ctx,query:q,params:'EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D'});
var T=__TITLE__.toLowerCase(),A=__ARTIST__.toLowerCase();
function flat(o){var out=[];(function w(x){if(!x||typeof x!=='object')return;if(typeof x.text==='string')out.push(x.text);for(var k in x)w(x[k]);})(o);return out.join(' ').toLowerCase();}
function find(o){if(!o||typeof o!=='object')return null;if(o.musicResponsiveListItemRenderer){var r=o.musicResponsiveListItemRenderer,d=r.playlistItemData,t=flat(r.flexColumns);if(d&&d.videoId&&t.indexOf(T)>=0&&(!A||t.indexOf(A)>=0))return d.videoId;}for(var k in o){var f=find(o[k]);if(f)return f;}return null;}
var vid=find(sr);if(!vid)return JSON.stringify({e:'sem resultado'});
var n=post('next',{context:ctx,videoId:vid,isAudioOnly:true});
var tabs=n.contents.singleColumnMusicWatchNextResultsRenderer.tabbedRenderer.watchNextTabbedResultsRenderer.tabs;
var id=null;for(var i=0;i<tabs.length;i++){var t=tabs[i].tabRenderer;var b=t&&t.endpoint&&t.endpoint.browseEndpoint;if(b&&/^MPLY/.test(b.browseId))id=b.browseId;}
if(!id)return JSON.stringify({e:'sem separador de letra'});
var r=post('browse',{context:ctx,browseId:id});
var s=JSON.stringify(r);var m=r.contents&&r.contents.sectionListRenderer&&r.contents.sectionListRenderer.contents[0].musicDescriptionShelfRenderer;
if(!m)return JSON.stringify({e:'sem letra',raw:s.slice(0,300)});
var txt=m.description.runs.map(function(x){return x.text}).join('');
var pt=document.querySelector('ytmusic-player-bar .title');return JSON.stringify({vid:vid,title:pt?pt.textContent:'',lyrics:txt,src:m.footer&&m.footer.runs?m.footer.runs.map(function(x){return x.text}).join(''):''});
}catch(e){return JSON.stringify({e:String(e)})}})()
"""#

    private static func musicJS(_ command: MediaCommand) -> String {
        switch command {
        case .togglePlayPause: return "var b=document.querySelector('#play-pause-button');if(b){b.click();'ok'}else{'sem botão'}"
        case .next: return "var b=document.querySelector('ytmusic-player-bar .next-button');if(b){b.click();'ok'}else{'sem botão'}"
        case .previous: return "var b=document.querySelector('ytmusic-player-bar .previous-button');if(b){b.click();'ok'}else{'sem botão'}"
        case .seek(let s): return String(format: "var v=document.querySelector('video');if(v){v.currentTime=%.2f;'ok'}else{'sem vídeo'}", s)
        case .shuffle: return "var b=document.querySelector('ytmusic-player-bar .shuffle');if(b){b.click();'ok'}else{'sem botão'}"
        case .repeatMode: return "var b=document.querySelector('ytmusic-player-bar .repeat');if(b){b.click();'ok'}else{'sem botão'}"
        }
    }
}
