import Foundation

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

    private static func appleScriptString(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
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

    static func send(_ command: MediaCommand, to target: Target, done: @escaping @MainActor (Bool, String) -> Void) {
        switch target {
        case .youTubeMusic(let browser): send(command, browser: browser, done: done)
        case .tab(let browser, let title):
            let js = appleScriptString(tabJS(command))
            // Procura o separador pelo título da faixa (o YouTube põe "Título - YouTube"); se não houver,
            // tenta os separadores com vídeo/áudio. O YouTube Music nunca é tocado aqui.
            let key = appleScriptString(String(title.prefix(40)))
            let source = """
            tell application "\(browser)"
                if "\(key)" is not "" then
                    repeat with w in windows
                        repeat with t in tabs of w
                            if URL of t does not contain "music.youtube.com" and title of t contains "\(key)" then
                                return (execute t javascript "\(js)")
                            end if
                        end repeat
                    end repeat
                end if
                repeat with w in windows
                    repeat with t in tabs of w
                        if URL of t does not contain "music.youtube.com" then
                            set r to (execute t javascript "\(js)")
                            if r is "ok" then return r
                        end if
                    end repeat
                end repeat
                return "sem separador"
            end tell
            """
            run(source, done: done)
        }
    }

    /// Letra que o próprio YouTube Music mostra para a faixa aberta (pedida pela sessão da página).
    /// Devolve o título da faixa na página e o texto, para confirmar que é a música certa.
    static func youTubeMusicLyrics(browser: String, title: String, artist: String) async -> (title: String, text: String)? {
        func quoted(_ v: String) -> String {
            (try? JSONSerialization.data(withJSONObject: [v], options: []))
                .flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
        }
        let js = appleScriptString(lyricsJS
            .replacingOccurrences(of: "__TITLE__", with: quoted(title))
            .replacingOccurrences(of: "__ARTIST__", with: quoted(artist.components(separatedBy: CharacterSet(charactersIn: ",&")).first?.trimmingCharacters(in: .whitespaces) ?? artist)))
        let source = """
        tell application "\(browser)"
            repeat with w in windows
                repeat with t in tabs of w
                    if URL of t contains "music.youtube.com" then
                        return (execute t javascript "\(js)")
                    end if
                end repeat
            end repeat
            return "{}"
        end tell
        """
        return await withCheckedContinuation { cont in
            queue.async {
                var error: NSDictionary?
                let out = NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue ?? ""
                guard error == nil, let data = out.data(using: .utf8),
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

    private static func run(_ source: String, done: @escaping @MainActor (Bool, String) -> Void) {
        queue.async {
            var error: NSDictionary?
            let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
            let text = result?.stringValue ?? ""
            let message = error.map { ($0[NSAppleScript.errorMessage] as? String) ?? "erro \($0[NSAppleScript.errorNumber] ?? "")" } ?? text
            let ok = error == nil && text == "ok"
            DispatchQueue.main.async { MainActor.assumeIsolated { done(ok, message) } }
        }
    }

    /// Envia o comando à página. `done(true)` se a página o recebeu.
    private static func send(_ command: MediaCommand, browser: String, done: @escaping @MainActor (Bool, String) -> Void) {
        let js: String
        switch command {
        case .togglePlayPause: js = "var b=document.querySelector('#play-pause-button');if(b){b.click();'ok'}else{'sem botão'}"
        case .next: js = "var b=document.querySelector('ytmusic-player-bar .next-button');if(b){b.click();'ok'}else{'sem botão'}"
        case .previous: js = "var b=document.querySelector('ytmusic-player-bar .previous-button');if(b){b.click();'ok'}else{'sem botão'}"
        case .seek(let s): js = String(format: "var v=document.querySelector('video');if(v){v.currentTime=%.2f;'ok'}else{'sem vídeo'}", s)
        case .shuffle: js = "var b=document.querySelector('ytmusic-player-bar .shuffle');if(b){b.click();'ok'}else{'sem botão'}"
        case .repeatMode: js = "var b=document.querySelector('ytmusic-player-bar .repeat');if(b){b.click();'ok'}else{'sem botão'}"
        }
        let escaped = js.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let source = """
        tell application "\(browser)"
            repeat with w in windows
                repeat with t in tabs of w
                    if URL of t contains "music.youtube.com" then
                        return (execute t javascript "\(escaped)")
                    end if
                end repeat
            end repeat
            return "sem separador"
        end tell
        """
        run(source, done: done)
    }
}
